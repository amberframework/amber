module Contributing
  # Separates contribution instructions from examples. Fence markers follow
  # GitHub Flavored Markdown section 4.5, including longer closing fences.
  class ContributorMarkdown
    getter text_without_comments : String

    # Removes template instructions before reading prose.
    def initialize(text : String)
      @text_without_comments = remove_comments(text)
    end

    # Yields each original visible line and whether its prose can drive a check.
    def each_line(& : String, Bool ->) : Nil
      fence = ""
      @text_without_comments.each_line(chomp: true) do |line|
        if !fence.empty?
          if line.lstrip.starts_with?(fence) && line.matches?(/\A {0,3}(?:`{3,}|~{3,})[ \t]*\z/)
            fence = ""
          end
          yield line, false
        elsif line.matches?(/\A(?: {4}| {0,3}[>\t])/)
          yield line, false
        elsif opening = line.match(/\A {0,3}(`{3,}|~{3,})(.*)\z/)
          marker = opening[1]
          fence = marker unless marker.starts_with?('`') && opening[2].includes?('`')
          yield line, false
        else
          yield line, true
        end
      end
    end

    # Keeps line boundaries while removing quoted and fenced examples.
    def actionable_text : String
      list_of_lines = [] of String
      each_line do |line, actionable|
        list_of_lines << (actionable ? line.gsub(/`+[^`\n]*`+/, " ") : "")
      end
      list_of_lines.join('\n')
    end

    private def remove_comments(text : String) : String
      String.build do |kept|
        position = 0
        while start = text.index("<!--", position)
          kept << text[position...start]
          finish = text.index("-->", start)
          # An unclosed comment hides the rest of the text, as it does on GitHub.
          unless finish
            position = text.size
            break
          end
          position = finish + 3
        end
        kept << text[position..] if position < text.size
      end
    end
  end
end
