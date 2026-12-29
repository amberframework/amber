require "../../spec_helper"

# Every character Unicode has: U+0000 to U+10FFFF without the surrogates.
private NUMBER_OF_CHARACTERS = 1_112_064_u32

private FAMILY_EMOJI = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
# A black flag and the tag characters that name the region.
private FLAG_OF_SCOTLAND = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
# "I want" in Persian, which is spelled with U+200C between its two parts.
private PERSIAN_WORD = "\u{645}\u{6CC}\u{200C}\u{62E}\u{648}\u{627}\u{647}\u{645}"

private def each_character(& : Char ->) : Nil
  (0_u32..0xD7FF_u32).each { |code_point| yield code_point.chr }
  (0xE000_u32..0x10FFFF_u32).each { |code_point| yield code_point.chr }
end

# The seven characters that separate mailboxes. A display name holds them in
# quotes.
private PUNCTUATION_FOR_QUOTES = {'<', '>', '"', ',', ';', ':', '@'}

# The limits as the guide states them, written out here on purpose: C0, DEL
# and U+0080 to U+009F, and the nine characters that set the reading direction.
private def listed_as_control?(char : Char) : Bool
  char <= '\u{1F}' || '\u{7F}' <= char <= '\u{9F}'
end

private DIRECTION_CHARACTERS = {
  '\u{202A}' => "U+202A", '\u{202B}' => "U+202B", '\u{202C}' => "U+202C", '\u{202D}' => "U+202D", '\u{202E}' => "U+202E",
  '\u{2066}' => "U+2066", '\u{2067}' => "U+2067", '\u{2068}' => "U+2068", '\u{2069}' => "U+2069",
}

# The text a mail reader shows for a header value or a display name.
private def shown_text(written : String) : String
  return written unless written.includes?("=?UTF-8?B?")
  String.build do |io|
    written.scan(/=\?UTF-8\?B\?([^?]*)\?=/) { |match| io << Base64.decode_string(match[1]) }
  end
end

private def message_raised(& : ->) : String?
  yield
  nil
rescue ex : Amber::Mailer::InvalidEmailError
  ex.message
end

describe Amber::Support::ControlCharacters do
  describe ".control_character?" do
    it "answers that a line break is a control character and a letter is not" do
      Amber::Support::ControlCharacters.control_character?('\n').should be_true
      Amber::Support::ControlCharacters.control_character?('a').should be_false
    end

    context "at the boundary: the first and last of C0, DEL and C1" do
      it "answers true" do
        ['\u{0}', '\u{1F}', '\u{7F}', '\u{80}', '\u{9F}'].each do |char|
          Amber::Support::ControlCharacters.control_character?(char).should be_true, char.inspect
        end
      end
    end

    context "just past the boundary: their neighbors and the characters of category C" do
      it "answers false" do
        [' ', '~', '\u{A0}', '\u{AD}', '\u{200C}', '\u{200D}', '\u{FEFF}', '\u{E000}', '\u{E0067}', '\u{10FFFF}'].each do |char|
          Amber::Support::ControlCharacters.control_character?(char).should be_false, char.inspect
        end
      end
    end
  end
end

describe Amber::Mailer::HeaderField do
  describe ".require_no_direction_character" do
    it "returns a text without them and names the one it refuses" do
      Amber::Mailer::HeaderField.require_no_direction_character("invoice.pdf", "The subject").should eq("invoice.pdf")
      expect_raises(Amber::Mailer::InvalidEmailError, "The subject holds U+202E, which sets the reading direction") do
        Amber::Mailer::HeaderField.require_no_direction_character("invoice\u{202E}fdp.exe", "The subject")
      end
    end

    context "at the boundary: the neighbors of both ranges" do
      it "returns the text" do
        ['\u{2029}', '\u{202F}', '\u{2065}', '\u{206A}'].each do |char|
          Amber::Mailer::HeaderField.require_no_direction_character("a#{char}b", "The subject").should eq("a#{char}b")
        end
      end
    end

    context "just past the boundary: all nine, first, in the middle and last" do
      it "raises with the name of the character" do
        DIRECTION_CHARACTERS.each do |char, written_name|
          ["#{char}ab", "a#{char}b", "ab#{char}"].each do |text|
            expect_raises(Amber::Mailer::InvalidEmailError, "The subject holds #{written_name}, which sets the reading direction") do
              Amber::Mailer::HeaderField.require_no_direction_character(text, "The subject")
            end
          end
        end
      end
    end
  end
