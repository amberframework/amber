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
    {"", "   ", "alice smith@example.com", "alice@example.com> <bob@example.com", "Alice <>"}.each do |address|
      expect_raises(Amber::Mailer::InvalidEmailError) do
        email_with(to: [address]).to_mime
      end
    end
  end

  it "writes exactly the headers the email holds" do
    mime = email_with(cc: ["carol@example.com"], reply_to: "reply@example.com", headers: {"X-Campaign" => "launch"}).to_mime

    header_names(mime).should eq(["MIME-Version", "Date", "From", "To", "Subject", "Cc", "Reply-To", "X-Campaign", "Content-Type", "Content-Transfer-Encoding"])
  end

  it "writes a subject outside ASCII as encoded words of at most 75 characters" do
    subject = "Résumé \u{1F600} " * 12

    mime = email_with(subject: subject).to_mime

    subject_lines = header_block(mime).split("\r\n").skip_while { |line| !line.starts_with?("Subject: ") }.take_while { |line| line.starts_with?("Subject: ") || line.starts_with?(' ') }
    list_of_words = subject_lines.map { |line| line.lchop("Subject: ").strip }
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

describe Amber::Mailer::HeaderField do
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
end
