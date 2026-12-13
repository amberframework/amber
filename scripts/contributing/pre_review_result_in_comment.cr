require "./contributor_markdown"
require "./stated_rules_version"

module Contributing
  # The result the pre-review skill prints, read from a
  # comment: its `Head:` commit, its `Rules version:` and its last
  # `Verdict:` line. A comment without the line `pre-review result` holds
  # no result.
  class PreReviewResultInComment
    getter head_sha : String? = nil
    getter rules_version : UInt32? = nil
    getter verdict : String? = nil

    def initialize(body : String)
      @holds_a_result = false
      # The author skill's complete report may be wrapped in one text fence.
      # A fenced example or a marker on its own inside a fence is not a report.
      content = unwrap_report(body)
      ContributorMarkdown.new(content).each_line do |line, actionable|
        next unless actionable
        stripped_line = line.strip
        if stripped_line.downcase == "pre-review result"
          @holds_a_result = true
        elsif stripped_line.starts_with?("Head:")
          @head_sha = stripped_line.lchop("Head:").strip.split(/[\s;,]/).first?
        elsif stripped_line.starts_with?("Rules version:")
          @rules_version = StatedRulesVersion.leading_number?(stripped_line.lchop("Rules version:"))
        elsif stripped_line.starts_with?("Verdict:")
          @verdict = stripped_line.lchop("Verdict:").strip
        end
      end
    end

    private def unwrap_report(body : String) : String
      text = body.gsub("\r\n", "\n").strip
      opener, _, content = text.partition('\n')
      return body unless opening = opener.match(/\A(`{3,}|~{3,})[ \t]*(?:text[ \t]*)?\z/)
      marker = opening[1]
      closing = content.lines.last?
      return body unless closing && ContributorMarkdown.closes_fence?(closing, marker)
      report = content.rchop("\n#{closing}")
      return body if report.each_line(chomp: true).any? { |line| ContributorMarkdown.closes_fence?(line, marker) }
      return body unless report.starts_with?("pre-review result\n") && report.includes?("\nHead:") &&
                         report.includes?("\nRules version:") && report.includes?("\nVerdict:")
      report
    end

    # Returns true when the comment holds a pre-review result.
    def holds_a_result? : Bool
      @holds_a_result
    end

    # Returns true when the verdict is exactly READY.
    def ready? : Bool
      verdict == "READY"
    end
  end
end
