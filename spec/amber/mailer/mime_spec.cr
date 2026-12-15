require "../../spec_helper"

describe Amber::Mailer::MimeBuilder do
  describe ".build" do
    context "at the boundary: RFC 2045 section 6.8 Base64 line widths" do
      it "emits zero, one or two body lines before the closing delimiter" do
        {
          ""       => "",
          "x"      => "eA==\r\n",
          "x" * 57 => Base64.strict_encode("x" * 57) + "\r\n",
          "x" * 58 => Base64.strict_encode("x" * 57) + "\r\neA==\r\n",
        }.each do |plain, expected|
          attachment = Amber::Mailer::Attachment.new("a", plain.to_slice, "a/b")
          email = Amber::Mailer::Email.new(to: ["a@b"], from: "c@d", text_body: "ok", attachments: [attachment])
          tail = email.to_mime.split("Content-Disposition: attachment; filename=\"a\"\r\n\r\n", 2).last
          tail.should start_with("#{expected}------=_Amber_")
          tail.should end_with("--\r\n")
        end
      end
    end

    context "just past the boundary: a malformed attachment type" do
      it "refuses an invalid media type before encoding the body" do
        attachment = Amber::Mailer::Attachment.new("a", "x".to_slice, "a/")
        email = Amber::Mailer::Email.new(to: ["a@b"], from: "c@d", attachments: [attachment])
        error = expect_raises(Amber::Mailer::InvalidEmailError) { Amber::Mailer::MimeBuilder.build(email) }
        error.message.should eq("Attachment media type \"a/\" is not a valid media type")
      end
    end

    context "just past the boundary: body text holding the boundary prefix (RFC 2046 section 5.1.1)" do
      it "encodes the prefix as =3D_Amber_ so only the real delimiters start a line with it" do
        email = Amber::Mailer::Email.new(to: ["a@b"], from: "c@d", text_body: "----=_Amber_x", html_body: "<p>----=_Amber_y</p>")
        mime = Amber::Mailer::MimeBuilder.build(email)
        mime.should contain("----=3D_Amber_x")
        mime.should contain("<p>----=3D_Amber_y</p>")
        boundary = mime.scan(/boundary="([^"]+)"/).first[1]
        list_of_prefixed_lines = mime.lines.select(&.includes?("=_Amber_"))
        list_of_prefixed_lines.should eq [
          %(Content-Type: multipart/alternative; boundary="#{boundary}"),
          "--#{boundary}", "--#{boundary}", "--#{boundary}--",
        ]
      end
    end

    it "generates headers for a basic email" do
      email = Amber::Mailer::Email.new(
        to: ["alice@example.com"],
        from: "sender@example.com",
        subject: "Test Subject",
        text_body: "Hello",
      )

      mime = Amber::Mailer::MimeBuilder.build(email)
      mime.should contain("MIME-Version: 1.0")
      mime.should contain("From: sender@example.com")
      mime.should contain("To: alice@example.com")
      mime.should contain("Subject: Test Subject")
      mime.should contain("Date: ")
    end

    it "joins multiple To addresses with commas" do
      email = Amber::Mailer::Email.new(
        to: ["a@example.com", "b@example.com"],
        from: "sender@example.com",
        text_body: "Hello",
      )

      mime = Amber::Mailer::MimeBuilder.build(email)
      mime.should contain("To: a@example.com, b@example.com")
    end

    it "includes Cc header when cc recipients are present" do
      email = Amber::Mailer::Email.new(
        to: ["a@example.com"],
        from: "sender@example.com",
        cc: ["cc@example.com"],
        text_body: "Hello",
      )

      mime = Amber::Mailer::MimeBuilder.build(email)
      mime.should contain("Cc: cc@example.com")
    end

    it "does not include Cc header when cc is empty" do
      email = Amber::Mailer::Email.new(
        to: ["a@example.com"],
        from: "sender@example.com",
        text_body: "Hello",
      )

      mime = Amber::Mailer::MimeBuilder.build(email)
      mime.should_not contain("Cc:")
    end

    it "includes Reply-To header when set" do
      email = Amber::Mailer::Email.new(
        to: ["a@example.com"],
        from: "sender@example.com",
        reply_to: "reply@example.com",
        text_body: "Hello",
      )

      mime = Amber::Mailer::MimeBuilder.build(email)
      mime.should contain("Reply-To: reply@example.com")
    end

    it "includes custom headers" do
      email = Amber::Mailer::Email.new(
        to: ["a@example.com"],
        from: "sender@example.com",
        text_body: "Hello",
        headers: {"X-Mailer" => "Amber", "X-Priority" => "1"},
      )

      mime = Amber::Mailer::MimeBuilder.build(email)
      mime.should contain("X-Mailer: Amber")
      mime.should contain("X-Priority: 1")
    end

    it "encodes non-ASCII subject with RFC 2047" do
      email = Amber::Mailer::Email.new(
        to: ["a@example.com"],
        from: "sender@example.com",
        subject: "Привет мир",
        text_body: "Hello",
      )

      mime = Amber::Mailer::MimeBuilder.build(email)
      mime.should contain("Subject: =?UTF-8?B?")
    end

    it "does not encode ASCII-only subject" do
      email = Amber::Mailer::Email.new(
        to: ["a@example.com"],
        from: "sender@example.com",
        subject: "Hello World",
        text_body: "Hello",
      )

      mime = Amber::Mailer::MimeBuilder.build(email)
      mime.should contain("Subject: Hello World")
    end

    context "with text body only" do
      it "generates a single-part text/plain message" do
        email = Amber::Mailer::Email.new(
          to: ["a@example.com"],
          from: "sender@example.com",
          subject: "Test",
          text_body: "Plain text content",
        )

        mime = Amber::Mailer::MimeBuilder.build(email)
        mime.should contain("Content-Type: text/plain; charset=UTF-8")
        mime.should contain("Plain text content")
        mime.should_not contain("multipart")
      end
    end

    context "with HTML body only" do
      it "generates a single-part text/html message" do
        email = Amber::Mailer::Email.new(
          to: ["a@example.com"],
          from: "sender@example.com",
          subject: "Test",
          html_body: "<h1>Hello</h1>",
        )

        mime = Amber::Mailer::MimeBuilder.build(email)
        mime.should contain("Content-Type: text/html; charset=UTF-8")
        mime.should contain("<h1>Hello</h1>")
        mime.should_not contain("multipart")
      end
    end

    context "with both text and HTML bodies" do
      it "generates a multipart/alternative message" do
        email = Amber::Mailer::Email.new(
          to: ["a@example.com"],
          from: "sender@example.com",
          subject: "Test",
          text_body: "Plain text",
          html_body: "<h1>HTML</h1>",
        )

        mime = Amber::Mailer::MimeBuilder.build(email)
        mime.should contain("Content-Type: multipart/alternative")
        mime.should contain("Content-Type: text/plain; charset=UTF-8")
        mime.should contain("Content-Type: text/html; charset=UTF-8")
        mime.should contain("Plain text")
        mime.should contain("<h1>HTML</h1>")
      end
    end

    context "with attachments" do
      it "generates a multipart/mixed message" do
        attachment = Amber::Mailer::Attachment.new(
          filename: "test.txt",
          content: "file content".to_slice,
          mime_type: "text/plain",
        )

        email = Amber::Mailer::Email.new(
          to: ["a@example.com"],
          from: "sender@example.com",
          subject: "Test",
          text_body: "See attached",
          attachments: [attachment],
        )

        mime = Amber::Mailer::MimeBuilder.build(email)
        mime.should contain("Content-Type: multipart/mixed")
        mime.should contain("See attached")
        mime.should contain("Content-Disposition: attachment; filename=\"test.txt\"")
        mime.should contain("Content-Transfer-Encoding: base64")
      end

      it "base64 encodes attachment content" do
        content = "hello world".to_slice
        expected_b64 = Base64.strict_encode(content)

        attachment = Amber::Mailer::Attachment.new(
          filename: "test.txt",
          content: content,
          mime_type: "text/plain",
        )

        email = Amber::Mailer::Email.new(
          to: ["a@example.com"],
          from: "sender@example.com",
          text_body: "See attached",
          attachments: [attachment],
        )

        mime = Amber::Mailer::MimeBuilder.build(email)
        mime.should contain(expected_b64)
      end

      it "wraps multipart/alternative inside multipart/mixed when both bodies and attachments exist" do
        attachment = Amber::Mailer::Attachment.new(
          filename: "doc.pdf",
          content: Bytes.new(10),
          mime_type: "application/pdf",
        )

        email = Amber::Mailer::Email.new(
          to: ["a@example.com"],
          from: "sender@example.com",
          text_body: "Plain text",
          html_body: "<p>HTML</p>",
          attachments: [attachment],
        )

        mime = Amber::Mailer::MimeBuilder.build(email)
        mime.should contain("Content-Type: multipart/mixed")
        mime.should contain("Content-Type: multipart/alternative")
        mime.should contain("Content-Type: text/plain; charset=UTF-8")
        mime.should contain("Content-Type: text/html; charset=UTF-8")
        mime.should contain("Content-Disposition: attachment; filename=\"doc.pdf\"")
      end

      it "handles multiple attachments" do
        attachments = [
          Amber::Mailer::Attachment.new(filename: "a.txt", content: "aaa".to_slice, mime_type: "text/plain"),
          Amber::Mailer::Attachment.new(filename: "b.bin", content: "bbb".to_slice, mime_type: "application/octet-stream"),
        ]

        email = Amber::Mailer::Email.new(
          to: ["a@example.com"],
          from: "sender@example.com",
          text_body: "Files",
          attachments: attachments,
        )

        mime = Amber::Mailer::MimeBuilder.build(email)
        mime.should contain("filename=\"a.txt\"")
        mime.should contain("filename=\"b.bin\"")
      end
    end

    context "edge cases" do
      it "handles empty bodies" do
        email = Amber::Mailer::Email.new(
          to: ["a@example.com"],
          from: "sender@example.com",
          subject: "No body",
        )

        mime = Amber::Mailer::MimeBuilder.build(email)
        mime.should contain("From: sender@example.com")
        mime.should contain("Subject: No body")
      end

      it "handles empty string bodies as no body" do
        email = Amber::Mailer::Email.new(
          to: ["a@example.com"],
          from: "sender@example.com",
          subject: "Test",
          text_body: "",
          html_body: "",
        )

        mime = Amber::Mailer::MimeBuilder.build(email)
        mime.should_not contain("multipart")
      end
    end

    context "header block" do
      it "carries the Content-Type of every body shape, ended by one blank line" do
        attachment = Amber::Mailer::Attachment.new(filename: "a.txt", content: "data".to_slice, mime_type: "text/plain")
        list_of_emails_and_content_types = {
          {Amber::Mailer::Email.new(to: ["a@example.com"], from: "s@example.com", text_body: "Text"), "text/plain"},
          {Amber::Mailer::Email.new(to: ["a@example.com"], from: "s@example.com", html_body: "<p>Hi</p>"), "text/html"},
          {Amber::Mailer::Email.new(to: ["a@example.com"], from: "s@example.com", text_body: "Text", html_body: "<p>Hi</p>"), "multipart/alternative"},
          {Amber::Mailer::Email.new(to: ["a@example.com"], from: "s@example.com", text_body: "Text", attachments: [attachment]), "multipart/mixed"},
        }

        list_of_emails_and_content_types.each do |email, content_type|
          header_block, _body = Amber::Mailer::MimeBuilder.build(email).split("\r\n\r\n", 2)
          header_block.should contain("Subject: ")
          header_block.should contain("Content-Type: #{content_type}")
        end
      end

      it "ends the header block with a blank line when the email has no body" do
        email = Amber::Mailer::Email.new(to: ["a@example.com"], from: "s@example.com", subject: "Empty")

        Amber::Mailer::MimeBuilder.build(email).should end_with("Subject: Empty\r\n\r\n")
      end
    end
  end

  describe ".generate_boundary" do
    context "at the boundary: the fixed 44-byte token in RFC 2046 section 5.1.1" do
      it "uses the allowed characters and fits both delimiter lines in their byte budgets" do
        boundary = Amber::Mailer::MimeBuilder.generate_boundary
        boundary.bytesize.should eq(44)
        boundary.bytesize.should be <= 70
        boundary.matches?(/\A[0-9A-Za-z'()+_,.\/:=?-]+\z/).should be_true
        "--#{boundary}\r\n".bytesize.should eq(48)
        "--#{boundary}--\r\n".bytesize.should eq(50)
      end

      it "writes 48-byte opening and 50-byte closing delimiter lines for every boundary on the wire" do
        attachment = Amber::Mailer::Attachment.new("a.txt", "x".to_slice, "text/plain")
        # Each multipart shape the builder writes, with the opening lines
        # expected for each boundary in the order the headers name them.
        {
          {"Hi", "<p>Hi</p>", [] of Amber::Mailer::Attachment} => [2],
          {"Hi", "<p>Hi</p>", [attachment]}                    => [2, 2],
          {nil, "<p>Hi</p>", [attachment]}                     => [2],
          {"Hi", nil, [attachment]}                            => [2],
          {nil, nil, [attachment]}                             => [1],
        }.each do |(text_body, html_body, list_of_attachments), list_of_opening_counts|
          email = Amber::Mailer::Email.new(to: ["a@example.com"], from: "s@example.com", text_body: text_body, html_body: html_body, attachments: list_of_attachments)
          mime = Amber::Mailer::MimeBuilder.build(email)
          list_of_lines = mime.lines(chomp: false)

          list_of_boundaries = mime.scan(/boundary="([^"]+)"/).map { |match| match[1] }
          list_of_boundaries.size.should eq(list_of_opening_counts.size)
          list_of_boundaries.zip(list_of_opening_counts).each do |boundary, opening_count|
            boundary.bytesize.should eq(44)
            list_of_openings = list_of_lines.select { |line| line == "--#{boundary}\r\n" }
            list_of_closings = list_of_lines.select { |line| line == "--#{boundary}--\r\n" }
            list_of_openings.size.should eq(opening_count)
            list_of_openings.each { |line| line.bytesize.should eq(48) }
            list_of_closings.size.should eq(1)
            list_of_closings.first.bytesize.should eq(50)
          end
          list_of_lines.last.should eq("--#{list_of_boundaries.first}--\r\n")
        end
      end
    end

    it "generates a unique boundary string" do
      b1 = Amber::Mailer::MimeBuilder.generate_boundary
      b2 = Amber::Mailer::MimeBuilder.generate_boundary
      b1.should_not eq(b2)
    end

    it "generates a boundary with the Amber prefix" do
      boundary = Amber::Mailer::MimeBuilder.generate_boundary
      boundary.should start_with("----=_Amber_")
    end
  end
end
