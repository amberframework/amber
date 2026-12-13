module Contributing
  # Separates contribution instructions from examples. Fence markers follow
  # GitHub Flavored Markdown section 4.5, including longer closing fences.
  class ContributorMarkdown
    @list_of_lines = [] of {String, Bool}
    @list_of_prose = [] of String
    @inside_comment = false

    # Code is literal, including apparent HTML delimiters. An HTML comment
    # outside code can span multiple lines and contains no commands.
    def initialize(text : String)
      fence = ""
      indentation = ""
      text.each_line(chomp: true) do |line|
        if !fence.empty? && !indentation.empty? && !line.blank? && !line.starts_with?(indentation)
          # Dedenting out of a list ends its fenced block.
          fence = ""
          indentation = ""
        end
        if !fence.empty?
          if self.class.closes_fence?(line.lchop(indentation), fence)
            fence = ""
            indentation = ""
          end
        elsif @inside_comment
          read_prose(line)
          next
        elsif line.matches?(/\A(?: {4}| {0,3}[>\t])/)
          # An indented example or quotation cannot start a fence in prose.
        elsif opening = line.match(/\A((?: {0,3}(?:[-+*]|[0-9]{1,9}[.)])[ \t]+)*) {0,3}(`{3,}|~{3,})(.*)\z/)
          marker = opening[2]
          unless marker.starts_with?('`') && opening[3].includes?('`')
            fence = marker
            indentation = opening[1].gsub(/[^ \t]/, " ")
          end
        else
          read_prose(line)
          next
        end
        @list_of_lines << {line, false}
        @list_of_prose << ""
      end
    end

    # A closer uses the same character and at least the opening length.
    def self.closes_fence?(line : String, marker : String) : Bool
      !marker.empty? && line.lstrip.starts_with?(marker) && line.matches?(/\A {0,3}(?:`{3,}|~{3,})[ \t]*\z/)
    end

    # Returns lines on which a reason can start, retaining its visible inline words.
    def reason_lines : String
      @list_of_lines.map { |line, actionable| actionable ? line : "" }.join('\n')
    end

    # Yields visible lines with inline delimiters intact. A code span at the
    # beginning of a line still occupies the first word for command dispatch.
    def each_line(& : String, Bool ->) : Nil
      @list_of_lines.each { |line, actionable| yield line, actionable }
    end

    # Returns visible description text including examples for the template.
    def text_without_comments : String
      @list_of_lines.map(&.[0]).join('\n')
    end

    # Returns the prose in which closing references and exemptions count.
    def actionable_text : String
      @list_of_prose.join('\n')
    end

    private def read_prose(line : String) : Nil
      visible = IO::Memory.new
      prose = IO::Memory.new
      remaining = line
      until remaining.empty?
        if @inside_comment
          _, closer, remaining = remaining.partition("-->")
          @inside_comment = closer.empty?
          next
        end
        before, token, remaining = remaining.partition(/`+|<!--/)
        visible << before
        prose << before
        if token == "<!--"
          @inside_comment = true
        elsif !token.empty?
          visible << token
          if tail = after_code_span(remaining, token)
            visible << remaining[0, remaining.size - tail.size]
            # Keep literal spans between prose tokens so a closing keyword
            # cannot join a number on the other side of an example.
            prose << "[code]"
            remaining = tail
          else
            prose << token
          end
        end
      end
      @list_of_lines << {visible.to_s, true}
      @list_of_prose << prose.to_s
    end

    # Only an equally long run of backticks closes the opening code span.
    private def after_code_span(text : String, marker : String) : String?
      until text.empty?
        _, run, text = text.partition(/`+/)
        return text if run == marker
      end
      nil
    end
  end
end
