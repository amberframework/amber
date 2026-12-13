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
      body.each_line(chomp: true) do |line|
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
