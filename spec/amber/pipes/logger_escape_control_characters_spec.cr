require "../../spec_helper"

# The escape `Logger.escape_control_characters` writes for *char*.
private def visible_escape(char : Char) : String
  case char
  when '\r' then "\\r"
  when '\n' then "\\n"
  when '\t' then "\\t"
  when '\e' then "\\e"
  else           "\\u%04X" % char.ord
  end
end

# Every C0 control, DEL and every C1 control.
private CONTROL_CHARACTERS = ((0x00..0x1F).to_a + (0x7F..0x9F).to_a).map(&.chr)

module Amber::Pipe
  describe Logger do
    describe ".escape_control_characters" do
      it "escapes each C0 control, DEL and each C1 control alone, at the start, in the middle and at the end" do
        CONTROL_CHARACTERS.size.should eq 65
        CONTROL_CHARACTERS.each do |char|
          escaped = visible_escape(char)
          Logger.escape_control_characters(char.to_s).should eq escaped
          Logger.escape_control_characters("#{char}ab").should eq "#{escaped}ab"
          Logger.escape_control_characters("a#{char}b").should eq "a#{escaped}b"
          Logger.escape_control_characters("ab#{char}").should eq "ab#{escaped}"
        end
      end

      it "names CR, LF, TAB and ESC and writes the others as four hex digits" do
        Logger.escape_control_characters("\r\n\t\e").should eq "\\r\\n\\t\\e"
        Logger.escape_control_characters("\u0000").should eq "\\u0000"
        Logger.escape_control_characters("\u007F").should eq "\\u007F"
        Logger.escape_control_characters("\u0085").should eq "\\u0085"
      end

      context "at the boundary: the first and last character of each control range" do
        it "escapes U+0000, U+001F, U+007F, U+0080 and U+009F" do
          Logger.escape_control_characters("\u0000\u001F\u007F\u0080\u009F").should eq "\\u0000\\u001F\\u007F\\u0080\\u009F"
        end
      end

      context "just past the boundary: one character outside each control range" do
        it "keeps U+0020, U+007E and U+00A0 next to the escaped edges" do
          # U+001F and U+0020, U+007E and U+007F, U+009F and U+00A0.
          Logger.escape_control_characters("\u001F \u007E\u007F\u009F\u00A0").should eq "\\u001F ~\\u007F\\u009F\u00A0"
          Logger.escape_control_characters(" ").should eq " "
          Logger.escape_control_characters(" ").should_not eq "\\u0020"
          Logger.escape_control_characters("~").should eq "~"
          Logger.escape_control_characters("~").should_not eq "\\u007E"
          Logger.escape_control_characters("\u00A0").should eq "\u00A0"
        end
      end

      it "writes each byte that is not valid UTF-8 as two hex digits" do
        # 0x85 and 0x9B alone are C1 controls in an 8-bit terminal.
        Logger.escape_control_characters(String.new(Bytes[0x61, 0x85, 0x9B, 0xFF, 0x62])).should eq "a\\x85\\x9B\\xFFb"
        Logger.escape_control_characters(String.new(Bytes[0x80])).should eq "\\x80"
      end

      it "returns printable text, an empty value and a backslash unchanged, without a copy" do
        ["", "page=2 & more", "caf\u00E9 \u{1F600}", "C:\\path\\n"].each do |printable|
          Logger.escape_control_characters(printable).should be(printable)
        end
      end
    end
  end
end
