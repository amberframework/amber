require "../../spec_helper"

# The byte 0xFF appears in no valid UTF-8 text.
private def text_with_a_bad_byte : String
  String.new(Bytes[0x58, 0xFF])
end

private def email_with(**fields) : Amber::Mailer::Email
  Amber::Mailer::Email.new(**{to: ["alice@example.com"], from: "app@example.com", subject: "Hello", text_body: "Body"}.merge(fields))
end

private def refusal_of(email : Amber::Mailer::Email) : {Bool, String?}
  result = email.delivery_refusal
  fail "the email was not refused" unless result
  {result.is_successful, result.error}
end

describe "Amber::Mailer text that is not valid UTF-8" do
  it "refuses it as a custom header name" do
    email = email_with(headers: {text_with_a_bad_byte => "value"})

    expect_raises(Amber::Mailer::InvalidEmailError, %(Header name "X\\xFF" is not a valid header name)) do
      Amber::Mailer::MimeBuilder.check_headers(email)
    end
    refusal_of(email).should eq({false, %(Email was not sent: Header name "X\\xFF" is not a valid header name)})
  end

  it "refuses it as an attachment media type" do
    email = email_with(attachments: [Amber::Mailer::Attachment.new("a.txt", "content", "text/#{text_with_a_bad_byte}")])

    expect_raises(Amber::Mailer::InvalidEmailError, %(Attachment media type "text/X\\xFF" is not a valid media type)) do
      Amber::Mailer::MimeBuilder.check_headers(email)
    end
    refusal_of(email).should eq({false, %(Email was not sent: Attachment media type "text/X\\xFF" is not a valid media type)})
  end

  it "refuses it as a HELO domain" do
    expect_raises(Amber::Mailer::InvalidEmailError, %(HELO domain "X\\xFF" is not a domain name or an address literal)) do
      Amber::Mailer::HeaderField.require_helo_domain(text_with_a_bad_byte)
    end
  end

  it "refuses it as the local part of an address" do
    email = email_with(from: "#{text_with_a_bad_byte}@example.com")

    refusal_of(email).should eq({false, "Email was not sent: The From address is not one address of the form name@domain"})
  end

  it "refuses it as the domain of an address" do
    email = email_with(to: ["alice@#{text_with_a_bad_byte}"])

    refusal_of(email).should eq({false, "Email was not sent: A To address is not one address of the form name@domain"})
  end

  it "refuses it as a display name without quotes" do
    email = email_with(from: "#{text_with_a_bad_byte} <app@example.com>")

    expect_raises(Amber::Mailer::InvalidEmailError, "The From address is not one address") do
      Amber::Mailer::MimeBuilder.check_headers(email)
    end
    refusal_of(email).should eq({false, "Email was not sent: The From address is not one address"})
  end

  it "refuses it as a quoted display name" do
    email = email_with(cc: [%("#{text_with_a_bad_byte}" <carol@example.com>)])

    refusal_of(email).should eq({false, "Email was not sent: A Cc address is not one address"})
  end

  it "refuses it as the display name of a mailbox built directly" do
    mailbox = Amber::Mailer::Mailbox.new("app@example.com", text_with_a_bad_byte)

    expect_raises(Amber::Mailer::InvalidEmailError, "A display name is not valid UTF-8") do
      mailbox.to_header
    end
  end

  it "accepts display names outside ASCII, with and without quotes" do
    email = email_with(from: "José <app@example.com>", to: [%("Núñez, Ana" <ana@example.com>)])

    email.delivery_refusal.should be_nil
    email.sender_mailbox.display_name.should eq("José")
    email.list_of_to_mailboxes.first.display_name.should eq("Núñez, Ana")
  end

  it "returns the HELO refusal through the SMTP adapter" do
    adapter = Amber::Mailer::SMTPAdapter.new(helo_domain: text_with_a_bad_byte)
    result = adapter.deliver(email_with(subject: "Hello"))

    result.is_successful.should be_false
    result.error.should eq(%(Email was not sent: HELO domain "X\\xFF" is not a domain name or an address literal))
  end

  it "names the Bcc field when its display name is malformed" do
    email = email_with(bcc: ["#{text_with_a_bad_byte} <bob@example.com>"])
    refusal_of(email).should eq({false, "Email was not sent: A Bcc address is not one address"})
  end

  it "names Reply-To when its quoted display name is malformed" do
    email = email_with(reply_to: %("#{text_with_a_bad_byte}" <bob@example.com>))
    refusal_of(email).should eq({false, "Email was not sent: The Reply-To address is not one address"})
  end
end

describe Amber::Mailer::HeaderField do
  describe ".require_media_type" do
    it "preserves both tokens" do
      Amber::Mailer::HeaderField.require_media_type("text/plain").should eq("text/plain")
    end

    context "at the boundary: one byte per token" do
      it "accepts the shortest type and subtype" do
        Amber::Mailer::HeaderField.require_media_type("a/b").should eq("a/b")
      end
    end

    context "just past the boundary: an absent or malformed subtype" do
      it "names the missing subtype" do
        error = expect_raises(Amber::Mailer::InvalidEmailError) { Amber::Mailer::HeaderField.require_media_type("a/") }
        error.message.should eq(%(Attachment media type "a/" is not a valid media type))
      end

      it "identifies an invalid byte before matching the token" do
        error = expect_raises(Amber::Mailer::InvalidEmailError) do
          Amber::Mailer::HeaderField.require_media_type("a/#{text_with_a_bad_byte}")
        end
        error.message.should eq(%(Attachment media type "a/X\\xFF" is not a valid media type))
      end
    end
  end

  describe ".phrase" do
    it "preserves a plain display name" do
      Amber::Mailer::HeaderField.phrase("Ada Lovelace").should eq("Ada Lovelace")
    end

    context "at the boundary: valid UTF-8" do
      it "quotes the empty name" do
        Amber::Mailer::HeaderField.phrase("").should eq(%(""))
      end

      it "encodes the last Unicode scalar, U+10FFFF" do
        Amber::Mailer::HeaderField.phrase("\u{10FFFF}").should eq("=?UTF-8?B?9I+/vw==?=")
      end
    end

    context "just past the boundary: invalid UTF-8" do
      it "refuses the first sequence beyond U+10FFFF" do
        above_maximum = String.new(Bytes[0xF4, 0x90, 0x80, 0x80])
        error = expect_raises(Amber::Mailer::InvalidEmailError) { Amber::Mailer::HeaderField.phrase(above_maximum) }
        error.message.should eq("A display name is not valid UTF-8")
      end

      it "refuses a missing continuation byte" do
        truncated = String.new(Bytes[0xF4, 0x8F, 0xBF])
        error = expect_raises(Amber::Mailer::InvalidEmailError) { Amber::Mailer::HeaderField.phrase(truncated) }
        error.message.should eq("A display name is not valid UTF-8")
      end
    end
  end
end
