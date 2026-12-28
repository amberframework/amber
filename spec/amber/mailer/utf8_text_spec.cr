require "../../spec_helper"

# One field of an email that carries text, with the name its refusal gives.
enum Utf8TextSpecField
  Subject
  CustomHeader
  TextBody
  HtmlBody
  AttachmentFileName

  def described_as : String
    case self
    in .subject?              then "The subject"
    in .custom_header?        then "The X-Campaign header"
    in .text_body?            then "The text body"
    in .html_body?            then "The HTML body"
    in .attachment_file_name? then "Attachment file name"
    end
  end
end

# Byte sequences RFC 3629 does not allow, each one step outside a limit.
private LIST_OF_MALFORMED_SEQUENCES = {
  "a byte no text holds, 0xFF"                      => Bytes[0xFF],
  "a continuation byte alone, 0x80"                 => Bytes[0x80],
  "an overlong two-byte form of U+007F"             => Bytes[0xC1, 0xBF],
  "an overlong three-byte form of U+07FF"           => Bytes[0xE0, 0x9F, 0xBF],
  "an overlong four-byte form of U+FFFF"            => Bytes[0xF0, 0x8F, 0xBF, 0xBF],
  "the first surrogate, U+D800"                     => Bytes[0xED, 0xA0, 0x80],
  "the last surrogate, U+DFFF"                      => Bytes[0xED, 0xBF, 0xBF],
  "the first value past the last character, 110000" => Bytes[0xF4, 0x90, 0x80, 0x80],
  "a four-byte character without its last byte"     => Bytes[0xF4, 0x8F, 0xBF],
}

# The first and last character of each UTF-8 length, and both neighbors of
# the surrogates. The control characters among them, U+0000, U+007F and
# U+0080, may stand in a body only, so U+0020, U+007E and U+00A0 stand beside
# them for the headers.
private LIST_OF_EDGE_CHARACTERS = ['\0', ' ', '~', '\u{7F}', '\u{80}', '\u{A0}', '\u{7FF}', '\u{800}', '\u{D7FF}', '\u{E000}', '\u{FFFF}', '\u{10000}', '\u{10FFFF}']

private def text_from(*list_of_parts : Bytes) : String
  String.build { |io| list_of_parts.each { |part| io.write(part) } }
end

# The malformed bytes first, in the middle and last in otherwise valid text.
private def list_of_texts_with(malformed : Bytes) : Array(String)
  plain = "Zoë".to_slice
  [text_from(malformed, plain), text_from(plain, malformed, plain), text_from(plain, malformed)]
end

# An email whose every text field holds *text* when *fields_with_text*
# includes the field, and "Zoë" otherwise.
private def email_where(fields_with_text : Array(Utf8TextSpecField), text : String) : Amber::Mailer::Email
  value_of = ->(field : Utf8TextSpecField) { fields_with_text.includes?(field) ? text : "Zoë" }
  Amber::Mailer::Email.new(
    to: ["alice@example.com"],
    from: "app@example.com",
    subject: value_of.call(Utf8TextSpecField::Subject),
    headers: {"X-Campaign" => value_of.call(Utf8TextSpecField::CustomHeader)},
    text_body: value_of.call(Utf8TextSpecField::TextBody),
    html_body: value_of.call(Utf8TextSpecField::HtmlBody),
    attachments: [Amber::Mailer::Attachment.new(value_of.call(Utf8TextSpecField::AttachmentFileName), Bytes[0xFF], "text/plain")],
  )
end

private def message_raised(& : ->) : String?
  yield
  nil
rescue ex : Amber::Mailer::InvalidEmailError
  ex.message
end

private def refusal_in(result : Amber::Mailer::DeliveryResult?) : String?
  if result && (message = result.error)
    message.lchop("Email was not sent: ")
  end
end

# What every way to check or send *email* answers: `nil` for accepted. The
# SMTP adapter is asked only when a refusal is expected, and points at a port
# nothing listens on, so a connection attempt would give another error.
private def list_of_answers(email : Amber::Mailer::Email, is_refused : Bool) : Array(String?)
  list_of_answers = [
    message_raised { email.validate! },
    message_raised { email.to_mime },
    refusal_in(email.delivery_refusal),
    refusal_in(Amber::Mailer::MemoryAdapter.new.deliver(email)),
  ] of String?
  if is_refused
    adapter = Amber::Mailer::SMTPAdapter.new(host: "127.0.0.1", port: 1, use_tls: false)
    list_of_answers << refusal_in(adapter.deliver(email))
  end
  list_of_answers
end

