require "../../spec_helper"
require "../../support/https_app_probe"

module Amber::Configuration
  describe MailerConfig do
    describe "defaults" do
      it "has sensible default values" do
        config = MailerConfig.new
        config.adapter.should eq "memory"
        config.default_from.should eq "noreply@example.com"
        config.smtp.host.should eq "localhost"
        config.smtp.port.should eq 587
        config.smtp.username.should be_nil
        config.smtp.password.should be_nil
        config.smtp.use_tls.should be_true
        config.smtp.helo_domain.should eq "localhost"
      end
    end

    describe "YAML deserialization" do
      it "deserializes from YAML" do
        yaml = <<-YAML
        adapter: "smtp"
        default_from: "app@example.com"
        smtp:
          host: "smtp.example.com"
          port: 465
          username: "user"
          password: "pass"
          use_tls: true
          helo_domain: "example.com"
        YAML

        config = MailerConfig.from_yaml(yaml)
        config.adapter.should eq "smtp"
        config.default_from.should eq "app@example.com"
        config.smtp.host.should eq "smtp.example.com"
        config.smtp.port.should eq 465
        config.smtp.username.should eq "user"
        config.smtp.password.should eq "pass"
        config.smtp.use_tls.should be_true
        config.smtp.helo_domain.should eq "example.com"
      end

      it "deserializes with defaults when smtp section is omitted" do
        yaml = <<-YAML
        adapter: "memory"
        default_from: "test@example.com"
        YAML

        config = MailerConfig.from_yaml(yaml)
        config.adapter.should eq "memory"
        config.smtp.host.should eq "localhost"
        config.smtp.port.should eq 587
      end
    end

    describe "#adapter_symbol" do
      it "returns :memory for memory adapter" do
        config = MailerConfig.new
        config.adapter = "memory"
        config.adapter_symbol.should eq :memory
      end

      it "returns :smtp for smtp adapter" do
        config = MailerConfig.new
        config.adapter = "smtp"
        config.adapter_symbol.should eq :smtp
      end
    end

    describe "#validate!" do
      context "at the boundary: SMTP ports" do
        it "accepts both legal endpoints" do
          config = MailerConfig.new
          config.adapter = "smtp"
          [1, 65_535].each do |port|
            config.smtp.port = port
            config.validate!
            config.smtp.port.should eq port
          end
        end
      end

      context "just past the boundary: SMTP ports" do
        it "names the rejected port and the exact range" do
          config = MailerConfig.new
          config.adapter = "smtp"
          [0, 65_536].each do |port|
            config.smtp.port = port
            failure = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
            failure.message.should eq "mailer.smtp.port must be between 1 and 65535, got #{port}"
          end
        end
      end

      it "passes for memory adapter" do
        config = MailerConfig.new
        config.adapter = "memory"
        config.validate! # should not raise
      end

      it "passes for smtp adapter with valid config" do
        config = MailerConfig.new
        config.adapter = "smtp"
        config.smtp.host = "smtp.example.com"
        config.smtp.port = 587
        config.validate! # should not raise
      end

      it "rejects an empty SMTP host and accepts a one-byte host" do
        config = MailerConfig.new
        config.adapter = "smtp"
        config.smtp.host = ""
        error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
        error.message.should eq "mailer.smtp.host must be set when mailer adapter is 'smtp'"
        config.smtp.host = "x"
        config.validate!.should be_nil
        config.smtp.host.should eq "x"
      end

      it "raises for smtp adapter with invalid port" do
        config = MailerConfig.new
        config.adapter = "smtp"
        config.smtp.port = 0
        expect_raises(Amber::Exceptions::ConfigurationError, /smtp\.port/) do
          config.validate!
        end
      end
    end
  end

  describe SMTPConfig do
    describe "defaults" do
      it "has sensible defaults" do
        config = SMTPConfig.new
        config.host.should eq "localhost"
        config.port.should eq 587
        config.username.should be_nil
        config.password.should be_nil
        config.use_tls.should be_true
        config.helo_domain.should eq "localhost"
      end
    end
  end
end

describe "mailer.smtp.use_implicit_tls (RFC 8314 section 3.3)" do
  it "is false, on port 587, in new settings and in YAML that leaves it out" do
    new_settings = Amber::Configuration::MailerConfig.new
    new_settings.smtp.use_implicit_tls.should be_false
    new_settings.smtp.port.should eq 587

    loaded_settings = Amber::Configuration::MailerConfig.from_yaml("adapter: smtp\nsmtp:\n  host: smtp.example.com\n")
    loaded_settings.smtp.use_implicit_tls.should be_false
    loaded_settings.smtp.port.should eq 587
  end

  {
    {"omitted", "", false},
    {"false", "  use_implicit_tls: false\n", false},
    {"true", "  use_implicit_tls: true\n", true},
  }.each do |description, setting, expected|
    it "reaches the SMTP settings as #{expected} when the YAML value is #{description}, and leaves the port alone" do
      settings = Amber::Configuration::MailerConfig.from_yaml("adapter: smtp\nsmtp:\n  port: 2525\n#{setting}")
      mailer = Amber::Mailer::Configuration.from_settings(settings)

      mailer.use_implicit_tls.should eq expected
      mailer.smtp_port.should eq 2525
    end
  end

  {
    {"omitted", "implicit_tls_omitted"},
    {"false", "implicit_tls_false"},
  }.each do |description, name|
    it "reads the first greeting in the clear, and the envelope inside TLS, when the value is #{description}" do
      outcome = HTTPSAppProbe.outcome

      outcome.value_for(name).should eq "delivered"
      list_of_lines = outcome.lines_for(name)
      list_of_lines.first.should eq "clear server: 220 recording ESMTP\r\n"
      list_of_lines.should contain "clear client: STARTTLS\r\n"
      list_of_lines.should contain "TLS client: MAIL FROM:<sender@example.com>\r\n"
    end
  end

  it "reads the first greeting inside TLS on the same port, with nothing in the clear, when the value is true" do
    outcome = HTTPSAppProbe.outcome

    outcome.value_for("implicit_tls_true").should eq "delivered"
    list_of_lines = outcome.lines_for("implicit_tls_true")
    list_of_lines.first.should eq "TLS server: 220 recording ESMTP\r\n"
    list_of_lines.reject(&.starts_with?("TLS ")).should be_empty
    list_of_lines.should_not contain "TLS client: STARTTLS\r\n"
  end
end
