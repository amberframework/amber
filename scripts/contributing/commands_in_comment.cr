require "./pre_review_result_in_comment"
require "./contributor_markdown"

module Contributing
  # The contributor-process commands in a comment: `/claim`, `/release` and
  # `/recheck`, each the first word of a line of its own. Lines inside code
  # fences and quoted lines (`> /claim`) are not commands, so quoting
  # someone's claim never claims anything.
  class CommandsInComment
    LIST_OF_KNOWN_COMMANDS = {"/claim", "/release", "/recheck"}

    # The commands found, in the order they first appear, each once.
    getter list_of_commands : Array(String) = [] of String

    # True only for an actionable PR command or standalone review marker.
    getter? requests_status_check : Bool = false
    getter? holds_review_evidence : Bool = false

    def initialize(body : String)
      @holds_review_evidence = PreReviewResultInComment.new(body).holds_a_result?
      @requests_status_check = @holds_review_evidence
      ContributorMarkdown.new(body).each_line do |line, actionable|
        next unless actionable
        stripped_line = line.strip
        if stripped_line.matches?(/\Aapproved:?\s+[0-9a-f]{40}\z/i)
          @holds_review_evidence = true
          @requests_status_check = true
        end
        first_word = stripped_line.split.first?
        next unless first_word
        command = first_word.downcase
        next unless LIST_OF_KNOWN_COMMANDS.includes?(command)
        @requests_status_check = true if command == "/recheck"
        @list_of_commands << command unless @list_of_commands.includes?(command)
      end
    end

    # Returns true when the comment asks to claim the issue.
    def asks_to_claim? : Bool
      list_of_commands.includes?("/claim")
    end

    # Returns true when the comment asks to release the issue.
    def asks_to_release? : Bool
      list_of_commands.includes?("/release")
    end
  end
end
