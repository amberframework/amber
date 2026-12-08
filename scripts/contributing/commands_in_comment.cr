module Contributing
  # The contributor-process commands in a comment: `/claim`, `/release` and
  # `/recheck`, each the first word of a line of its own. Lines inside code
  # fences and quoted lines (`> /claim`) are not commands, so quoting
  # someone's claim never claims anything.
  class CommandsInComment
    LIST_OF_KNOWN_COMMANDS = {"/claim", "/release", "/recheck"}

    # The commands found, in the order they first appear, each once.
    getter list_of_commands : Array(String) = [] of String

    def initialize(body : String)
      inside_a_code_fence = false
      body.each_line(chomp: true) do |line|
        stripped_line = line.strip
        if stripped_line.starts_with?("```")
          inside_a_code_fence = !inside_a_code_fence
          next
        end
        next if inside_a_code_fence || stripped_line.starts_with?('>')

        first_word = stripped_line.split.first?
        next unless first_word
        command = first_word.downcase
        next unless LIST_OF_KNOWN_COMMANDS.includes?(command)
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
