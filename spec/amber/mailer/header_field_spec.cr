require "../../spec_helper"

private def email_with(**fields) : Amber::Mailer::Email
  Amber::Mailer::Email.new(**{to: ["alice@example.com"], from: "app@example.com", subject: "Hello", text_body: "Body"}.merge(fields))
end

private def header_block(mime : String) : String
  mime.split("\r\n\r\n", 2).first
end

private def header_names(mime : String) : Array(String)
  header_block(mime).split("\r\n").reject(&.starts_with?(' ')).map(&.split(':', 2).first)
end

describe "Amber::Mailer message headers" do
  describe "a value holding a line break" do
    {
      "a CRLF"    => "Hello\r\nBcc: attacker@evil.example",
      "a lone LF" => "Hello\nBcc: attacker@evil.example",
      "a lone CR" => "Hello\rBcc: attacker@evil.example",
      "a NUL"     => "Hello\u0000there",
    }.each do |description, value|
      it "refuses a subject holding #{description}" do
        expect_raises(Amber::Mailer::InvalidEmailError, "The subject") do
          email_with(subject: value).to_mime
        end
      end

      it "refuses a custom header value holding #{description}" do
        expect_raises(Amber::Mailer::InvalidEmailError, "The X-Campaign header") do
          email_with(headers: {"X-Campaign" => value}).to_mime
        end
      end
    end

    it "refuses a From address holding a line break" do
      expect_raises(Amber::Mailer::InvalidEmailError, "The From address") do
        email_with(from: "app@example.com\r\nBcc: attacker@evil.example").to_mime
      end
    end

    it "refuses a To address holding a line break" do
      expect_raises(Amber::Mailer::InvalidEmailError, "A To address") do
        email_with(to: ["alice@example.com\r\nBcc: attacker@evil.example"]).to_mime
      end
    end

    it "refuses a Cc address holding a line break" do
      expect_raises(Amber::Mailer::InvalidEmailError, "A Cc address") do
        email_with(cc: ["carol@example.com\nBcc: attacker@evil.example"]).to_mime
      end
    end

    it "refuses a Reply-To address holding a line break" do
      expect_raises(Amber::Mailer::InvalidEmailError, "The Reply-To address") do
        email_with(reply_to: "reply@example.com\r\nBcc: attacker@evil.example").to_mime
      end
    end

    it "refuses an attachment file name holding a line break" do
      attachment = Amber::Mailer::Attachment.new("a.txt\"\r\nContent-Type: text/html", "x".to_slice, "text/plain")

      expect_raises(Amber::Mailer::InvalidEmailError, "Attachment file name") do
        email_with(attachments: [attachment]).to_mime
      end
    end

    it "refuses an attachment file name holding a NUL character (RFC 2183 section 2.3)" do
      Amber::Mailer::HeaderField.file_name_parameter("filename", "ab").should eq("filename=\"ab\"")
      attachment = Amber::Mailer::Attachment.new("a\u0000b", "x".to_slice, "text/plain")

      error = expect_raises(Amber::Mailer::InvalidEmailError) do
        email_with(attachments: [attachment]).to_mime
      end
      error.message.should eq("Attachment file name holds a line break or a NUL character")
    end
  end

  it "refuses a custom header name that is not a header name" do
    {"X-One\r\nBcc", "X One", "X:One", ""}.each do |name|
      expect_raises(Amber::Mailer::InvalidEmailError, "Header name") do
        email_with(headers: {name => "value"}).to_mime
      end
    end
  end

  it "refuses an attachment media type that is not type/subtype" do
    attachment = Amber::Mailer::Attachment.new("a.txt", "x".to_slice, "text/plain\r\nX-Injected: 1")

    expect_raises(Amber::Mailer::InvalidEmailError, "Attachment media type") do
      email_with(attachments: [attachment]).to_mime
    end
  end

  it "refuses an address that is empty or holds a space or an angle bracket" do
    {
      ""                                    => "A To address holds no address",
      "   "                                 => "A To address holds no address",
      "alice smith@example.com"             => "A To address is not one address of the form name@domain",
      "alice@example.com> <bob@example.com" => "A To address is not one address of the form name@domain",
      "Alice <>"                            => "A To address is not one address of the form name@domain",
    }.each do |address, message|
      expect_raises(Amber::Mailer::InvalidEmailError, message) do
        email_with(to: [address]).to_mime
      end
    end
  end

  it "writes exactly the headers the email holds" do
    mime = email_with(cc: ["carol@example.com"], reply_to: "reply@example.com", headers: {"X-Campaign" => "launch"}).to_mime

    header_names(mime).should eq(["MIME-Version", "Date", "Message-ID", "From", "To", "Subject", "Cc", "Reply-To", "X-Campaign", "Content-Type", "Content-Transfer-Encoding"])
  end

  it "writes a subject outside ASCII as encoded words of at most 75 characters" do
    subject = "Résumé \u{1F600} " * 12

    mime = email_with(subject: subject).to_mime

    subject_lines = header_block(mime).split("\r\n").skip_while { |line| !line.starts_with?("Subject:") }.take_while { |line| line.starts_with?("Subject:") || line.starts_with?(' ') }
    subject_lines.each { |line| line.bytesize.should be <= 76 }
    list_of_words = subject_lines.map { |line| line.lchop("Subject:").strip }.reject(&.empty?)
    list_of_words.each do |word|
      word.size.should be <= 75
      word.should start_with("=?UTF-8?B?")
      word.should end_with("?=")
    end
    decoded = list_of_words.join { |word| String.new(Base64.decode(word.lchop("=?UTF-8?B?").rchop("?="))) }
    decoded.should eq(subject)
  end

  it "writes a display name outside ASCII as an encoded word and keeps the address" do
    mime = email_with(from: "René <rene@example.com>").to_mime

    header_block(mime).should contain("From: =?UTF-8?B?#{Base64.strict_encode("René")}?= <rene@example.com>\r\n")
  end

  it "writes an attachment file name outside ASCII in the RFC 2231 form" do
    attachment = Amber::Mailer::Attachment.new("résumé.pdf", "x".to_slice, "application/pdf")

    mime = email_with(attachments: [attachment]).to_mime

    mime.should contain("Content-Disposition: attachment; filename*=UTF-8''r%C3%A9sum%C3%A9.pdf\r\n")
  end

  it "escapes a quote in an attachment file name" do
    attachment = Amber::Mailer::Attachment.new(%(a"b.txt), "x".to_slice, "text/plain")

    mime = email_with(attachments: [attachment]).to_mime

    mime.should contain(%(Content-Disposition: attachment; filename="a\\"b.txt"\r\n))
  end
end

describe "Amber::Mailer message bodies" do
  it "writes an HTML body as quoted-printable" do
    mime = email_with(text_body: nil, html_body: %(<a href="https://example.com/reset?token=4142&id=20">Reset</a>)).to_mime

    mime.should contain("Content-Transfer-Encoding: quoted-printable\r\n")
    mime.should contain("token=3D4142&id=3D20")
    mime.split("\r\n\r\n", 2).last.should_not contain("token=4142")
  end

  it "writes every body, in every message structure, as quoted-printable" do
    attachment = Amber::Mailer::Attachment.new("a.txt", "x".to_slice, "text/plain")
    {
      email_with(text_body: "a=b\nnext"),
      email_with(text_body: nil, html_body: "a=b\nnext"),
      email_with(text_body: "a=b\nnext", html_body: "a=b\nnext"),
      email_with(text_body: "a=b\nnext", attachments: [attachment]),
      email_with(text_body: nil, html_body: "a=b\nnext", attachments: [attachment]),
      email_with(text_body: "a=b\nnext", html_body: "a=b\nnext", attachments: [attachment]),
    }.each do |email|
      mime = email.to_mime

      mime.should contain("a=3Db\r\nnext")
      mime.should_not contain("a=b")
      mime.gsub("\r\n", "").should_not contain("\n")
      mime.gsub("\r\n", "").should_not contain("\r")
    end
  end
end

describe "Amber::Mailer header lines" do
  it "folds a long ASCII subject at spaces, within 78 characters a line" do
    subject = (["word"] * 120).join(' ')

    mime = email_with(subject: subject).to_mime

    list_of_lines = header_block(mime).split("\r\n")
    list_of_lines.each { |line| line.size.should be <= 78 }
    start = list_of_lines.index!(&.starts_with?("Subject: "))
    unfolded = list_of_lines[start].lchop("Subject: ") + list_of_lines[(start + 1)..].take_while(&.starts_with?(' ')).join
    unfolded.should eq(subject)
  end

  it "keeps every header line within 998 characters whatever the subject holds" do
    subject = ("a" * 990) + " Bcc: attacker@evil.example " + ("b" * 2000)

    mime = email_with(subject: subject).to_mime

    header_block(mime).split("\r\n").each { |line| line.size.should be <= 998 }
    header_names(mime).should_not contain("Bcc")
  end

  it "keeps every header line within 998 characters whatever a custom header holds" do
    mime = email_with(headers: {"X-Token" => "t" * 5000}).to_mime

    header_block(mime).split("\r\n").each { |line| line.size.should be <= 998 }
  end

  it "refuses a custom header with the name of a header the mailer writes" do
    {"From", "to", "CC", "Bcc", "Reply-To", "Subject", "Date", "Sender", "MIME-Version", "Content-Type", "content-transfer-encoding"}.each do |name|
      expect_raises(Amber::Mailer::InvalidEmailError, "written by the mailer itself") do
        email_with(headers: {name => "value"}).to_mime
      end
    end
  end

  it "refuses a custom header name longer than 64 characters" do
    expect_raises(Amber::Mailer::InvalidEmailError, "Header name") do
      email_with(headers: {"X-#{"a" * 80}" => "value"}).to_mime
    end
  end

  it "gives every mailer error one base class" do
    Amber::Mailer::InvalidEmailError.new("x").should be_a(Amber::Mailer::Error)
    Amber::Mailer::SMTPError.new("x").should be_a(Amber::Mailer::Error)
  end
end

describe Amber::Mailer::MimeBuilder do
  describe ".check_headers" do
    it "accepts the shortest type and subtype in the attachment field" do
      attachment = Amber::Mailer::Attachment.new("a", "x".to_slice, "a/b")
      email = email_with(attachments: [attachment])
      Amber::Mailer::MimeBuilder.check_headers(email)
      email.to_mime.should contain("Content-Type: a/b; name=\"a\"\r\n")
    end

    context "at the boundary: RFC 2045 section 5.1 with the complete 998-byte field" do
      it "accounts for the file name when measuring the media type" do
        media_type = "a/" + "b" * 972
        field = "Content-Type: #{media_type}; name=\"a\""
        field.bytesize.should eq(998)
        attachment = Amber::Mailer::Attachment.new("a", "x".to_slice, media_type)
        email = email_with(attachments: [attachment])
        Amber::Mailer::MimeBuilder.check_headers(email)
        email.to_mime.should contain("#{field}\r\n")
      end

      it "accepts every RFC 2045 token character in the type and subtype" do
        token = "!#$%&'*+-.^_`{|}~09AZaz"
        attachment = Amber::Mailer::Attachment.new("a", "x".to_slice, "#{token}/#{token}")
        email = email_with(attachments: [attachment])
        Amber::Mailer::MimeBuilder.check_headers(email)
        email.to_mime.should contain("Content-Type: #{token}/#{token}; name=\"a\"\r\n")
      end

      it "counts a long ASCII name and an RFC 2231 encoded name toward the 998-byte field" do
        {"a" * 100, "é" * 30}.each do |file_name|
          parameter = Amber::Mailer::HeaderField.file_name_parameter("name", file_name)
          media_type = "a/" + "b" * (998 - "Content-Type: a/; ".bytesize - parameter.bytesize)
          field = "Content-Type: #{media_type}; #{parameter}"
          field.bytesize.should eq(998)
          email = email_with(attachments: [Amber::Mailer::Attachment.new(file_name, "x".to_slice, media_type)])
          Amber::Mailer::MimeBuilder.check_headers(email)
          email.to_mime.should contain("#{field}\r\n")

          longer = email_with(attachments: [Amber::Mailer::Attachment.new(file_name, "x".to_slice, media_type + "b")])
          expected = "Attachment media type and name exceed the 998-character Content-Type line limit"
          error = expect_raises(Amber::Mailer::InvalidEmailError) { Amber::Mailer::MimeBuilder.check_headers(longer) }
          error.message.should eq(expected)
          error = expect_raises(Amber::Mailer::InvalidEmailError) { longer.to_mime }
          error.message.should eq(expected)
        end
      end
    end

    context "just past the boundary: an absent subtype or one extra byte" do
      it "refuses each tspecial, a space, a control character and a non-ASCII letter in either part" do
        characters = {"(", ")", "<", ">", "@", ",", ";", ":", "\\", "\"", "/", "[", "]", "?", "=", " ", "\t", "\u007F", "é"}
        characters.flat_map { |character| ["a#{character}/b", "a/b#{character}"] }.each do |value|
          attachment = Amber::Mailer::Attachment.new("a", "x".to_slice, value)
          error = expect_raises(Amber::Mailer::InvalidEmailError) do
            Amber::Mailer::MimeBuilder.check_headers(email_with(attachments: [attachment]))
          end
          error.message.should eq("Attachment media type #{value.inspect} is not a valid media type")
        end
      end

      it "names a missing or invalid type during preflight" do
        {"", "a/", "a/ b"}.each do |value|
          attachment = Amber::Mailer::Attachment.new("a", "x".to_slice, value)
          error = expect_raises(Amber::Mailer::InvalidEmailError) do
            Amber::Mailer::MimeBuilder.check_headers(email_with(attachments: [attachment]))
          end
          error.message.should eq("Attachment media type \"#{value}\" is not a valid media type")
        end
      end

      it "refuses an overlong field during preflight and serialization" do
        attachment = Amber::Mailer::Attachment.new("a", "x".to_slice, "a/" + "b" * 973)
        email = email_with(attachments: [attachment])
        expected = "Attachment media type and name exceed the 998-character Content-Type line limit"
        error = expect_raises(Amber::Mailer::InvalidEmailError) { Amber::Mailer::MimeBuilder.check_headers(email) }
        error.message.should eq(expected)
        error = expect_raises(Amber::Mailer::InvalidEmailError) { email.to_mime }
        error.message.should eq(expected)
      end
    end
  end
end

describe Amber::Mailer::HeaderField do
  describe ".require_helo_domain" do
    it "preserves an address literal" do
      Amber::Mailer::HeaderField.require_helo_domain("[127.0.0.1]").should eq("[127.0.0.1]")
    end

    context "at the boundary: RFC 5321 section 4.5.3.1.2" do
      it "allows four full labels" do
        label = "a" * 63
        domain = "#{label}.#{label}.#{label}.#{label}"
        domain.bytesize.should eq(255)
        Amber::Mailer::HeaderField.require_helo_domain(domain).should eq(domain)
      end
    end

    context "just past the boundary: an empty domain, 64-byte label or 256-byte domain" do
      it "identifies the exact refused domain" do
        label = "x" * 63
        {"", label + "x", "#{label}.#{label}.#{label}.#{"a" * 62}.b"}.each do |domain|
          error = expect_raises(Amber::Mailer::InvalidEmailError) { Amber::Mailer::HeaderField.require_helo_domain(domain) }
          error.message.should eq("HELO domain #{domain.inspect} is not a domain name or an address literal")
        end
      end
    end
  end

  describe ".file_name_parameter" do
    it "writes the smallest attachment name in both MIME fields" do
      attachment = Amber::Mailer::Attachment.new("a", "x".to_slice, "text/plain")
      mime = email_with(attachments: [attachment]).to_mime
      mime.should contain("Content-Type: text/plain; name=\"a\"\r\n")
      mime.should contain("Content-Disposition: attachment; filename=\"a\"\r\n")
    end

    context "at the boundary: 998 bytes after quoting or RFC 2231 encoding" do
      it "counts every escape and the entire Content-Disposition prefix" do
        {
          "a" * 954        => "filename=\"#{"a" * 954}\"",
          "a" * 952 + "\"" => "filename=\"#{"a" * 952}\\\"\"",
          "a" * 942 + "é"  => "filename*=UTF-8''#{"a" * 942}%C3%A9",
        }.each do |file_name, expected|
          parameter = Amber::Mailer::HeaderField.file_name_parameter("filename", file_name)
          parameter.should eq(expected)
          field = "Content-Disposition: attachment; #{parameter}"
          field.bytesize.should eq(998)
          attachment = Amber::Mailer::Attachment.new(file_name, "x".to_slice, "text/plain")
          email_with(attachments: [attachment]).to_mime.should contain("#{field}\r\n")
        end
      end
    end

    context "just past the boundary: missing, malformed or 999 bytes on the wire" do
      it "refuses an empty file name" do
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          Amber::Mailer::HeaderField.file_name_parameter("filename", "")
        end
        error.message.should eq("Attachment file name must not be empty")
      end

      it "rejects a line break before checking the encoded size" do
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          Amber::Mailer::HeaderField.file_name_parameter("filename", "a" * 999 + "\n")
        end
        error.message.should eq("Attachment file name holds a line break or a NUL character")
      end

      it "refuses U+202E, which would show the program invoiceexe.pdf" do
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          Amber::Mailer::HeaderField.file_name_parameter("filename", "invoice\u{202E}fdp.exe")
        end
        error.message.should eq("Attachment file name holds U+202E, which sets the reading direction")
      end

      it "refuses one extra byte and leaves the next attachment unchanged" do
        {"a" * 955, "a" * 953 + "\"", "a" * 943 + "é", "a" * 999}.each do |file_name|
          attachment = Amber::Mailer::Attachment.new(file_name, "x".to_slice, "text/plain")
          error = expect_raises(Amber::Mailer::InvalidEmailError) do
            email_with(attachments: [attachment]).to_mime
          end
          error.message.should eq("Attachment file name exceeds the 998-character Content-Disposition line limit")
          Amber::Mailer::HeaderField.file_name_parameter("filename", "a").should eq("filename=\"a\"")
        end
      end
    end
  end

  describe ".text_line" do
    it "writes an RFC 2047 section 2 encoded word" do
      Amber::Mailer::HeaderField.text_line("Subject", "é", "The subject").should eq("Subject: =?UTF-8?B?w6k=?=\r\n")
    end

    context "at the boundary: the first encoded word and the 76th column" do
      it "leaves empty text empty, writes ASCII directly and encodes one character" do
        header_block(email_with(subject: "").to_mime).should contain("Subject: \r\n")
        header_block(email_with(subject: "x").to_mime).should contain("Subject: x\r\n")
        header_block(email_with(subject: "é").to_mime).should contain("Subject: =?UTF-8?B?w6k=?=\r\n")
      end

      it "uses the last column before folding a one-character longer field name" do
        text = "é" + "a" * 43
        word = "=?UTF-8?B?#{Base64.strict_encode(text)}?="
        word.bytesize.should eq(72)
        mime = email_with(headers: {"XX" => text, "XXX" => text}).to_mime
        header_block(mime).should contain("XX: #{word}\r\n")
        header_block(mime).should contain("XXX:\r\n #{word}\r\n")
      end

      it "fits 45 bytes in one word with an 85-byte Subject field budget" do
        text = "é" + "a" * 43
        field = Amber::Mailer::HeaderField.text_line("Subject", text, "The subject")
        field.bytesize.should eq(85)
        field.should eq("Subject:\r\n =?UTF-8?B?#{Base64.strict_encode(text)}?=\r\n")
        email_with(subject: text).to_mime.should contain(field)
      end
    end

    context "just past the boundary: byte 46" do
      it "starts a new word before the triggering character and preserves both chunks" do
        {"é" + "a" * 43 => "b", "a" * 44 => "é"}.each do |first, last|
          text = first + last
          text.bytesize.should eq(46)
          field = Amber::Mailer::HeaderField.text_line("Subject", text, "The subject")
          field.should eq("Subject:\r\n =?UTF-8?B?#{Base64.strict_encode(first)}?=\r\n =?UTF-8?B?#{Base64.strict_encode(last)}?=\r\n")
          field.bytesize.should eq(104)
          field.split("\r\n").each { |line| line.bytesize.should be <= 76 }
        end
      end

      it "rejects a malformed subject before folding and leaves the next message intact" do
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          email_with(subject: "é" * 23 + "\r").to_mime
        end
        error.message.should eq("The subject holds a line break or a NUL character")
        header_block(email_with(subject: "é").to_mime).should contain("Subject: =?UTF-8?B?w6k=?=\r\n")
      end
    end
  end

  describe ".address_line" do
    it "preserves quoted spaces and commas between mailboxes" do
      quoted = Amber::Mailer::Mailbox.parse(%("A, B" <a@b>), "To")
      other = Amber::Mailer::Mailbox.parse("c@d", "To")
      field = Amber::Mailer::HeaderField.address_line("To", [quoted, other])
      field.should eq(%(To: "A, B" <a@b>, c@d\r\n))
    end

    context "at the boundary: the first display word fills column 76" do
      it "moves the address to the next physical line" do
        text = "é" + "a" * 43
        mailbox = Amber::Mailer::Mailbox.parse("#{text} <a@b>", "To")
        field = Amber::Mailer::HeaderField.address_line("To", [mailbox])
        field.should eq("To: =?UTF-8?B?#{Base64.strict_encode(text)}?=\r\n <a@b>\r\n")
      end
    end

    context "just past the boundary: one more display byte" do
      it "keeps both display words, the address and the next mailbox in order" do
        first = "é" + "a" * 43
        mime = email_with(to: ["#{first}b <a@b>", "c@d"]).to_mime
        header_block(mime).should contain("To: =?UTF-8?B?#{Base64.strict_encode(first)}?=\r\n =?UTF-8?B?Yg==?= <a@b>, c@d\r\n")
      end

      it "refuses a line break before writing the display name" do
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          email_with(to: ["#{"é" * 23}\n <a@b>"]).to_mime
        end
        error.message.should eq("A To address holds a line break or a NUL character")
      end
    end
  end
end

describe Amber::Mailer::HeaderField, "RFC 5322 limits" do
  describe ".address_line" do
    it "writes the shortest To field" do
      recipient = Amber::Mailer::Mailbox.parse("a@b", "To")
      Amber::Mailer::HeaderField.address_line("To", [recipient]).should eq("To: a@b\r\n")
    end

    context "at the boundary: RFC 5322 section 2.1.1 allows 998 characters" do
      it "includes the field prefix and angle brackets in its byte budget" do
        recipient = "#{"a" * 988} <a@b>"
        field = "To: #{recipient}"
        field.bytesize.should eq(998)
        header_block(email_with(to: [recipient]).to_mime).should contain("#{field}\r\n")
      end
    end

    context "just past the boundary: an address or separator needs column 999" do
      it "names the field for an overlong ASCII display name" do
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          email_with(to: ["#{"a" * 989} <a@b>"]).to_mime
        end
        error.message.should eq("The To header exceeds 998 characters on one line")
      end

      it "folds a long encoded display name between its encoded words instead" do
        field = Amber::Mailer::HeaderField.address_line("To", [Amber::Mailer::Mailbox.parse("#{"é" * 330} <a@b>", "To")])
        field.should end_with("<a@b>\r\n")
        field.split("\r\n").each { |line| line.bytesize.should be <= 76 }
      end

      it "counts the comma left on the first line when the second mailbox folds" do
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          email_with(to: ["#{"a" * 988} <a@b>", "c@d"]).to_mime
        end
        error.message.should eq("The To header exceeds 998 characters on one line")
      end
    end
  end

  describe ".text_line" do
    it "writes a one-character Subject and preserves an empty field" do
      Amber::Mailer::HeaderField.text_line("Subject", "a", "The subject").should eq("Subject: a\r\n")
      Amber::Mailer::HeaderField.text_line("Subject", "", "The subject").should eq("Subject: \r\n")
    end

    context "at the boundary: RFC 5322 sections 2.1.1 and 2.2" do
      it "retains HTAB, space and tilde, and writes 989 characters after the prefix" do
        header_block(email_with(subject: "a\t b~").to_mime).should contain("Subject: a\t b~\r\n")
        word = "a" * 989
        field = Amber::Mailer::HeaderField.text_line("Subject", word, "The subject")
        field.should eq("Subject: #{word}\r\n")
        field.bytesize.should eq(1000)
      end
    end

    context "just past the boundary: a long word or forbidden control character" do
      it "switches to encoded words at character 990" do
        field = Amber::Mailer::HeaderField.text_line("Subject", "x" * 990, "The subject")
        field.should start_with("Subject:\r\n =?UTF-8?B?")
        field.should end_with("?=\r\n")
        field.should_not contain("x" * 990)
        field.split("\r\n").each { |line| line.bytesize.should be <= 998 }
      end

      it "refuses individual controls and accepts the next valid subject" do
        {"\u0008", "\u001f", "\u007f", "\u0080", "\u009f"}.each do |control|
          error = expect_raises(Amber::Mailer::InvalidEmailError) { email_with(subject: control).to_mime }
          error.message.should eq("The subject holds a control character")
        end
        email_with(subject: "~").to_mime.should contain("Subject: ~\r\n")
        # U+00A0, the first character past the C1 controls, is written as an encoded word.
        email_with(subject: "\u00a0").to_mime.should contain("Subject: =?UTF-8?B?wqA=?=\r\n")
      end

      it "refuses the same controls in a custom header value and keeps HTAB, space and tilde" do
        {"\u0008", "\u001f", "\u007f", "\u0080", "\u009f"}.each do |control|
          error = expect_raises(Amber::Mailer::InvalidEmailError) { email_with(headers: {"X-Campaign" => control}).to_mime }
          error.message.should eq("The X-Campaign header holds a control character")
        end
        header_block(email_with(headers: {"X-Campaign" => "a\t b~"}).to_mime).should contain("X-Campaign: a\t b~\r\n")
      end
    end
  end

  describe ".require_custom_header_name" do
    it "keeps the spelling of a valid custom field" do
      Amber::Mailer::HeaderField.require_custom_header_name("X-Campaign").should eq("X-Campaign")
    end

    context "at the boundary: 1 and 64 printable ASCII characters" do
      it "serializes both names" do
        {"X", "X" * 64}.each do |field_name|
          header_block(email_with(headers: {field_name => "a"}).to_mime).should contain("#{field_name}: a\r\n")
        end
      end
    end

    context "just past the boundary: missing or 65 characters" do
      it "identifies the exact name" do
        {"", "X" * 65}.each do |field_name|
          error = expect_raises(Amber::Mailer::InvalidEmailError) { Amber::Mailer::HeaderField.require_custom_header_name(field_name) }
          error.message.should eq("Header name \"#{field_name}\" is not a valid header name")
        end
      end
    end
  end
end

describe Amber::Mailer::MimeBuilder do
  describe ".build" do
    it "writes one new Message-ID per serialization under RFC 5322 section 3.6.4" do
      email = email_with
      first = header_block(email.to_mime).split("\r\n").select(&.starts_with?("Message-ID: "))
      second = header_block(email.to_mime).split("\r\n").select(&.starts_with?("Message-ID: "))
      first.size.should eq(1)
      second.size.should eq(1)
      first.first.matches?(/\AMessage-ID: <[0-9a-f]{32}@example\.com>\z/).should be_true
      first.should_not eq(second)
    end

    context "at the boundary: one caller-supplied Message-ID" do
      it "keeps the original value regardless of field name case" do
        mime = email_with(headers: {"message-id" => "<one@example.com>"}).to_mime
        header_block(mime).should contain("message-id: <one@example.com>\r\n")
        header_names(mime).select { |field| field.downcase == "message-id" }.size.should eq(1)
      end
    end

    context "just past the boundary: a second Message-ID" do
      it "refuses duplicate IDs" do
        email = email_with(headers: {"Message-ID" => "<one@example.com>", "message-id" => "<two@example.com>"})
        error = expect_raises(Amber::Mailer::InvalidEmailError) { email.to_mime }
        error.message.should eq("An email can hold only one Message-ID")
      end
    end
  end

  describe ".check_headers" do
    it "checks an email that needs an automatic Message-ID" do
      Amber::Mailer::MimeBuilder.check_headers(email_with).should be_nil
    end

    context "at the boundary: one supplied ID" do
      it "accepts a nonempty ID" do
        Amber::Mailer::MimeBuilder.check_headers(email_with(headers: {"Message-ID" => "<one@example.com>"})).should be_nil
      end
    end

    context "just past the boundary: an empty or blank ID" do
      it "rejects blank content before delivery" do
        {"", " "}.each do |message_id|
          error = expect_raises(Amber::Mailer::InvalidEmailError) do
            Amber::Mailer::MimeBuilder.check_headers(email_with(headers: {"Message-ID" => message_id}))
          end
          error.message.should eq("Message-ID must not be blank")
        end
      end
    end

    # RFC 5322 section 3.6.4 msg-id, `<id-left@id-right>`, on one line of at
    # most 998 characters: "Message-ID: " leaves 986 for the value (#1965).
    context "at the boundary: the shortest and longest msg-id" do
      it "writes <a@b>, a no-fold-literal id-right and a 986-character ID unchanged" do
        header_block(email_with(headers: {"Message-ID" => "<a@b>"}).to_mime).should contain("Message-ID: <a@b>\r\n")
        {"<a.b@[127.0.0.1]>", "<a@[]>", "<!#$%&'*+-/=?^_`{|}~@x.y>"}.each do |message_id|
          header_block(email_with(headers: {"Message-ID" => message_id}).to_mime).should contain("Message-ID: #{message_id}\r\n")
        end
        longest = "<#{"a" * 982}@b>"
        longest.bytesize.should eq(986)
        line = "Message-ID: #{longest}"
        line.bytesize.should eq(998)
        header_block(email_with(headers: {"Message-ID" => longest}).to_mime).should contain("#{line}\r\n")
      end
    end

    context "just past the boundary: a value that is not one msg-id" do
      it "refuses missing brackets, a missing @ and every other malformed shape with the exact message" do
        {"a@b", "<ab>", "<a@b", "a@b>", "<@b>", "<a@>", "<a..b@c>", "<.a@b>", "<a@b.>", " <a@b>", "<a@b> ",
         "<a b@c>", "<a@b@c>", "<a@[b\\c]>", "<a@[b]c>", "<é@b>", "<a@b>, <c@d>"}.each do |message_id|
          error = expect_raises(Amber::Mailer::InvalidEmailError) do
            Amber::Mailer::MimeBuilder.check_headers(email_with(headers: {"Message-ID" => message_id}))
          end
          error.message.should eq("Message-ID #{message_id.inspect} is not one <id-left@id-right> msg-id (RFC 5322 section 3.6.4)")
        end
      end

      it "refuses invalid UTF-8, C0, DEL, NUL and C1 bytes with the msg-id message, through check_headers and delivery_refusal" do
        {String.new(Bytes[0x3C, 0x61, 0xFF, 0x40, 0x62, 0x3E]), "<a\u001F@b>", "<a@b\u007F>", "<a\0@b>", "<a@b\u0085>"}.each do |message_id|
          expected = "Message-ID #{message_id.inspect} is not one <id-left@id-right> msg-id (RFC 5322 section 3.6.4)"
          email = email_with(headers: {"Message-ID" => message_id})
          error = expect_raises(Amber::Mailer::InvalidEmailError) do
            Amber::Mailer::MimeBuilder.check_headers(email)
          end
          error.message.should eq(expected)
          refusal = email.delivery_refusal || fail("expected a refusal for #{message_id.inspect}")
          refusal.is_successful.should be_false
          refusal.error.should eq("Email was not sent: #{expected}")
        end
      end

      it "refuses a 987-character ID, one past the one-line room, instead of writing encoded words" do
        message_id = "<#{"a" * 983}@b>"
        message_id.bytesize.should eq(987)
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          email_with(headers: {"Message-ID" => message_id}).to_mime
        end
        error.message.should eq("Message-ID exceeds the 986 characters that fit on one 998-character header line")
      end
    end
  end
end

# Expects *email* to be refused with *message* by the serializer and by the
# memory adapter, which then stores nothing.
private def expect_refusal_before_delivery(email : Amber::Mailer::Email, message : String) : Nil
  error = expect_raises(Amber::Mailer::InvalidEmailError) { email.to_mime }
  error.message.should eq message

  Amber::Mailer::MemoryAdapter.clear
  Amber::Mailer::MemoryAdapter.new.deliver(email).should eq Amber::Mailer::DeliveryResult.new(is_successful: false, error: "Email was not sent: #{message}")
  Amber::Mailer::MemoryAdapter.count.should eq 0
end

describe "The name of a custom header (RFC 5322 section 2.2)" do
  context "at the boundary: the characters beside space, colon and DEL" do
    it "writes a name holding !, 9, ; or ~, alone or between letters" do
      {'!', '9', ';', '~'}.each do |character|
        {character.to_s, "X#{character}Y"}.each do |name|
          email = email_with(headers: {name => "value"})
          header_names(email.to_mime).should eq ["MIME-Version", "Date", "Message-ID", "From", "To", "Subject", name, "Content-Type", "Content-Transfer-Encoding"]
          header_block(email.to_mime).should contain("\r\n#{name}: value\r\n")
        end
      end
    end
  end

  context "just past the boundary: space, colon and DEL between letters" do
    it "refuses each name before delivery" do
      {
        "X Y"      => %(Header name "X Y" is not a valid header name),
        "X:Y"      => %(Header name "X:Y" is not a valid header name),
        "X\u007FY" => %(Header name "X\\u007FY" is not a valid header name),
      }.each do |name, message|
        expect_refusal_before_delivery(email_with(headers: {name => "value"}), message)
      end
    end
  end

  context "just past the boundary: no name, 65 bytes and a name the mailer writes" do
    it "refuses each name before delivery" do
      {
        ""         => %(Header name "" is not a valid header name),
        "X" * 65   => %(Header name "#{"X" * 65}" is not a valid header name),
        "SUBJECT"  => %(Header name "SUBJECT" is written by the mailer itself; set it through the email's own field),
        "Reply-To" => %(Header name "Reply-To" is written by the mailer itself; set it through the email's own field),
      }.each do |name, message|
        expect_refusal_before_delivery(email_with(headers: {name => "value"}), message)
      end
    end
  end

  it "delivers one Message-ID override, and refuses a blank or a second one before delivery" do
    expect_refusal_before_delivery(email_with(headers: {"Message-ID" => " "}), "Message-ID must not be blank")
    expect_refusal_before_delivery(email_with(headers: {"Message-ID" => "<one@example.com>", "MESSAGE-ID" => "<two@example.com>"}), "An email can hold only one Message-ID")

    email = email_with(headers: {"Message-ID" => "<one@example.com>"})
    Amber::Mailer::MemoryAdapter.new.deliver(email).is_successful.should be_true
    header_names(email.to_mime).should eq ["MIME-Version", "Date", "From", "To", "Subject", "Message-ID", "Content-Type", "Content-Transfer-Encoding"]
    header_block(email.to_mime).should contain("\r\nMessage-ID: <one@example.com>\r\n")
  end
end

describe "Folding a text header at column 78 (RFC 5322 section 2.1.1)" do
  {
    {"the first line", "#{"a" * 60} #{"b" * 8}", ["Subject: #{"a" * 60} #{"b" * 8}"]},
    {"the second line", "#{"a" * 69} #{"b" * 70} #{"c" * 6}", ["Subject: #{"a" * 69}", " #{"b" * 70} #{"c" * 6}"]},
  }.each do |description, value, list_of_lines|
    context "at the boundary: a last word that ends in column 78 of #{description}" do
      it "keeps the word on that line" do
        list_of_lines.last.bytesize.should eq 78
        field = Amber::Mailer::HeaderField.text_line("Subject", value, "The subject")

        field.should eq(list_of_lines.join("\r\n") + "\r\n")
        field.gsub("\r\n ", " ").should eq "Subject: #{value}\r\n"
        header_block(email_with(subject: value).to_mime).should contain("\r\n#{field}")
      end
    end
  end

  {
    {"the first line", "#{"a" * 60} #{"b" * 9}", ["Subject: #{"a" * 60}", " #{"b" * 9}"]},
    {"the second line", "#{"a" * 69} #{"b" * 70} #{"c" * 7}", ["Subject: #{"a" * 69}", " #{"b" * 70}", " #{"c" * 7}"]},
  }.each do |description, value, list_of_lines|
    context "just past the boundary: a last word that would end in column 79 of #{description}" do
      it "moves the word to the next line behind one space, and unfolds to the same value" do
        (list_of_lines[-2].bytesize + list_of_lines[-1].bytesize).should eq 79
        field = Amber::Mailer::HeaderField.text_line("Subject", value, "The subject")

        field.should eq(list_of_lines.join("\r\n") + "\r\n")
        field.gsub("\r\n ", " ").should eq "Subject: #{value}\r\n"
        header_block(email_with(subject: value).to_mime).should contain("\r\n#{field}")
      end
    end
  end
end

describe "The two parts of an attachment's media type (RFC 2045 section 5.1)" do
  context "at the boundary: one character on each side of the slash" do
    it "writes a/b as it is" do
      email = email_with(attachments: [Amber::Mailer::Attachment.new("a.txt", "x".to_slice, "a/b")])

      email.to_mime.should contain(%(\r\nContent-Type: a/b; name="a.txt"\r\nContent-Transfer-Encoding: base64\r\n))
    end
  end

  context "just past the boundary: a part missing, or one forbidden character in it" do
    it "refuses each type before the attachment is encoded or the email delivered" do
      {
        "/b"        => %(Attachment media type "/b" is not a valid media type),
        "a/"        => %(Attachment media type "a/" is not a valid media type),
        "ab"        => %(Attachment media type "ab" is not a valid media type),
        "(a/b"      => %|Attachment media type "(a/b" is not a valid media type|,
        "a)/b"      => %|Attachment media type "a)/b" is not a valid media type|,
        "a/b;"      => %(Attachment media type "a/b;" is not a valid media type),
        "a/b\u007F" => %(Attachment media type "a/b\\u007F" is not a valid media type),
      }.each do |media_type, message|
        email = email_with(attachments: [Amber::Mailer::Attachment.new("a.txt", "x".to_slice, media_type)])
        error = expect_raises(Amber::Mailer::InvalidEmailError) { Amber::Mailer::MimeBuilder.check_headers(email) }
        error.message.should eq message
        expect_refusal_before_delivery(email, message)
      end
    end
  end
end
