require "./repository_policy"
require "./always_reviewed_paths"
require "./check_always_reviewed_paths_are_approved"
require "./check_author_gate_is_ready_for_head"
require "./check_description_has_every_section"
require "./check_error"
require "./check_issue_is_claimed_by_author"
require "./check_issue_is_linked"
require "./github/commit_comparison"
require "./github_connection"
require "./github_request_failed"
require "./linked_issues_in_description"
require "./listed_maintainers"
require "./pull_request_description"
require "./rules_version_in_rule_data"

module Contributing
  # Runs the enabled contributor checks for the configured branch and sets each as a commit status on its head. The statuses
  # tell a contributor what is still missing; a person decides the merge.
  # Every status is set to pending first, so a run that stops part way shows
  # "Checking..." rather than an old answer: before any read when
  # *pull_request_in_event* gives the head, otherwise right after reading the
  # pull request. With *sets_statuses* false it only prints the results.
  #
  # A commit status belongs to a commit, not to a pull request. When several
  # open pull requests share the head commit, a status passes only when it
  # passes for each of them.
  #
  # The template, rule data, security policy and maintainers list are the calling repository's own
  # files, read from the workflow's checkout of that branch; nothing the
  # pull request changes decides how it is judged. Why statuses, and why
  # v2-dev's code: docs/decisions/0001-contributor-process-statuses-are-set-from-v2-dev.md.
  class CheckPullRequestGates
    GATED_BRANCH = "v2-dev"

    LIST_OF_CONTEXTS = {
      CheckDescriptionHasEverySection::CONTEXT,
      CheckIssueIsLinked::CONTEXT,
      CheckIssueIsClaimedByAuthor::CONTEXT,
      CheckAuthorGateIsReadyForHead::CONTEXT,
      CheckAlwaysReviewedPathsAreApproved::CONTEXT,
    }

    # What each status says until the run judges it. It names the way out for
    # a run that stopped part way.
    TEXT_WHILE_CHECKING = "Checking... If this stays, comment /recheck on the pull request."

    # The newest issue or pull request number when the process landed. Work
    # opened up to it passes the checks below, so it does not turn red for
    # steps that did not exist when it was opened.
    NEWEST_NUMBER_BEFORE_THE_PROCESS = 1630_u32

    LIST_OF_CONTEXTS_EARLIER_WORK_PASSES = {
      CheckDescriptionHasEverySection::CONTEXT,
      CheckAuthorGateIsReadyForHead::CONTEXT,
    }

    # The most open pull requests on one head commit the checks judge; past
    # it every check fails, because each one judged costs API requests.
    MAXIMUM_PULL_REQUESTS_ON_ONE_HEAD = 3

    getter list_of_results : Array(GateResult) = [] of GateResult

    # Loads the selected checks from the calling repository's policy directory.
    def self.from_policy(policy : RepositoryPolicy, directory : String, pull_request_number : UInt32, pull_request_in_event : Github::PullRequest?, repository : String, connection : GithubConnection, run_url : String, summary : IO) : CheckPullRequestGates
      CheckPullRequestGates.new(
        pull_request_number: pull_request_number,
        repository: repository,
        connection: connection,
        policy: policy,
        template_text: policy.read(directory, ".github/pull_request_template.md", policy.description?),
        rule_data_text: policy.read(directory, "docs/contributing/review_rules.yml", policy.description? || policy.author_gate?),
        security_policy_text: policy.read(directory, "SECURITY.md", policy.approval? || policy.author_gate?),
        maintainers_text: policy.read(directory, "MAINTAINERS.md", policy.approval? || policy.author_gate?),
        run_url: run_url,
        sets_statuses: true,
        output: summary,
        pull_request_in_event: pull_request_in_event,
      )
    end

    def initialize(
      @pull_request_number : UInt32,
      @repository : String,
      @connection : GithubConnection,
      @template_text : String,
      @rule_data_text : String,
      @security_policy_text : String,
      @maintainers_text : String,
      @run_url : String,
      @sets_statuses : Bool,
      @output : IO,
      @pull_request_in_event : Github::PullRequest? = nil,
      @policy : RepositoryPolicy = RepositoryPolicy.new,
    )
    end

    # Checks the live PR for the record or comment that started this job.
    def perform : Nil
      head_sha_marked_pending = mark_head_in_event_pending
      pull_request = @connection.pull_request(@pull_request_number)
      unless judges?(pull_request)
        @output.puts "Pull request ##{@pull_request_number} is #{pull_request.state} and targets #{pull_request.base.ref}; the checks judge open pull requests to #{@policy.branch} only."
        return
      end
      head_sha = pull_request.head.sha
      mark_every_status_pending(head_sha) unless head_sha == head_sha_marked_pending

      evaluate_head(pull_request, @connection.list_of_open_pull_requests_to(@policy.branch))
    end

    # Reread each sibling whose verdict counts. Four live requests already
    # establish the shared-head refusal. On drift, regroup before any writes.
    def refresh_current_head?(list_of_siblings : Array(Github::PullRequest)) : Bool
      expected = @pull_request_in_event
      return false unless expected
      current = @connection.pull_request(@pull_request_number)
      return false unless judges?(current) && expected.head.sha == current.head.sha
      list_of_live_siblings = [] of Github::PullRequest
      list_of_siblings.each do |sibling|
        next if sibling.number == current.number
        live = @connection.pull_request(sibling.number)
        return false unless judges?(live) && live.head.sha == current.head.sha
        list_of_live_siblings << live
        break if list_of_live_siblings.size == MAXIMUM_PULL_REQUESTS_ON_ONE_HEAD
      end
      mark_every_status_pending(current.head.sha)
      evaluate_head(current, list_of_live_siblings)
      true
    end

    private def evaluate_head(pull_request : Github::PullRequest, list_of_requests : Array(Github::PullRequest)) : Nil
      head_sha = pull_request.head.sha
      list_of_others_on_this_head = list_of_requests.select do |other|
        other.number != pull_request.number && other.head.sha == head_sha
      end

      if list_of_others_on_this_head.size >= MAXIMUM_PULL_REQUESTS_ON_ONE_HEAD
        @list_of_results = results_for_too_many_pull_requests
      else
        comparison = if @policy.author_gate? || @policy.approval?
                       @connection.comparison_with_branch(@policy.branch, head_sha)
                     else
                       Github::CommitComparison.new([] of Github::ChangedFile)
                     end
        @list_of_results = judge(pull_request, comparison)
        list_of_others_on_this_head.each do |other|
          list_of_other_results = judge(other, comparison)
          @list_of_results = @list_of_results.map_with_index do |result, index|
            result_both_agree_on(result, other.number, list_of_other_results[index])
          end
        end
      end
      list_of_results.each { |result| @connection.set_status(head_sha, result, @run_url) } if @sets_statuses
      print_results(pull_request, head_sha)
    end

    # Lists the exact record schema for this repository, in evaluation order.
    def self.list_of_contexts(policy : RepositoryPolicy) : Array(String)
      LIST_OF_CONTEXTS.select do |context|
        case context
        when CheckDescriptionHasEverySection::CONTEXT
          policy.description?
        when CheckAuthorGateIsReadyForHead::CONTEXT
          policy.author_gate?
        when CheckAlwaysReviewedPathsAreApproved::CONTEXT
          policy.approval?
        else
          true
        end
      end.to_a
    end

    private def rules_version : UInt32
      RulesVersionInRuleData.new(@rule_data_text).rules_version ||
        raise CheckError.new("docs/contributing/review_rules.yml has no top-level rules_version line")
    end

    # Returns the enabled results for *pull_request*, in LIST_OF_CONTEXTS order.
    private def judge(pull_request : Github::PullRequest, comparison : Github::CommitComparison) : Array(GateResult)
      author_login = pull_request.user.login
      head_sha = pull_request.head.sha
      description = PullRequestDescription.new(pull_request.description)
      linked_issues = LinkedIssuesInDescription.new(description, @repository)
      issues_by_number = read_linked_issues(linked_issues)
      list_of_comments = if @policy.author_gate? || @policy.approval?
                           @connection.list_of_comments(pull_request.number)
                         else
                           [] of Github::Comment
                         end
      always_reviewed_paths = AlwaysReviewedPaths.new(@security_policy_text)
      listed_maintainers = ListedMaintainers.new(@maintainers_text)

      list_of_gate_results = [] of GateResult
      if @policy.description?
        list_of_gate_results << CheckDescriptionHasEverySection.new(description, PullRequestDescription.new(@template_text), rules_version).perform
      end
      list_of_gate_results << CheckIssueIsLinked.new(linked_issues, issues_by_number).perform
      list_of_gate_results << CheckIssueIsClaimedByAuthor.new(linked_issues, issues_by_number, author_login).perform
      if @policy.author_gate?
        list_of_gate_results << CheckAuthorGateIsReadyForHead.new(
          list_of_comments,
          author_login,
          head_sha,
          rules_version,
          listed_maintainers,
          changes_only_documentation?(comparison, always_reviewed_paths),
        ).perform
      end
      if @policy.approval?
        list_of_gate_results << CheckAlwaysReviewedPathsAreApproved.new(
          comparison,
          always_reviewed_paths,
          listed_maintainers,
          @connection.list_of_reviews(pull_request.number),
          list_of_comments,
          author_login,
          head_sha,
        ).perform
      end
      return list_of_gate_results unless @repository == "amberframework/amber"
      return list_of_gate_results if pull_request.number > NEWEST_NUMBER_BEFORE_THE_PROCESS
      list_of_gate_results.map do |result|
        next result unless LIST_OF_CONTEXTS_EARLIER_WORK_PASSES.includes?(result.context)
        GateResult.new(result.context, GateState::Success, "##{pull_request.number} was opened before the process.")
      end
    end

    # Returns true when every changed file is known, is Markdown, and is
    # outside the paths SECURITY.md lists.
    private def changes_only_documentation?(comparison : Github::CommitComparison, always_reviewed_paths : AlwaysReviewedPaths) : Bool
      list_of_paths = comparison.list_of_paths
      return false if list_of_paths.empty? || !comparison.lists_every_file?
      list_of_paths.all? { |path| path.downcase.ends_with?(".md") && !always_reviewed_paths.covers?(path) }
    end

    private def result_both_agree_on(result : GateResult, other_number : UInt32, other_result : GateResult) : GateResult
      return result if !result.passed? || other_result.passed?
      GateResult.new(result.context, GateState::Failure,
        "##{other_number} has the same head commit and fails this check. Fix or close it, or push a new commit, then `/recheck`.",
        ["##{other_number}: #{other_result.summary}"])
    end

    private def results_for_too_many_pull_requests : Array(GateResult)
      self.class.list_of_contexts(@policy).map do |context|
        GateResult.new(context, GateState::Failure, "More than #{MAXIMUM_PULL_REQUESTS_ON_ONE_HEAD} open pull requests share this head commit. Close the copies, then `/recheck`.")
      end.to_a
    end

    private def judges?(pull_request : Github::PullRequest) : Bool
      pull_request.base.ref == @policy.branch && pull_request.state == "open"
    end

    # Marks the head the event names pending, before any read. Returns that
    # head, or nil when the event names none (a comment does not).
    private def mark_head_in_event_pending : String?
      pull_request = @pull_request_in_event
      return unless pull_request && pull_request.number == @pull_request_number && judges?(pull_request)
      mark_every_status_pending(pull_request.head.sha)
      pull_request.head.sha
    end

    private def mark_every_status_pending(head_sha : String) : Nil
      return unless @sets_statuses
      self.class.list_of_contexts(@policy).each do |context|
        @connection.set_status(head_sha, GateResult.new(context, GateState::Pending, TEXT_WHILE_CHECKING), @run_url)
      end
    end

    private def read_linked_issues(linked_issues : LinkedIssuesInDescription) : Hash(UInt32, Github::Issue?)
      issues_by_number = {} of UInt32 => Github::Issue?
      return issues_by_number if linked_issues.invalid_issue_number? || linked_issues.links_too_many_issues?
      linked_issues.list_of_issue_numbers.each do |issue_number|
        issues_by_number[issue_number] = begin
          @connection.issue(issue_number)
        rescue error : GithubRequestFailed
          raise error unless error.issue_moved_or_missing?
          nil
        end
      end
      issues_by_number
    end

    private def print_results(pull_request : Github::PullRequest, head_sha : String) : Nil
      @output.puts "## Contributor process statuses for ##{pull_request.number} at #{head_sha}"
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