end

describe "Amber::Mailer control characters" do
  # One walk over every character, in the middle of a subject and of a
  # display name without quotes.
  it "refuses exactly C0, DEL, C1 and the direction characters, and sends every other character unchanged" do
    number_of_characters = 0_u32
    number_of_refused_subjects = 0_u32
    number_of_refused_names = 0_u32
    number_of_names_for_quotes = 0_u32

    each_character do |char|
      number_of_characters += 1_u32
      text = "a#{char}b"
      ends_a_line = char == '\r' || char == '\n' || char == '\0'

      line = nil
      error = message_raised { line = Amber::Mailer::HeaderField.text_line("Subject", text, "The subject") }
      if ends_a_line
        error.should eq("The subject holds a line break or a NUL character")
      elsif written_name = DIRECTION_CHARACTERS[char]?
        error.should eq("The subject holds #{written_name}, which sets the reading direction")
      elsif listed_as_control?(char) && char != '\t'
        error.should eq("The subject holds a control character")
      else
        error.should be_nil, "U+#{char.ord.to_s(16)}: #{error}"
        shown = line.try { |written| shown_text(written.lchop("Subject: ").rchop("\r\n")) }
        shown.should eq(text), "U+#{char.ord.to_s(16)} arrives as #{shown.inspect}"
      end
      number_of_refused_subjects += 1_u32 if error

      mailbox = nil
      error = message_raised { mailbox = Amber::Mailer::Mailbox.parse("#{text} <ada@example.com>", "To address") }
      if ends_a_line
        error.should eq("To address holds a line break or a NUL character")
      elsif written_name = DIRECTION_CHARACTERS[char]?
        error.should eq("To address holds #{written_name}, which sets the reading direction")
      elsif listed_as_control?(char) || char.in?(PUNCTUATION_FOR_QUOTES)
        number_of_names_for_quotes += 1_u32 if char.in?(PUNCTUATION_FOR_QUOTES)
        error.should eq("To address is not one address; write a display name that holds punctuation in double quotes")
      else
        error.should be_nil, "U+#{char.ord.to_s(16)}: #{error}"
        written = mailbox.try(&.to_header.rchop(" <ada@example.com>"))
        shown = written.try { |name| shown_text(name).strip('"').gsub("\\\\", "\\") }
        shown.should eq(text), "U+#{char.ord.to_s(16)} arrives as #{shown.inspect}"
      end
      number_of_refused_names += 1_u32 if error
    end

    number_of_characters.should eq(NUMBER_OF_CHARACTERS)
    # 32 C0, DEL, 32 C1 and 9 for the direction. HTAB is allowed in a subject.
    number_of_refused_subjects.should eq(73_u32)
    # HTAB and the seven characters that need quotes are refused in a name.
    number_of_names_for_quotes.should eq(7_u32)
    number_of_refused_names.should eq(81_u32)
  end

  it "refuses all nine direction characters in every field, first, in the middle and last" do
    number_of_cases = 0_u8
    DIRECTION_CHARACTERS.each do |char, written_name|
      ["#{char}ab", "a#{char}b", "ab#{char}"].each do |text|
        fields = {
          "The subject"           => Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", subject: text),
          "The X-Campaign header" => Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", subject: "Hello", headers: {"X-Campaign" => text}),
          "Attachment file name"  => Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", subject: "Hello", attachments: [Amber::Mailer::Attachment.new(text, "x".to_slice, "text/plain")]),
        }
        {"A To address" => {[%(#{text} <ada@example.com>)], [] of String, [] of String}, "A Cc address" => {[] of String, [%("#{text}" <ada@example.com>)], [] of String}, "A Bcc address" => {[] of String, [] of String, [%("#{text}" <ada@example.com>)]}}.each do |described_as, (to, cc, bcc)|
          fields[described_as] = Amber::Mailer::Email.new(to: to, cc: cc, bcc: bcc, from: "app@example.com", subject: "Hello")
        end
        fields["The From address"] = Amber::Mailer::Email.new(to: ["ada@example.com"], from: %("#{text}" <app@example.com>), subject: "Hello")
        fields["The Reply-To address"] = Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", reply_to: %("#{text}" <app@example.com>), subject: "Hello")
        fields.each do |described_as, email|
          message_raised { email.validate! }.should eq("#{described_as} holds #{written_name}, which sets the reading direction")
          number_of_cases += 1_u8
        end
      end
    end
    # Nine characters at three places in eight fields.
    number_of_cases.should eq(216_u8)
  end

  it "sends the four neighbors of the direction characters in a quoted name and in a file name" do
    {'\u{2029}' => "%E2%80%A9", '\u{202F}' => "%E2%80%AF", '\u{2065}' => "%E2%81%A5", '\u{206A}' => "%E2%81%AA"}.each do |char, percent_encoded|
      ["#{char}ab", "a#{char}b", "ab#{char}"].each do |text|
        Amber::Mailer::Mailbox.parse(%("#{text}" <ada@example.com>), "To address").display_name.should eq(text)
        Amber::Mailer::HeaderField.file_name_parameter("filename", text).should eq("filename*=UTF-8''#{text.sub(char, percent_encoded)}")
      end
    end
  end

  it "accepts an Arabic and a Hebrew name, also with a right-to-left mark, in every field and writes it unchanged" do
    {
      "\u{0633}\u{0627}\u{0631}\u{0629}" => "%D8%B3%D8%A7%D8%B1%D8%A9",
      "\u{05D9}\u{05E2}\u{05DC}"         => "%D7%99%D7%A2%D7%9C",
      "\u{05D9}\u{05E2}\u{05DC}\u{200F}" => "%D7%99%D7%A2%D7%9C%E2%80%8F",
    }.each do |text, percent_encoded|
      quoted = %("#{text}" <ada@example.com>)
      email = Amber::Mailer::Email.new(to: [quoted], cc: [quoted], bcc: [quoted], from: quoted, reply_to: quoted, subject: text, headers: {"X-Campaign" => text}, attachments: [Amber::Mailer::Attachment.new(text, "x".to_slice, "text/plain")])
      message_raised { email.validate! }.should be_nil
      list_of_lines = email.to_mime.lines
      encoded_name = "=?UTF-8?B?#{Base64.strict_encode(text)}?="
      {"From", "To", "Cc", "Reply-To"}.each do |field|
        list_of_lines.should contain("#{field}: #{encoded_name} <ada@example.com>")
      end
      {"Subject", "X-Campaign"}.each { |field| list_of_lines.should contain("#{field}: #{encoded_name}") }
      list_of_lines.should contain("Content-Disposition: attachment; filename*=UTF-8''#{percent_encoded}")
      # A Bcc name is accepted, and stands nowhere in the message.
      email.list_of_bcc_mailboxes.map(&.display_name).should eq([text])
      list_of_lines.any?(&.starts_with?("Bcc")).should be_false
    end
  end

  it "checks a Bcc name and the number of recipients before delivery, and builds a message that holds neither" do
    email = Amber::Mailer::Email.new(to: ["ada@example.com"], bcc: [%("a\u{202E}b" <ada@example.com>)], from: "app@example.com", subject: "Hello")
    message_raised { email.validate! }.should eq("A Bcc address holds U+202E, which sets the reading direction")
    email.to_mime.lines.any?(&.starts_with?("Bcc")).should be_false

    email = Amber::Mailer::Email.new(to: [] of String, from: "app@example.com", subject: "Hello")
    message_raised { email.validate! }.should eq("The email has no recipients")
    email.to_mime.lines.should contain("Subject: Hello")
  end

  it "refuses a line break first, in the middle and last in every field" do
    ["\r", "\n", "\0", "\r\n"].each do |line_break|
      ["#{line_break}ab", "a#{line_break}b", "ab#{line_break}"].each do |text|
        {
          "The subject"           => Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", subject: text),
          "The X-Campaign header" => Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", subject: "Hello", headers: {"X-Campaign" => text}),
          "Attachment file name"  => Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", subject: "Hello", attachments: [Amber::Mailer::Attachment.new(text, "x".to_slice, "text/plain")]),
        }.each do |described_as, email|
          message_raised { email.validate! }.should eq("#{described_as} holds a line break or a NUL character")
        end
        message_raised { Amber::Mailer::Mailbox.parse("#{text} <ada@example.com>", "To address") }.should eq("To address holds a line break or a NUL character")
      end
    end
  end

  it "refuses a direction character in each field alone and names the field" do
    text = "a\u{202E}b"
    address = "#{text} <ada@example.com>"
    {
      "The subject"           => Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", subject: text),
      "The X-Campaign header" => Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", subject: "Hello", headers: {"X-Campaign" => text}),
      "The From address"      => Amber::Mailer::Email.new(to: ["ada@example.com"], from: address, subject: "Hello"),
      "A To address"          => Amber::Mailer::Email.new(to: [address], from: "app@example.com", subject: "Hello"),
      "A Cc address"          => Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", subject: "Hello", cc: [address]),
      "A Bcc address"         => Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", subject: "Hello", bcc: [address]),
      "The Reply-To address"  => Amber::Mailer::Email.new(to: ["ada@example.com"], from: "app@example.com", subject: "Hello", reply_to: address),
    }.each do |described_as, email|
      message_raised { email.validate! }.should eq("#{described_as} holds U+202E, which sets the reading direction")
    end
  end

  it "parses an address in a program that requires the mailbox alone" do
    output = IO::Memory.new
    status = Process.run(FixtureCompiler.executable, ["run", "--no-color", "spec/fixtures/mailer/mailbox_alone.cr"], output: output, error: output)
    status.success?.should be_true, output.to_s
    output.to_s.should eq("Ada <ada@example.com>\n#{FAMILY_EMOJI}\nTo holds U+202E, which sets the reading direction\n")
  end

  {"a joined emoji" => FAMILY_EMOJI, "the flag of Scotland" => FLAG_OF_SCOTLAND, "a Persian word with a joiner" => PERSIAN_WORD}.each do |description, text|
    it "delivers #{description} in the subject, a custom header, a display name and a file name" do
      email = Amber::Mailer::Email.new(
        to: ["#{text} <ada@example.com>"],
        from: "app@example.com",
        subject: "Hello #{text}",
        text_body: text,
        headers: {"X-Campaign" => text},
        attachments: [Amber::Mailer::Attachment.new("#{text}.txt", "x".to_slice, "text/plain")],
      )
      Amber::Mailer::MemoryAdapter.new.deliver(email).error.should be_nil

      unfolded = email.to_mime.gsub("\r\n ", " ")
      value_of = ->(name : String) { unfolded.lines.find!(&.starts_with?("#{name}: ")).lchop("#{name}: ") }
      shown_text(value_of.call("Subject")).should eq("Hello #{text}")
      shown_text(value_of.call("X-Campaign")).should eq(text)
      shown_text(value_of.call("To").rchop(" <ada@example.com>")).should eq(text)
      unfolded.should contain("filename*=UTF-8''#{URI.encode_path_segment(text)}.txt")
    ensure
      Amber::Mailer::MemoryAdapter.clear
    end
  end
end
