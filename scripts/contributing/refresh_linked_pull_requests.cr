require "./check_pull_request_gates"

module Contributing
  # Rechecks only issues affected by a claim command, assignment or sweep.
  class RefreshLinkedPullRequests
    # Budget for four status writes, thirty issue reads and the first PR.
    # Two or three PRs add live reads. Four live PRs refuse before issue reads.
    REQUESTS_PER_HEAD = 35_u8

    # Decodes the scheduled sweep's comma-separated output. An empty sweep
    # needs no PR listing. Invalid or truncated entries stop the batch.
    def self.issue_numbers_from_output(released : String) : Array(UInt32)
      return [] of UInt32 if released.empty?
      released.split(',').map do |entry|
        number = entry.to_u32?
        raise CheckError.new("Expected released issue numbers from 1 to 4294967295.") unless number && number > 0
        number
      end.uniq!
    end

    # Takes the same trusted policy and connection as the recorded-run writer.
    def initialize(@policy : RepositoryPolicy, @directory : String, @list_of_issue_numbers : Array(UInt32), @repository : String, @connection : GithubConnection, @run_url : String, @output : IO)
    end

    # Updates the two issue statuses once per affected head. The normal gate
    # runner checks every open request sharing that head before writing success.
    def perform : Nil
      return if @list_of_issue_numbers.empty?
      list_of_failures = [] of UInt32
      list_of_moves = [] of Github::PullRequest
      refresh_groups(list_of_failures, list_of_moves) do |candidate|
        description = PullRequestDescription.new(candidate.description)
        links = LinkedIssuesInDescription.new(description, @repository)
        links.list_of_issue_numbers.any? { |number| @list_of_issue_numbers.includes?(number) }
      end
      unless list_of_moves.empty?
        # Re-list only once for the whole batch. The old head may still have
        # siblings, even when none of those PRs links the changed issue.
        retry_moves(list_of_moves, list_of_failures)
      end
      return if list_of_failures.empty?
      raise CheckError.new("Refresh failed for pull requests #{list_of_failures.uniq.join(", ")}. Comment /recheck on each after recovery.")
    end

    private def retry_moves(list_of_moves : Array(Github::PullRequest), list_of_failures : Array(UInt32)) : Nil
      if @connection.remaining_requests <= REQUESTS_PER_HEAD
        list_of_moves.each { |request| list_of_failures << request.number }
        return
      end
      list_of_second_moves = [] of Github::PullRequest
      refresh_groups(list_of_failures, list_of_second_moves) do |candidate|
        list_of_moves.any? { |moved| candidate.number == moved.number || candidate.head.sha == moved.head.sha }
      end
      list_of_second_moves.each { |request| list_of_failures << request.number }
    rescue error : CheckError | JSON::ParseException | IO::Error
      @output.puts "Could not reload open pull requests: #{error.message}"
      list_of_moves.each { |request| list_of_failures << request.number }
    end

    private def refresh_groups(list_of_failures : Array(UInt32), list_of_moves : Array(Github::PullRequest), &affected : Github::PullRequest -> Bool) : Nil
      issue_policy = RepositoryPolicy.new(@policy.branch, @policy.claim_label, "none")
      list_of_open_requests = @connection.list_of_open_pull_requests_to(@policy.branch)
      list_of_open_requests.group_by(&.head.sha).each_value do |requests|
        request = requests.find { |candidate| affected.call(candidate) }
        next unless request
        needed = case requests.size
                 when 2 then 36_u8
                 when 3 then 37_u8
                 else        REQUESTS_PER_HEAD
                 end
        if @connection.remaining_requests < needed
          @output.puts "##{request.number}: fewer than #{needed} API requests remain."
          requests.each { |sibling| list_of_failures << sibling.number }
          next
        end
        begin
          gates = CheckPullRequestGates.from_policy(issue_policy, @directory, request.number, request, @repository, @connection, @run_url, @output)
          list_of_moves.concat(requests) unless gates.refresh_current_head?(requests)
        rescue error : CheckError | JSON::ParseException | IO::Error
          @output.puts "##{request.number}: #{error.message}"
          requests.each { |sibling| list_of_failures << sibling.number }
        end
      end
    end
  end
end
