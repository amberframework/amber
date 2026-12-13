require "./check_issue_is_linked"
require "./gate_result"
require "./github/issue"
require "./linked_issues_in_description"

module Contributing
  # Status: every issue the description closes is assigned to the pull
  # request's author (the `/claim` comment does that), or the description
  # states why no issue applies.
  class CheckIssueIsClaimedByAuthor
    CONTEXT = "contributor-process/issue-claimed"

    def initialize(@linked_issues : LinkedIssuesInDescription, @issues_by_number : Hash(UInt32, Github::Issue?), @author_login : String)
    end

    def perform : GateResult
      if @linked_issues.invalid_issue_number?
        return GateResult.new(CONTEXT, GateState::Failure, LinkedIssuesInDescription::INVALID_NUMBER)
      end
      if @linked_issues.links_too_many_issues?
        return GateResult.new(CONTEXT, GateState::Failure, "Closes too many issues to check (see #{CheckIssueIsLinked::CONTEXT}).")
      end
      unless @linked_issues.links_an_issue?
        if @linked_issues.states_why_no_issue_applies?
          return GateResult.new(CONTEXT, GateState::Success, "No issue to claim: the description states why.")
        end
        return GateResult.new(CONTEXT, GateState::Failure, "Link the issue first (see contributor-process/issue-linked), then claim it with /claim.")
      end

      list_of_problems = [] of String
      @linked_issues.list_of_issue_numbers.each do |issue_number|
        issue = @issues_by_number[issue_number]?
        next if issue.nil? || issue.thread_of_a_pull_request? || issue.assigned_to?(@author_login)
        list_of_holders = issue.list_of_assignee_logins
        if list_of_holders.empty?
          list_of_problems << "##{issue_number} is not claimed: comment `/claim` on a line of its own on ##{issue_number}, then comment `/recheck` here."
        else
          holders = list_of_holders.map { |login| "@#{login}" }.join(", ")
          list_of_problems << "##{issue_number} is claimed by #{holders}: ask on ##{issue_number} whether they want help or will release it. Nobody takes over a claim without that question asked in public."
        end
      end
      return GateResult.new(CONTEXT, GateState::Success, "Every linked issue is claimed by @#{@author_login}.") if list_of_problems.empty?
      GateResult.new(CONTEXT, GateState::Failure, list_of_problems.first, list_of_problems)
    end
  end
end
