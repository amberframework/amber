require "./gate_result"
require "./github/issue"
require "./linked_issues_in_description"

module Contributing
  # Status: the description closes at least one open issue of this
  # repository, or states on a "No issue:" line why none applies.
  class CheckIssueIsLinked
    CONTEXT = "contributor-process/issue-linked"

    # *issues_by_number* holds each linked number's issue, or nil when this
    # repository has none with that number (never opened, moved or deleted).
    def initialize(@linked_issues : LinkedIssuesInDescription, @issues_by_number : Hash(UInt32, Github::Issue?))
    end

    def perform : GateResult
      if @linked_issues.invalid_issue_number?
        return GateResult.new(CONTEXT, GateState::Failure, LinkedIssuesInDescription::INVALID_NUMBER)
      end
      if @linked_issues.links_too_many_issues?
        return GateResult.new(CONTEXT, GateState::Failure, "Closes more than #{LinkedIssuesInDescription::MAXIMUM_LINKED_ISSUES} issues: split the pull request, or name fewer issues.")
      end
      unless @linked_issues.links_an_issue?
        if @linked_issues.states_why_no_issue_applies?
          return GateResult.new(CONTEXT, GateState::Success, "No issue: the description states why; a maintainer judges the reason.")
        end
        return GateResult.new(CONTEXT, GateState::Failure,
          "Under ## Issue write `Closes #N` for the issue this fixes, or `No issue: <why>`.",
          [
            "Under `## Issue`, write `Closes #N` (or Fixes / Resolves) for the issue this pull request fixes.",
            "When no issue applies (a typo, a broken link), write one line `No issue: <why>` of at least #{LinkedIssuesInDescription::MINIMUM_WORDS_IN_REASON} words; a maintainer judges the reason.",
            "Most changes need an issue first: open one with an issue form, wait for a maintainer to confirm it, and comment `/claim` on it.",
          ])
      end

      list_of_problems = [] of String
      @linked_issues.list_of_issue_numbers.each do |issue_number|
        issue = @issues_by_number[issue_number]?
        if issue.nil?
          list_of_problems << "##{issue_number} does not exist in this repository (it may have been moved or deleted): link the issue this pull request fixes."
        elsif issue.thread_of_a_pull_request?
          list_of_problems << "##{issue_number} is a pull request, not an issue: link the issue it and this pull request work on."
        elsif !issue.open?
          list_of_problems << "##{issue_number} is closed: link an open issue, or ask on ##{issue_number} for it to be reopened."
        end
      end
      list_of_linked_numbers = @linked_issues.list_of_issue_numbers.map { |issue_number| "##{issue_number}" }.join(", ")
      return GateResult.new(CONTEXT, GateState::Success, "Closes #{list_of_linked_numbers}.") if list_of_problems.empty?
      GateResult.new(CONTEXT, GateState::Failure, list_of_problems.first, list_of_problems)
    end
  end
end
