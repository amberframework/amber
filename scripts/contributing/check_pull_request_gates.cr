require "./always_reviewed_paths"
require "./check_always_reviewed_paths_are_approved"
require "./check_author_gate_is_ready_for_head"
require "./check_description_has_every_section"
require "./check_error"
require "./check_issue_is_claimed_by_author"
require "./check_issue_is_linked"
require "./github_connection"
require "./github_request_failed"
require "./linked_issues_in_description"
require "./listed_maintainers"
require "./pull_request_description"
require "./rules_version_in_rule_data"

module Contributing
  # Runs the five pull request gates on one pull request to the gated
  # branch and sets each as a commit status on its head. Every status is
  # set to pending first, so a run that stops part way leaves the pull
  # request blocked rather than passed. With *sets_statuses* false it only
  # prints the results.
  #
  # The template, rule data, security policy and maintainers list are the gated branch's own
  # files, read from the workflow's checkout of that branch; nothing the
  # pull request changes decides how it is judged. Why statuses, and why
  # v2-dev's code: docs/decisions/0001-pull-request-gates-are-statuses-set-from-v2-dev.md.
  class CheckPullRequestGates
    GATED_BRANCH = "v2-dev"

    LIST_OF_CONTEXTS = {
      CheckDescriptionHasEverySection::CONTEXT,
      CheckIssueIsLinked::CONTEXT,
      CheckIssueIsClaimedByAuthor::CONTEXT,
      CheckAuthorGateIsReadyForHead::CONTEXT,
      CheckAlwaysReviewedPathsAreApproved::CONTEXT,
    }

    getter list_of_results : Array(GateResult) = [] of GateResult

    def initialize(
      @pull_request_number : Int32,
      @repository : String,
      @connection : GithubConnection,
      @template_text : String,
      @rule_data_text : String,
      @security_policy_text : String,
      @maintainers_text : String,
      @run_url : String,
      @sets_statuses : Bool,
      @output : IO,
    )
    end

    def perform : Nil
      pull_request = @connection.pull_request(@pull_request_number)
      unless pull_request.base.ref == GATED_BRANCH && pull_request.state == "open"
        @output.puts "Pull request ##{@pull_request_number} is #{pull_request.state} and targets #{pull_request.base.ref}; the gates judge open pull requests to #{GATED_BRANCH} only."
        return
      end
      head_sha = pull_request.head.sha
      mark_every_gate_pending(head_sha)

      rules_version = RulesVersionInRuleData.new(@rule_data_text).rules_version
      raise CheckError.new("docs/contributing/review_rules.yml has no top-level rules_version line") unless rules_version
      author_login = pull_request.user.login
      description = PullRequestDescription.new(pull_request.description)
      linked_issues = LinkedIssuesInDescription.new(description, @repository)
      issues_by_number = read_linked_issues(linked_issues)
      list_of_comments = @connection.list_of_comments(@pull_request_number)

      @list_of_results = [
        CheckDescriptionHasEverySection.new(description, PullRequestDescription.new(@template_text), rules_version).perform,
        CheckIssueIsLinked.new(linked_issues, issues_by_number).perform,
        CheckIssueIsClaimedByAuthor.new(linked_issues, issues_by_number, author_login).perform,
        CheckAuthorGateIsReadyForHead.new(list_of_comments, author_login, head_sha, rules_version).perform,
        CheckAlwaysReviewedPathsAreApproved.new(
          @connection.list_of_changed_files(@pull_request_number),
          AlwaysReviewedPaths.new(@security_policy_text),
          ListedMaintainers.new(@maintainers_text),
          @connection.list_of_reviews(@pull_request_number),
          list_of_comments,
          author_login,
          head_sha,
        ).perform,
      ]
      list_of_results.each { |result| @connection.set_status(head_sha, result, @run_url) } if @sets_statuses
      print_results(pull_request, head_sha)
    end

    private def mark_every_gate_pending(head_sha : String) : Nil
      return unless @sets_statuses
      LIST_OF_CONTEXTS.each do |context|
        @connection.set_status(head_sha, GateResult.new(context, GateState::Pending, "Checking..."), @run_url)
      end
    end

    private def read_linked_issues(linked_issues : LinkedIssuesInDescription) : Hash(Int32, Github::Issue?)
      issues_by_number = {} of Int32 => Github::Issue?
      linked_issues.list_of_issue_numbers.each do |issue_number|
        issues_by_number[issue_number] = begin
          @connection.issue(issue_number)
        rescue error : GithubRequestFailed
          raise error unless error.not_found?
          nil
        end
      end
      issues_by_number
    end

    private def print_results(pull_request : Github::PullRequest, head_sha : String) : Nil
      @output.puts "## Contributor process gates for ##{pull_request.number} at #{head_sha}"
      @output.puts
      list_of_results.each do |result|
        mark = result.passed? ? "PASS" : "FAIL"
        @output.puts "- **#{mark}** `#{result.context}`: #{result.summary}"
        result.list_of_details.each { |detail| @output.puts "  - #{detail}" }
      end
      @output.puts
      @output.puts "Comment `/recheck` on the pull request to run these again after a change outside the description, such as a claim or an approval."
    end
  end
end
