require "./check_pull_request_gates"

module Contributing
  # Rechecks ownership after a claim changes. The scheduled sweep has no
  # issue in its event and repairs missed updates across all linked requests.
  class RefreshLinkedPullRequests
    # Takes the same trusted policy and connection as the recorded-run writer.
    def initialize(@policy : RepositoryPolicy, @directory : String, @issue : Github::Issue?, @repository : String, @connection : GithubConnection, @run_url : String, @output : IO)
    end

    # Updates the two issue statuses once per affected head. The normal gate
    # runner checks every open request sharing that head before writing success.
    def perform : Nil
      issue = @issue
      issue_policy = RepositoryPolicy.new(@policy.branch, @policy.claim_label, "none")
      list_of_checked_heads = [] of String
      @connection.list_of_open_pull_requests_to(@policy.branch).each do |request|
        next if list_of_checked_heads.includes?(request.head.sha)
        description = PullRequestDescription.new(request.description)
        links = LinkedIssuesInDescription.new(description, @repository)
        next unless links.links_an_issue?
        next if issue && !links.list_of_issue_numbers.includes?(issue.number)
        CheckPullRequestGates.from_policy(issue_policy, @directory, request.number, request, @repository, @connection, @run_url, @output).perform
        list_of_checked_heads << request.head.sha
      end
    end
  end
end
