require "./check_pull_request_gates"

module Contributing
  # Rechecks only issues affected by a claim command, assignment or sweep.
  class RefreshLinkedPullRequests
    # One live PR read, two pending and two final writes, and up to ten
    # issue reads for each of three PRs sharing the head.
    REQUESTS_PER_HEAD = 35_u8

    # Takes the same trusted policy and connection as the recorded-run writer.
    def initialize(@policy : RepositoryPolicy, @directory : String, @list_of_issue_numbers : Array(UInt32), @repository : String, @connection : GithubConnection, @run_url : String, @output : IO)
    end

    # Updates the two issue statuses once per affected head. The normal gate
    # runner checks every open request sharing that head before writing success.
    def perform : Nil
      return if @list_of_issue_numbers.empty?
      issue_policy = RepositoryPolicy.new(@policy.branch, @policy.claim_label, "none")
      list_of_open_requests = @connection.list_of_open_pull_requests_to(@policy.branch)
      list_of_failures = [] of UInt32
      list_of_open_requests.group_by(&.head.sha).each_value do |requests|
        request = requests.find do |candidate|
          description = PullRequestDescription.new(candidate.description)
          links = LinkedIssuesInDescription.new(description, @repository)
          links.list_of_issue_numbers.any? { |number| @list_of_issue_numbers.includes?(number) }
        end
        next unless request
        if @connection.remaining_requests < REQUESTS_PER_HEAD
          @output.puts "##{request.number}: fewer than #{REQUESTS_PER_HEAD} API requests remain."
          list_of_failures << request.number
          next
        end
        begin
          gates = CheckPullRequestGates.from_policy(issue_policy, @directory, request.number, request, @repository, @connection, @run_url, @output)
          gates.perform_with_open_requests do |live_head|
            # A push between enumeration and judgment changes the sibling set.
            live_head == request.head.sha ? requests : @connection.list_of_open_pull_requests_to(@policy.branch)
          end
        rescue error : CheckError | JSON::ParseException | IO::Error
          @output.puts "##{request.number}: #{error.message}"
          list_of_failures << request.number
        end
      end
      return if list_of_failures.empty?
      raise CheckError.new("Refresh failed for pull requests #{list_of_failures.join(", ")}. Comment /recheck on each after recovery.")
    end
  end
end
