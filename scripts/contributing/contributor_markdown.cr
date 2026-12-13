module Contributing
  # Separates contribution instructions from examples. Fence markers follow
  # GitHub Flavored Markdown section 4.5, including longer closing fences.
  class ContributorMarkdown
    @list_of_lines = [] of {String, Bool}
    @list_of_prose = [] of String
    # Keep HTML examples opaque to the same readers as Markdown examples.
    # Quoted attributes may contain a greater-than sign. A tag name must
    # end at whitespace or the closing bracket, so <prefix> stays prose.
    # Consume escaped backslashes in pairs before testing for an escaped
    # opening delimiter. Inside a span, backslashes are literal (GFM 6.1).
    private INLINE_TOKEN = /\\[\\\x60<]|\x60+|<!--|<\/?(?:pre|code|blockquote|q|kbd|samp|textarea|script|style|xmp|listing)(?:\s(?:[^>"']|"[^"]*"|'[^']*')*)?>/i

    # GFM 4.5 disallows a backtick in a backtick fence's info string.
    # Use the same rule for paragraph interruption and fence entry so a
    # rejected opener remains available to the inline span reader.
    private FENCE_OPENING = /\A((?: {0,3}(?:[-+*]|[0-9]{1,9}[.)]) +)*) {0,3}(?:(\x60{3,})[^\x60]*|(~{3,}).*)\z/

    @list_of_example_tags = [] of String
    @inside_comment = false
    @fence = ""
    @indentation = ""
    @list_of_item_indents = [] of String

    # Code is literal, including apparent HTML delimiters. An HTML comment
    # outside code can span multiple lines and contains no commands.
    def initialize(text : String)
      quoted_paragraph = false
      paragraph = [] of String
      text.each_line(chomp: true) do |source_line|
        line = expand_tabs(source_line)
        next if consumes_example_line?(line)
        # GFM 5.2: a continuation fence is relative to the list item's
        # content column. Keep the original line for section and token rules.
        previous_indent = current_item_indent
        indentation = enclosing_indent(line, !paragraph.empty? || quoted_paragraph)
        relative = line.lchop(indentation)
        next if continues_container_text?(relative, line, paragraph, quoted_paragraph, previous_indent != indentation)
        if !@inside_comment && list_item_starts_with_code?(relative, indentation)
          flush_paragraph(paragraph)
          quoted_paragraph = false
          keep_example(line)
          next
        end
        if paragraph_continues_with_indent?(relative, paragraph)
          paragraph << line
          next
        end
        if starts_new_block?(relative)
          flush_paragraph(paragraph)
          quoted_paragraph = continues_quote?(relative, quoted_paragraph)
        end
        if !@list_of_example_tags.empty? || single_line_block?(relative)
          read_prose(line)
        elsif quote = relative.match(/\A(?: {0,3}(?:[-+*]|[0-9]{1,9}[.)])[ \t]+)* {0,3}>(.*)\z/)
          quoted_paragraph = !quote[1].blank?
          keep_example(line)
        elsif literal_block?(relative, indentation, quoted_paragraph)
          keep_example(line)
        else
          paragraph << line
        end
      end
      flush_paragraph(paragraph)
    end

    private def consumes_example_line?(line : String) : Bool
      if !@list_of_example_tags.empty?
        read_prose(line)
      elsif inside_fence?(line)
        keep_example(line)
      else
        return false
      end
      true
    end

    private def continues_container_text?(relative : String, line : String, paragraph : Array(String), quoted : Bool, left_item : Bool) : Bool
      # At the content column, the current item still owns its paragraph.
      # A dedent can instead start a sibling numbered other than one.
      return false if !quoted && (left_item || paragraph.empty?)
      return false unless ordered_continuation?(relative) || (quoted && lazy_quote_marker?(relative))
      if quoted
        keep_example(line)
      else
        paragraph << line
      end
      true
    end

    # An unquoted Setext underline cannot change a quoted paragraph into
    # a heading. Three hyphens are a thematic break and end the quotation.
    private def lazy_quote_marker?(line : String) : Bool
      line.matches?(/\A {0,3}(?:=+|-{1,2}|[+*]) *\z/)
    end

    # GFM 2.2 measures indent in columns, with tab stops every four columns.
    private def expand_tabs(line : String) : String
      return line unless line.includes?('\t')
      offset = 0_u8
      String.build do |expanded|
        line.each_char do |character|
          if character == '\t'
            (4_u8 - offset).times { expanded << ' ' }
            offset = 0_u8
          else
            expanded << character
            offset = (offset + 1_u8) & 3_u8
          end
        end
      end
    end

    private def current_item_indent : String
      @list_of_item_indents.last? || ""
    end

    private def enclosing_indent(line : String, paragraph_open : Bool) : String
      # A lazy continuation uses the previous list context even if its text
      # is flush left. Only a new block can discard the saved content column.
      if paragraph_open && !starts_new_block?(line)
        indentation = @list_of_item_indents.last?
        return "" if indentation && !line.starts_with?(indentation)
      end
      until @list_of_item_indents.empty?
        indentation = @list_of_item_indents.last
        return indentation if line.blank? || line.starts_with?(indentation)
        @list_of_item_indents.pop
      end
      ""
    end

    # GFM 4.1 gives a thematic break priority over a sequence of list
    # markers. Tabs have already been expanded at four-column stops.
    private def thematic_break?(line : String) : Bool
      line.matches?(/\A {0,3}(?:(?:[*] *){3,}|(?:- *){3,}|(?:_ *){3,})\z/)
    end

    # Records each content column and classifies the opening line too.
    private def list_item_starts_with_code?(line : String, indentation : String) : Bool
      while item = line.match(/\A( {0,3}(?:[-+*]|[0-9]{1,9}[.)]))( +|\z)(.*)\z/)
        return false if thematic_break?(line)
        # GFM 5.2 gives a blank first line one implicit space after the
        # marker. Five or more spaces start indented code after that space.
        padding = item[2]
        content = item[3]
        implicit = content.empty? || padding.starts_with?("     ")
        indentation += item[1].gsub(/[^ ]/, " ") + (implicit ? " " : padding)
        @list_of_item_indents << indentation
        return !content.empty? if implicit
        line = content
      end
      false
    end

    private def literal_block?(line : String, indentation : String, quoted_paragraph : Bool) : Bool
      return true if quoted_paragraph || line.blank? || line.matches?(/\A(?: {4}| {0,3}\t)/)
      return false unless opening = line.match(FENCE_OPENING)
      @fence = opening[2]? || opening[3]
      @indentation = indentation + opening[1].gsub(/[^ \t]/, " ")
      true
    end

    private def keep_example(line : String) : Nil
      @list_of_lines << {line, false}
      # Preserve the break between a closing keyword and a later number.
      @list_of_prose << "[block]"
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
      # Soft breaks stay inside a paragraph. Independent prose blocks
      # must not join a closing verb to a number in another block.
      @list_of_prose.join("\n[block]\n")
    end

    # Headings end their own block, so indentation on the next line can
    # start a code block. Standalone HTML comments have the same boundary,
    # including when the closing delimiter is on a later line.
    private def single_line_block?(line : String) : Bool
      @inside_comment || thematic_break?(line) || line.matches?(/\A(?: {0,3}(?:[-+*]|[0-9]{1,9}[.)]) {1,4})* {0,3}(?:<!--|[#]{1,6}(?:[ \t]|\z)|(?:=+|-+|[*]{3,}|_{3,})[ \t]*\z)/)
    end

    # GFM 5.2 allows only a nonempty item numbered one to interrupt
    # prose. A new list or another item in an existing list may start at
    # any number, including zero. Leading zeros still represent one.
    private def ordered_continuation?(line : String) : Bool
      line.matches?(/\A {0,3}[0-9]{1,9}[.)](?: |\z)/) &&
        !line.matches?(/\A {0,3}0{0,8}1[.)] +\S/)
    end

    private def starts_new_block?(line : String) : Bool
      line.blank? || single_line_block?(line) || line.matches?(FENCE_OPENING) || line.matches?(/\A(?: {4}| {0,3}(?:[>\t]|(?:[-+*]|[0-9]{1,9}[.)])[ \t]+))/)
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

    # A nested quotation or code element ends at its matching closer.
    private def track_example_tag(token : String) : Nil
      return unless tag = token.match(/\A<\/?([a-zA-Z]+)/)
      element = tag[1].downcase
      if token.starts_with?("</")
        @list_of_example_tags.pop if @list_of_example_tags.last? == element
      else
        @list_of_example_tags << element
      end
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
        before, token, remaining = remaining.partition(INLINE_TOKEN)
        if @list_of_example_tags.empty?
          visible << before
          prose << before
        end
        if token.starts_with?('\\')
          visible << token
          prose << token
        elsif token == "<!--"
          @inside_comment = true
        elsif token.starts_with?('<')
          track_example_tag(token)
          visible << "[example]"
          prose << "[example]"
        elsif !token.empty? && @list_of_example_tags.empty?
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
