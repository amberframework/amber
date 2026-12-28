require "../../spec_helper"

class RefusalSpecMailer < Amber::Mailer::Base
  def html_body : String?
    nil
  end

  def text_body : String?
    "Body"
  end
end

private def email_with(**fields) : Amber::Mailer::Email
  Amber::Mailer::Email.new(**{to: ["alice@example.com"], from: "app@example.com", subject: "Hello", text_body: "Body"}.merge(fields))
end

# Emails every adapter refuses, with the text its refusal names.
private def table_of_refused_emails : Hash(String, {Amber::Mailer::Email, String})
  {
    "a line break in the subject"                => {email_with(subject: "Hello\r\nBcc: attacker@evil.example"), "The subject"},
    "a line break in a custom header"            => {email_with(headers: {"X-Campaign" => "x\nBcc: attacker@evil.example"}), "The X-Campaign header"},
    "a custom header the mailer writes itself"   => {email_with(headers: {"Content-Type" => "text/html"}), "written by the mailer itself"},
    "a custom header name with a line break"     => {email_with(headers: {"X-A\r\nBcc" => "x"}), "Header name"},
    "two addresses in one To entry"              => {email_with(to: ["attacker@evil.example,victim@example.com"]), "A To address"},
    "an address before an angle-bracket address" => {email_with(cc: ["attacker@evil.example, <victim@example.com>"]), "A Cc address"},
    "a line break in a Bcc address"              => {email_with(bcc: ["victim@example.com>\r\nRCPT TO:<attacker@evil.example"]), "A Bcc address"},
    "a group as the Reply-To address"            => {email_with(reply_to: "list:attacker@evil.example;"), "The Reply-To address"},
    "an empty From address"                      => {email_with(from: ""), "The From address"},
    "no recipients"                              => {email_with(to: [] of String), "no recipients"},
    "a line break in an attachment file name"    => {email_with(attachments: [Amber::Mailer::Attachment.new("a.txt\r\nX: 1", "x".to_slice, "text/plain")]), "Attachment file name"},
    "an attachment media type with a line break" => {email_with(attachments: [Amber::Mailer::Attachment.new("a.txt", "x".to_slice, "text/plain\r\nX: 1")]), "Attachment media type"},
    "a subject that is not valid UTF-8"          => {email_with(subject: String.new(Bytes[0xFF])), "The subject is not valid UTF-8"},
    "a text body that is not valid UTF-8"        => {email_with(text_body: String.new(Bytes[0xFF])), "The text body is not valid UTF-8"},
  }
end

describe "Amber::Mailer delivery refusal" do
  before_each do
    Amber::Mailer::Configuration.reset
    Amber::Mailer::MemoryAdapter.clear
  end

  after_each do
    Amber::Mailer::Configuration.reset
    Amber::Mailer::MemoryAdapter.clear
  end

  table_of_refused_emails.each do |description, (email, named_in_error)|
    it "refuses #{description} on every adapter the configuration builds, with the same error" do
      list_of_errors = [] of String?

      {:memory, :smtp}.each do |adapter_name|
        Amber::Mailer::Configuration.configure do |config|
          config.adapter = adapter_name
          config.use_tls = false
          # A port nothing listens on: a refusal has to come before any
          # connection is tried.
          config.smtp_host = "127.0.0.1"
          config.smtp_port = 1
        end

        result = Amber::Mailer::Configuration.instance.build_adapter.deliver(email)

        result.is_successful.should be_false
        list_of_errors << result.error
      end

      list_of_errors.uniq.size.should eq(1)
      list_of_errors.first.to_s.should start_with("Email was not sent: ")
      list_of_errors.first.to_s.should contain(named_in_error)
      Amber::Mailer::MemoryAdapter.count.should eq(0)
    end
  end

  it "accepts on the memory adapter what the SMTP adapter accepts" do
    email = email_with(to: ["Alice Smith <alice@example.com>"], cc: ["carol@example.com"], headers: {"X-Campaign" => "launch"})

    result = Amber::Mailer::MemoryAdapter.new.deliver(email)

    result.is_successful.should be_true
    Amber::Mailer::MemoryAdapter.count.should eq(1)
  end

  it "refuses through a mailer class before the adapter is asked" do
    result = RefusalSpecMailer.new
      .to("attacker@evil.example, <victim@example.com>")
      .from("app@example.com")
      .subject("Hello")
      .deliver

    result.is_successful.should be_false
    result.error.to_s.should contain("A To address")
    Amber::Mailer::MemoryAdapter.count.should eq(0)
  end
end
