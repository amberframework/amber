module Contributing
  # Separates contribution instructions from examples. Fence markers follow
  # GitHub Flavored Markdown section 4.5, including longer closing fences.
  class ContributorMarkdown
    @list_of_lines = [] of {String, Bool}
    @list_of_prose = [] of String
    @inside_comment = false
    @fence = ""
    @indentation = ""

    # Code is literal, including apparent HTML delimiters. An HTML comment
    # outside code can span multiple lines and contains no commands.
    def initialize(text : String)
      quoted_paragraph = false
      paragraph = [] of String
      text.each_line(chomp: true) do |line|
        # GFM 5.1 and 6.1: a quoted paragraph can continue without another
        # marker, and a code span can include line endings in its paragraph.
        if paragraph_continues_with_indent?(line, paragraph)
          paragraph << line
          next
        end
        if starts_new_block?(line)
          flush_paragraph(paragraph)
          quoted_paragraph = continues_quote?(line, quoted_paragraph)
        end
        if inside_fence?(line)
          # Delimiters and their contents stay visible but are never commands.
        elsif single_line_block?(line)
          read_prose(line)
          next
        elsif quote = line.match(/\A(?: {0,3}(?:[-+*]|[0-9]{1,9}[.)])[ \t]+)* {0,3}>(.*)\z/)
          quoted_paragraph = !quote[1].blank?
        elsif quoted_paragraph || line.blank? || line.matches?(/\A(?: {4}| {0,3}\t)/)
          # These blocks are literal, including a lazy quoted continuation.
        elsif opening = line.match(/\A((?: {0,3}(?:[-+*]|[0-9]{1,9}[.)])[ \t]+)*) {0,3}(`{3,}|~{3,})(.*)\z/)
          marker = opening[2]
          unless marker.starts_with?('`') && opening[3].includes?('`')
            @fence = marker
            @indentation = opening[1].gsub(/[^ \t]/, " ")
          end
        else
          paragraph << line
          next
        end
        @list_of_lines << {line, false}
        # A block separates prose even when the closing matcher accepts newlines.
        @list_of_prose << "[block]"
      end
      flush_paragraph(paragraph)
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

    # Headings end their own block, so indentation on the next line can
    # start a code block. The same holds for Setext underlines and breaks.
    private def single_line_block?(line : String) : Bool
      @inside_comment || line.matches?(/\A {0,3}(?:[#]{1,6}(?:[ \t]|\z)|(?:=+|-+|[*]{3,}|_{3,})[ \t]*\z)/)
    end

    private def starts_new_block?(line : String) : Bool
      line.blank? || single_line_block?(line) || line.matches?(/\A(?: {4}| {0,3}(?:[>\t]|`{3,}|~{3,}|(?:[-+*]|[0-9]{1,9}[.)])[ \t]+))/)
    end

    # Indented content only starts a code block outside a paragraph (GFM 4.4).
    private def paragraph_continues_with_indent?(line : String, paragraph : Array(String)) : Bool
      !paragraph.empty? && !line.blank? && line.matches?(/\A(?: {4}| {0,3}\t)/)
    end

    # An indented continuation cannot interrupt a quoted paragraph.
    private def continues_quote?(line : String, quoted_paragraph : Bool) : Bool
      quoted_paragraph && !line.blank? && line.matches?(/\A(?: {4}| {0,3}\t)/)
    end

    private def inside_fence?(line : String) : Bool
      return false if @fence.empty?
      # Dedenting out of a list ends its fenced block before this line.
      dedented = !@indentation.empty? && !line.blank? && !line.starts_with?(@indentation)
      if dedented || self.class.closes_fence?(line.lchop(@indentation), @fence)
        @fence = ""
        @indentation = ""
      end
      !dedented
    end

    private def flush_paragraph(paragraph : Array(String)) : Nil
      return if paragraph.empty?
      read_prose(paragraph.join('\n'))
      paragraph.clear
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
            visible << remaining[0, remaining.size - tail.size].gsub('\n', ' ')
            # Keep literal spans between prose tokens so a closing keyword
            # cannot join a number on the other side of an example.
            prose << "[code]"
            remaining = tail
          else
            prose << token
          end
        end
      end
      visible.to_s.split('\n').each do |part|
        @list_of_lines << {part, !part.matches?(/\A(?: {4}| {0,3}\t)/)}
      end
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