describe Amber::Mailer::Utf8Text do
  before_each { Amber::Mailer::MemoryAdapter.clear }
  after_each { Amber::Mailer::MemoryAdapter.clear }

  describe ".require" do
    it "returns valid text unchanged" do
      Amber::Mailer::Utf8Text.require("Zoë", "The subject").should eq("Zoë")
    end

    context "at the boundary: the first and last character of each UTF-8 length" do
      it "accepts the empty text" do
        Amber::Mailer::Utf8Text.require("", "The subject").should eq("")
      end

      LIST_OF_EDGE_CHARACTERS.each do |char|
        it "accepts U+#{char.ord.to_s(16, upcase: true)}" do
          Amber::Mailer::Utf8Text.require(char.to_s, "The subject").should eq(char.to_s)
        end
      end
    end

    context "just past the boundary: bytes RFC 3629 does not allow" do
      LIST_OF_MALFORMED_SEQUENCES.each do |description, malformed|
        it "refuses #{description}" do
          error = expect_raises(Amber::Mailer::InvalidEmailError) do
            Amber::Mailer::Utf8Text.require(String.new(malformed), "The subject")
          end
          error.message.should eq("The subject is not valid UTF-8")
        end
      end
    end
  end

  # Walks every combination of fields that hold malformed text, for every
  # malformed sequence and place in the text.
  it "names the first malformed field the same way on every way to send" do
    list_of_fields = Utf8TextSpecField.values
    number_of_cases = 0_u32

    LIST_OF_MALFORMED_SEQUENCES.each do |description, malformed|
      list_of_texts_with(malformed).each do |text|
        (0...(1 << list_of_fields.size)).each do |combination|
          list_of_bad_fields = list_of_fields.select { |field| combination.bit(field.value) == 1 }
          email = email_where(list_of_bad_fields, text)
          first_bad_field = list_of_bad_fields.first?
          expected = first_bad_field ? "#{first_bad_field.described_as} is not valid UTF-8" : nil

          list_of_answers(email, is_refused: !first_bad_field.nil?).each do |answer|
            answer.should eq(expected), "#{description} in #{list_of_bad_fields}: #{answer.inspect}"
          end
          Amber::Mailer::MemoryAdapter.count.should eq(first_bad_field ? 0 : 1)
          Amber::Mailer::MemoryAdapter.clear
          number_of_cases += 1_u32
        end
      end
    end

    number_of_cases.should eq(864_u32)
  end

  it "sends each edge character a header may hold unchanged in every field" do
    # `Char#control?`, which `HeaderField.text_line` asks, counts the private
    # use character U+E000 as a control character, so a header refuses it.
    LIST_OF_EDGE_CHARACTERS.reject(&.control?).each do |char|
      text = "a#{char}b"
      message = email_where(Utf8TextSpecField.values, text).to_mime
      quoted = Amber::Mailer::QuotedPrintable.encode(text)

      message.should contain(Amber::Mailer::HeaderField.text_line("Subject", text, "The subject"))
      message.should contain(Amber::Mailer::HeaderField.text_line("X-Campaign", text, "The X-Campaign header"))
      message.should contain("Content-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n#{quoted}\r\n")
      message.should contain("Content-Type: text/html; charset=UTF-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n#{quoted}\r\n")
      message.should contain(Amber::Mailer::HeaderField.file_name_parameter("filename", text))
    end
  end

  it "sends the edge characters that only a body may hold unchanged in both bodies" do
    {'\0' => "a=00b", '\u{7F}' => "a=7Fb", '\u{80}' => "a=C2=80b", '\u{E000}' => "a=EE=80=80b"}.each do |char, quoted|
      text = "a#{char}b"
      email = Amber::Mailer::Email.new(to: ["alice@example.com"], from: "app@example.com", subject: "Hello", text_body: text, html_body: text)

      list_of_answers(email, is_refused: false).uniq.should eq([nil])
      email.to_mime.scan("quoted-printable\r\n\r\n#{quoted}\r\n").size.should eq(2)
    end
  end

  it "names the body in an email without attachments" do
    malformed = String.new(Bytes[0xFF])
    {"The text body" => {malformed, nil}, "The HTML body" => {nil, malformed}}.each do |described_as, (text_body, html_body)|
      email = Amber::Mailer::Email.new(to: ["alice@example.com"], from: "app@example.com", subject: "Hello", text_body: text_body, html_body: html_body)
      list_of_answers(email, is_refused: true).uniq.should eq(["#{described_as} is not valid UTF-8"])
    end
  end

  it "accepts an email without bodies and an attachment of any bytes" do
    every_byte = Bytes.new(256) { |index| index.to_u8 }
    attachment = Amber::Mailer::Attachment.new("data.bin", every_byte)
    email = Amber::Mailer::Email.new(to: ["alice@example.com"], from: "app@example.com", subject: "Hello", attachments: [attachment])

    list_of_answers(email, is_refused: false).uniq.should eq([nil])
    # The mailer writes base64 in lines of 76 characters.
    email.to_mime.delete("\r\n").should contain(Base64.strict_encode(every_byte))
  end
end

describe Amber::Mailer::Mailbox do
  describe ".plain_phrase?" do
    it "answers that words of ASCII letters are plain" do
      Amber::Mailer::Mailbox.plain_phrase?("Ada Lovelace").should be_true
    end

    context "at the boundary: one word of one character" do
      it "answers that it is plain" do
        Amber::Mailer::Mailbox.plain_phrase?("a").should be_true
      end

      it "answers that the first and last characters a plain word may hold are plain" do
        Amber::Mailer::Mailbox.plain_phrase?(" ").should be_true
        Amber::Mailer::Mailbox.plain_phrase?("~").should be_true
      end
    end

    context "just past the boundary: text outside ASCII and malformed text" do
      it "answers that the empty text, U+001F, U+007F and U+0080 are not plain" do
        ["", "\u{1F}", "\u{7F}", "\u{80}"].map { |text| Amber::Mailer::Mailbox.plain_phrase?(text) }.should eq([false, false, false, false])
      end

      it "answers that valid text outside ASCII is not plain" do
        Amber::Mailer::Mailbox.plain_phrase?("Zoë").should be_false
      end

      it "answers that malformed text is not plain instead of raising" do
        Amber::Mailer::Mailbox.plain_phrase?(String.new(Bytes[0x58, 0xFF])).should be_false
      end

      it "writes the valid text as an encoded word and refuses the malformed text" do
        Amber::Mailer::HeaderField.phrase("Zoë").should eq("=?UTF-8?B?Wm/Dqw==?=")
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          Amber::Mailer::HeaderField.phrase(String.new(Bytes[0x58, 0xFF]))
        end
        error.message.should eq("A display name is not valid UTF-8")
      end
    end
  end
end
