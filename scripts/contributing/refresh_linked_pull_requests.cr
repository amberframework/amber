require "./check_pull_request_gates"

module Contributing
  # Rechecks only issues affected by a claim command, assignment or sweep.
  class RefreshLinkedPullRequests
    # Budget for four status writes, thirty issue reads and the first PR.
    # Three PRs use the full issue budget, plus a confirmation page.
    # Recheck the actual allowance after every paginated listing.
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
        # Retry once for the whole batch. The old head may still have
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
      initial = @connection.list_of_open_pull_requests_to(@policy.branch)
      by_head = initial.group_by(&.head.sha)
      list_of_ready_groups = [] of Array(Github::PullRequest)
      list_of_membership_failures = [] of UInt32
      by_head.each_value do |requests|
        request = requests.find { |candidate| affected.call(candidate) }
        next unless request
        verified = verify_group(request, requests, list_of_moves, list_of_membership_failures)
        list_of_ready_groups << verified unless verified.empty?
      end

      if list_of_membership_failures.empty?
        confirm_membership(initial, list_of_ready_groups, list_of_moves, list_of_membership_failures)
      end

      # A later live read may reveal a new member of an earlier group.
      # Keep both ends of every move for retry before publishing any result.
      changed_heads = list_of_moves.map(&.head.sha).uniq!
      changed_heads.each do |head|
        if group = by_head[head]?
          list_of_moves.concat(group)
        end
      end
      # If any membership read was skipped or failed, its PR could have
      # joined any other group. Defer those writes and report every number.
      unless list_of_membership_failures.empty?
        list_of_failures.concat(list_of_membership_failures)
        list_of_ready_groups.each { |group| group.each { |member| list_of_failures << member.number } }
        list_of_moves.each { |member| list_of_failures << member.number }
        list_of_moves.clear
        return
      end
      list_of_ready_groups.each do |verified|
        head = verified.first.head.sha
        next if changed_heads.includes?(head)
        publish_group(verified, by_head[head], list_of_failures)
      end
    end

    # An unrelated request can enter a verified head without ever being
    # selected for a live read. Check one fresh branch snapshot per batch,
    # including on retry. A changed group goes back through live verification.
    private def confirm_membership(initial : Array(Github::PullRequest), groups : Array(Array(Github::PullRequest)), moves : Array(Github::PullRequest), failures : Array(UInt32)) : Nil
      pending = moves.map(&.head.sha)
      stable = groups.reject { |group| pending.includes?(group.first.head.sha) }
      return if stable.empty?
      raise CheckError.new("No requests remain to confirm head membership.") if @connection.remaining_requests == 0
      latest = @connection.list_of_open_pull_requests_to(@policy.branch)
      latest_by_head = latest.group_by(&.head.sha)
      original_by_number = initial.to_h { |request| {request.number, request} }
      latest_by_number = latest.to_h { |request| {request.number, request} }
      if original_by_number.size != initial.size || latest_by_number.size != latest.size
        raise CheckError.new("Duplicate pull request in a membership listing.")
      end
      stable.each do |group|
        members = latest_by_head[group.first.head.sha]? || [] of Github::PullRequest
        next if same_membership?(group, members)
        moves.concat(group)
        moves.concat(members)
        # Retain both ends when a PR enters or leaves a selected commit.
        include_counterparts(group, latest_by_number, moves)
        include_counterparts(members, original_by_number, moves)
      end
    rescue error : CheckError | JSON::ParseException | IO::Error
      @output.puts "Could not confirm open pull requests: #{error.message}"
      groups.each { |group| group.each { |request| failures << request.number } }
    end

    private def include_counterparts(group : Array(Github::PullRequest), by_number : Hash(UInt32, Github::PullRequest), moves : Array(Github::PullRequest)) : Nil
      group.each do |request|
        if other = by_number[request.number]?
          moves << other if other.head.sha != request.head.sha
        end
      end
    end

    private def same_membership?(verified : Array(Github::PullRequest), listed : Array(Github::PullRequest)) : Bool
      return false unless verified.size == listed.size
      expected = verified.to_h { |request| {request.number, {request.user.login, request.description}} }
      listed.all? { |request| expected[request.number]? == {request.user.login, request.description} }
    end

    private def verify_group(request : Github::PullRequest, requests : Array(Github::PullRequest), list_of_moves : Array(Github::PullRequest), list_of_failures : Array(UInt32)) : Array(Github::PullRequest)
      needed = case requests.size
               when 2 then 36_u8
               when 3 then 38_u8
               else        REQUESTS_PER_HEAD
               end
      if @connection.remaining_requests < needed
        @output.puts "##{request.number}: fewer than #{needed} API requests remain."
        requests.each { |sibling| list_of_failures << sibling.number }
        return [] of Github::PullRequest
      end

      # Even a group too large to pass can send multiple members to
      # other heads. Collect all destinations before deciding what to defer.
      ordered = [request] + requests.reject { |sibling| sibling.number == request.number }
      verified = [] of Github::PullRequest
      moved = false
      ordered.each do |candidate|
        raise CheckError.new("No requests remain to verify membership.") if @connection.remaining_requests == 0
        current = @connection.pull_request(candidate.number)
        still_open = current.state == "open" && current.base.ref == @policy.branch
        unless still_open && current.head.sha == candidate.head.sha
          list_of_moves.concat(requests) unless moved
          list_of_moves << current if still_open
          moved = true
        end
        verified << current
      end
      moved ? [] of Github::PullRequest : verified
    rescue error : CheckError | JSON::ParseException | IO::Error
      @output.puts "##{request.number}: #{error.message}"
      requests.each { |sibling| list_of_failures << sibling.number }
      [] of Github::PullRequest
    end

    private def publish_group(verified : Array(Github::PullRequest), original : Array(Github::PullRequest), list_of_failures : Array(UInt32)) : Nil
      request = verified.first
      # Other live reads and previous writes may have consumed the allowance.
      # Four writes plus at most ten reads per PR, or four refusal writes.
      needed = case verified.size
               when 1 then 14_u8
               when 2 then 24_u8
               when 3 then 34_u8
               else        4_u8
               end
      if @connection.remaining_requests < needed
        raise CheckError.new("Fewer than #{needed} requests remain to publish this head.")
      end
      issue_policy = RepositoryPolicy.new(@policy.branch, @policy.claim_label, "none")
      gates = CheckPullRequestGates.from_policy(issue_policy, @directory, request.number, request, @repository, @connection, @run_url, @output)
      gates.refresh_verified_head(verified)
    rescue error : CheckError | JSON::ParseException | IO::Error
      @output.puts "##{original.first.number}: #{error.message}"
      original.each { |sibling| list_of_failures << sibling.number }
    end
  end
end
