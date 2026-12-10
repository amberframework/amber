module Amber::Markdown::Rule
  struct Paragraph
    include Rule

    def match(parser : Parser, container : Node) : MatchValue
      MatchValue::None
    end

    def continue(parser : Parser, container : Node) : ContinueStatus
      parser.blank ? ContinueStatus::Stop : ContinueStatus::Continue
    end

    def token(parser : Parser, container : Node) : Nil
      return unless container.text[0]? == '['

      has_reference_defs = false
      # Footnote lines are set aside so the link definitions after them are
      # read too, then put back for `Parser::Block` to collect.
      footnote_text = String::Builder.new

      while container.text[0]? == '['
        if (footnote_bytesize = leading_footnote_bytesize(container.text)) > 0
          footnote_text << container.text.byte_slice(0, footnote_bytesize)
          container.text = container.text.byte_slice(footnote_bytesize)
        elsif (pos = parser.inline_lexer.reference(container.text, parser.refmap)) > 0
          container.text = container.text.byte_slice(pos)
          has_reference_defs = true
        else
          break
        end
      end

      container.text = footnote_text.to_s + container.text unless footnote_text.empty?
      container.unlink if has_reference_defs && container.text.each_char.all? &.ascii_whitespace?
    end

    # Returns the size of the footnote definition lines *text* starts with, or
    # 0 when its first line is not one.
    private def leading_footnote_bytesize(text : String) : Int32
      bytesize = 0
      text.each_line(chomp: false) do |line|
        break unless line.chomp.matches?(Parser::Block::FOOTNOTE_DEF_PATTERN)
        bytesize += line.bytesize
      end
      bytesize
    end

    def can_contain?(type)
      false
    end

    def accepts_lines? : Bool
      true
    end
  end
end
