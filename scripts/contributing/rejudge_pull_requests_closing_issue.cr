require "./check_pull_request_gates"
require "./github_connection"
require "./linked_issues_in_description"
require "./pull_request_description"
require "./repository_policy"

module Contributing
  # After a `/claim` leaves its commenter holding an issue, sets the
  # statuses again on each open pull request to the policy branch that the
  # holder wrote and whose description closes that issue. A pull request
  # opened before the claims job reached the `/claim` was judged unclaimed;
  # without this its `contributor-process/issue-claimed` status stays a
  # failure until someone comments `/recheck` (#2124, decision 0053).
  class RejudgePullRequestsClosingIssue
    # The pull requests whose statuses were set again, in GitHub's order.
    getter list_of_rejudged_numbers = [] of UInt32

    def initialize(
      @issue_number : UInt32,
      @holder_login : String,
      @repository : String,
      @connection : GithubConnection,
      @build_gates : Proc(UInt32, Github::PullRequest, CheckPullRequestGates),
      @output : IO,
      @policy : RepositoryPolicy = RepositoryPolicy.new,
    )
    end

    # collar: none, called by contributor_process respond-to-comment after a claim; rejudge_pull_requests_closing_issue_spec.cr drives a holder's pull request that closes the issue, one that only refers to it, one by someone else and one to another branch
    def perform : Nil
      @connection.list_of_open_pull_requests_to(@policy.branch).each do |pull_request|
        next unless pull_request.user.login == @holder_login
        next unless closes_the_issue?(pull_request)
        @build_gates.call(pull_request.number, pull_request).perform
        @list_of_rejudged_numbers << pull_request.number
        @output.puts "Set the statuses of ##{pull_request.number} again: it closes ##{@issue_number}, which @#{@holder_login} now holds."
      end
    end

    private def closes_the_issue?(pull_request : Github::PullRequest) : Bool
      linked_issues = LinkedIssuesInDescription.new(PullRequestDescription.new(pull_request.description), @repository)
      linked_issues.list_of_issue_numbers.includes?(@issue_number)
    end
  end
end
