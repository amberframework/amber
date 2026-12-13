require "./pull_request_description"

module Contributing
  # The issues a pull request description closes (`Closes #12`, `Fixes
  # owner/repo#12`, or the issue's URL, with any of GitHub's closing
  # keywords), or the reason it gives on a line `No issue: <why>`.
  class LinkedIssuesInDescription
    # The fewest words a "No issue:" reason may have.
    MINIMUM_WORDS_IN_REASON = 3

    # The most issues one description may close. Each costs an API request,
    # and the repository's token has a fixed number of them an hour.
    MAXIMUM_LINKED_ISSUES = 10

    INVALID_NUMBER = "Closing references must use issue numbers from 1 to 4294967295."

    # Distinguishes an out-of-range reference from a description with no link.
    getter? invalid_issue_number : Bool = false

    # The issues found, each once. Reading stops one past
    # MAXIMUM_LINKED_ISSUES, which is enough to know there are too many.
    getter list_of_issue_numbers : Array(UInt32) = [] of UInt32

    # The text after "No issue:", or nil when the description has no such line.
    getter reason_for_no_issue : String? = nil

    def initialize(description : PullRequestDescription, repository : String)
      escaped_repository = Regex.escape(repository)
      closing_reference = Regex.new(
        "\\b(?:close|closes|closed|fix|fixes|fixed|resolve|resolves|resolved):?\\s+" \
        "(?:#|#{escaped_repository}#|https://github\\.com/#{escaped_repository}/issues/)(\\d+)\\b",
        Regex::Options::IGNORE_CASE
      )
      text = description.actionable_text
      text.scan(closing_reference) do |match|
        break if links_too_many_issues?
        issue_number = match[1].to_u32?
        unless issue_number && issue_number > 0
          @invalid_issue_number = true
          break
        end
        @list_of_issue_numbers << issue_number unless @list_of_issue_numbers.includes?(issue_number)
      end
      description.reason_lines.each_line(chomp: true) do |line|
        stripped_line = line.strip.lchop('-').strip
        next unless stripped_line.downcase.starts_with?("no issue:")
        @reason_for_no_issue = stripped_line["no issue:".size..].strip
        break
      end
    end

    # Returns true when the description names at least one issue it closes.
    def links_an_issue? : Bool
      !list_of_issue_numbers.empty?
    end

    # Returns true when the description closes more than
    # MAXIMUM_LINKED_ISSUES issues.
    def links_too_many_issues? : Bool
      list_of_issue_numbers.size > MAXIMUM_LINKED_ISSUES
    end

    # Returns true when the description gives a reason of at least
    # MINIMUM_WORDS_IN_REASON words on a "No issue:" line.
    def states_why_no_issue_applies? : Bool
      reason = reason_for_no_issue
      return false unless reason
      reason.split.size >= MINIMUM_WORDS_IN_REASON
    end
  end
end
