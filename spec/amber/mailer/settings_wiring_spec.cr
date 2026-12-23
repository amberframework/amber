require "../../spec_helper"

private class RecordingDeliveryAdapter1566 < Amber::Mailer::DeliveryAdapter
  @mutex = Mutex.new
  @delivered = [] of Amber::Mailer::Email
  getter tag : String

  def initialize(@tag : String = "default")
  end

  def deliver(email : Amber::Mailer::Email) : Amber::Mailer::DeliveryResult
    @mutex.synchronize do
      @delivered << email
    end
    Amber::Mailer::DeliveryResult.new(is_successful: true)
  end

  def delivered : Array(Amber::Mailer::Email)
    @mutex.synchronize { @delivered.dup }
  end
end

private class WiringTestMailer1566 < Amber::Mailer::Base
  def html_body : String?
    "<p>Hello</p>"
  end

  def text_body : String?
    "Hello"
  end
end

private def with_mailer_settings(app_config : Amber::Configuration::AppConfig, &) : Nil
  app_config_before = Amber.settings.to_app_config
  jobs_before = Amber::Jobs.configuration
  instance_before = Amber::Mailer::Configuration.instance
  Amber.settings.app_config = app_config
  Amber::Mailer::Configuration.instance = nil
  begin
    yield
  ensure
    Amber.settings.app_config = app_config_before
    Amber::Jobs.configuration = jobs_before
    Amber::Mailer::Configuration.instance = instance_before
  end
end

describe Amber::Configuration::AppConfig do
  describe "#has_mailer_settings?" do
    it "returns true when YAML includes a mailer: section" do
      config = Amber::Configuration::AppConfig.from_yaml("mailer:\n  adapter: \"smtp\"\n")
      config.has_mailer_settings?.should be_true
    end

    context "at the boundary: mailer section spelling out defaults or mutated in code" do
      it "returns true for explicit default YAML" do
        explicit_default = Amber::Configuration::AppConfig.from_yaml("mailer:\n  adapter: \"memory\"\n")
        explicit_default.has_mailer_settings?.should be_true
      end

      it "returns true when nested smtp fields are mutated in code" do
        mutated = Amber::Configuration::AppConfig.new
        mutated.mailer.smtp.host = "smtp.internal"
        mutated.has_mailer_settings?.should be_true
      end
    end

    context "just past the boundary: config with no mailer section and unchanged defaults" do
      it "returns false" do
        Amber::Configuration::AppConfig.new.has_mailer_settings?.should be_false
        Amber::Configuration::AppConfig.from_yaml("server:\n  port: 4000\n").has_mailer_settings?.should be_false
      end
    end
  end
end

describe Amber::Mailer::Configuration do
  describe ".from_settings" do
    it "copies every mailer and SMTP setting from MailerConfig" do
      yaml = <<-YAML
      mailer:
        adapter: "smtp"
        default_from: "prod@myapp.com"
        smtp:
          host: "smtp.myapp.com"
          port: 465
          username: "mailer"
          password: "agentc-placeholder:smtp-password"
          use_tls: false
          use_implicit_tls: true
          ca_certificates_file: "/etc/ssl/private-ca.pem"
          helo_domain: "myapp.com"
      YAML
      mailer_settings = Amber::Configuration::AppConfig.from_yaml(yaml).mailer
      config = Amber::Mailer::Configuration.from_settings(mailer_settings)

      config.adapter.should eq(:smtp)
      config.default_from.should eq("prod@myapp.com")
      config.smtp_host.should eq("smtp.myapp.com")
      config.smtp_port.should eq(465)
      config.smtp_username.should eq("mailer")
      config.smtp_password.should eq("agentc-placeholder:smtp-password")
      config.use_tls.should be_false
      config.use_implicit_tls.should be_true
      config.ca_certificates_file.should eq("/etc/ssl/private-ca.pem")
      config.helo_domain.should eq("myapp.com")
    end

    context "at the boundary: registered custom adapter name and extreme valid SMTP ports" do
      it "resolves a registered adapter name to its registered symbol" do
        Amber::Mailer::Configuration.register_adapter(:sendgrid_test) { |_cfg| RecordingDeliveryAdapter1566.new("sg") }
        begin
          mailer_settings = Amber::Configuration::AppConfig.from_yaml("mailer:\n  adapter: \"sendgrid_test\"\n").mailer
          config = Amber::Mailer::Configuration.from_settings(mailer_settings)
          config.adapter.should eq(:sendgrid_test)
          config.build_adapter.should be_a(RecordingDeliveryAdapter1566)
        ensure
          Amber::Mailer::Configuration.unregister_adapter(:sendgrid_test)
        end
      end

      it "accepts SMTP port boundaries 1 and 65535" do
        [1, 65_535].each do |port|
          mailer_settings = Amber::Configuration::AppConfig.from_yaml("mailer:\n  adapter: \"smtp\"\n  smtp:\n    host: \"smtp.myapp.com\"\n    port: #{port}\n").mailer
          Amber::Mailer::Configuration.from_settings(mailer_settings).smtp_port.should eq(port)
        end
      end
    end

    context "just past the boundary: invalid SMTP host, invalid SMTP port, or unknown adapter name" do
      it "raises Amber::Exceptions::ConfigurationError for empty smtp.host" do
        bad_host = Amber::Configuration::AppConfig.from_yaml("mailer:\n  adapter: \"smtp\"\n  smtp:\n    host: \"\"\n").mailer
        expect_raises(Amber::Exceptions::ConfigurationError, /mailer\.smtp\.host/) do
          Amber::Mailer::Configuration.from_settings(bad_host)
        end
      end

      it "raises Amber::Exceptions::ConfigurationError for smtp.port 0 and 65536" do
        [0, 65_536].each do |port|
          bad_port = Amber::Configuration::AppConfig.from_yaml("mailer:\n  adapter: \"smtp\"\n  smtp:\n    host: \"smtp.myapp.com\"\n    port: #{port}\n").mailer
          expect_raises(Amber::Exceptions::ConfigurationError, /mailer\.smtp\.port/) do
            Amber::Mailer::Configuration.from_settings(bad_port)
          end
        end
      end

      it "raises Amber::Exceptions::ConfigurationError for an unknown adapter name" do
        unknown_adapter = Amber::Configuration::AppConfig.from_yaml("mailer:\n  adapter: \"pigeon\"\n").mailer
        expect_raises(Amber::Exceptions::ConfigurationError, /mailer\.adapter/) do
          Amber::Mailer::Configuration.from_settings(unknown_adapter)
        end
      end
    end
  end

  describe ".instance" do
    it "lazily initializes from Amber.settings.mailer when cleared to nil" do
      yaml = <<-YAML
      server:
        host: 127.0.0.1
        port: 3000
      mailer:
        adapter: "smtp"
        default_from: "prod@myapp.com"
        smtp:
          host: "smtp.myapp.com"
          port: 2525
      YAML
      app_config = Amber::Configuration::AppConfig.from_yaml(yaml)

      with_mailer_settings(app_config) do
        config = Amber::Mailer::Configuration.instance
        config.adapter.should eq(:smtp)
        config.default_from.should eq("prod@myapp.com")
        config.smtp_host.should eq("smtp.myapp.com")
        config.smtp_port.should eq(2525)
      end
    end

    it "returns the same singleton across concurrent fibers on first lazy initialization" do
      app_config = Amber::Configuration::AppConfig.from_yaml("mailer:\n  adapter: \"smtp\"\n  default_from: \"mt@myapp.com\"\n")
      with_mailer_settings(app_config) do
        instances = [] of Amber::Mailer::Configuration
        instances_mutex = Mutex.new
        done = Channel(Nil).new(16)

        16.times do
          spawn do
            current = Amber::Mailer::Configuration.instance
            instances_mutex.synchronize { instances << current }
            done.send(nil)
          end
        end

        16.times { done.receive }
        instances.size.should eq(16)
        first = instances.first
        instances.all? { |entry| entry.same?(first) }.should be_true
        first.default_from.should eq("mt@myapp.com")
      end
    end

    context "at the boundary: V2 file with AMBER_MAILER_* overrides loaded via Loader" do
      it "propagates YAML and AMBER_MAILER_* env overrides to Base#build and Configuration.instance" do
        app_config_before = Amber.settings.to_app_config
        jobs_before = Amber::Jobs.configuration
        instance_before = Amber::Mailer::Configuration.instance
        ENV["AMBER_MAILER_ADAPTER"] = "smtp"
        ENV["AMBER_MAILER_DEFAULT_FROM"] = "env@myapp.com"
        ENV["AMBER_MAILER_SMTP_HOST"] = "env-smtp.myapp.com"
        ENV["AMBER_MAILER_SMTP_PORT"] = "2525"
        begin
          loaded = Amber::Environment::Loader.new(:v2_test, "./spec/support/config/").settings
          Amber.settings.app_config = loaded.to_app_config
          Amber::Mailer::Configuration.instance = nil

          config = Amber::Mailer::Configuration.instance
          config.adapter.should eq(:smtp)
          config.default_from.should eq("env@myapp.com")
          config.smtp_host.should eq("env-smtp.myapp.com")
          config.smtp_port.should eq(2525)
          WiringTestMailer1566.new.to("user@example.com").subject("Hi").build.from.should eq("env@myapp.com")
        ensure
          ENV.delete("AMBER_MAILER_ADAPTER")
          ENV.delete("AMBER_MAILER_DEFAULT_FROM")
          ENV.delete("AMBER_MAILER_SMTP_HOST")
          ENV.delete("AMBER_MAILER_SMTP_PORT")
          Amber.settings.app_config = app_config_before
          Amber::Jobs.configuration = jobs_before
          Amber::Mailer::Configuration.instance = instance_before
        end
      end
    end

    context "just past the boundary: code overrides via configure after YAML load" do
      it "keeps programmatic changes made after lazy initialization without reverting to YAML" do
        app_config = Amber::Configuration::AppConfig.from_yaml("mailer:\n  adapter: \"smtp\"\n  default_from: \"yaml@myapp.com\"\n")
        with_mailer_settings(app_config) do
          Amber::Mailer::Configuration.configure { |config| config.default_from = "code@myapp.com" }
          Amber::Mailer::Configuration.instance.default_from.should eq("code@myapp.com")
          Amber::Mailer::Configuration.instance.default_from.should_not eq("yaml@myapp.com")
        end
      end
    end
  end

  describe ".instance=" do
    it "replaces the active configuration instance directly" do
      instance_before = Amber::Mailer::Configuration.instance
      begin
        replacement = Amber::Mailer::Configuration.new
        replacement.default_from = "replaced@myapp.com"
        Amber::Mailer::Configuration.instance = replacement
        Amber::Mailer::Configuration.instance.should be(replacement)
      ensure
        Amber::Mailer::Configuration.instance = instance_before
      end
    end

    context "at the boundary: assigning nil" do
      it "clears the cached instance so the next read rebuilds from Amber.settings.mailer" do
        app_config = Amber::Configuration::AppConfig.from_yaml("mailer:\n  default_from: \"rebuilt@myapp.com\"\n")
        with_mailer_settings(app_config) do
          Amber::Mailer::Configuration.instance = nil
          Amber::Mailer::Configuration.instance.default_from.should eq("rebuilt@myapp.com")
        end
      end
    end

    context "just past the boundary: replacing with invalid adapter then building" do
      it "fails when build_adapter is called on an unknown adapter symbol" do
        instance_before = Amber::Mailer::Configuration.instance
        begin
          bad = Amber::Mailer::Configuration.new
          bad.adapter = :unknown_direct
          Amber::Mailer::Configuration.instance = bad
          expect_raises(ArgumentError, /Unknown mailer adapter: unknown_direct/) do
            Amber::Mailer::Configuration.instance.build_adapter
          end
        ensure
          Amber::Mailer::Configuration.instance = instance_before
        end
      end
    end
  end

  describe "#custom_adapter=" do
    it "sets the custom adapter and switches adapter to :custom so Base#deliver uses it" do
      Amber::Mailer::Configuration.reset
      custom = RecordingDeliveryAdapter1566.new("direct")
      Amber::Mailer::Configuration.configure do |config|
        config.custom_adapter = custom
      end

      Amber::Mailer::Configuration.instance.adapter.should eq(:custom)
      result = WiringTestMailer1566.new.to("ada@example.com").subject("Hi").deliver
      result.is_successful.should be_true
      custom.delivered.size.should eq(1)
      custom.delivered.first.subject.should eq("Hi")
    ensure
      Amber::Mailer::Configuration.reset
    end

    it "works with `adapter: custom` in YAML and the adapter assigned in an initializer" do
      with_mailer_settings(Amber::Configuration::AppConfig.from_yaml("mailer:\n  adapter: custom\n  default_from: yaml@example.com\n")) do
        custom = RecordingDeliveryAdapter1566.new("yaml-custom")
        Amber::Mailer::Configuration.configure { |config| config.custom_adapter = custom }

        Amber::Mailer::Configuration.instance.default_from.should eq("yaml@example.com")
        Amber::Mailer::Configuration.instance.build_adapter.should be(custom)
      end
    end

    it "handles concurrent deliveries through a custom DeliveryAdapter" do
      Amber::Mailer::Configuration.reset
      custom = RecordingDeliveryAdapter1566.new("concurrent")
      Amber::Mailer::Configuration.configure do |config|
        config.custom_adapter = custom
      end

      done = Channel(Bool).new(8)
      8.times do |index|
        spawn do
          result = WiringTestMailer1566.new.to("user#{index}@example.com").subject("Msg #{index}").deliver
          done.send(result.is_successful)
        end
      end

      8.times { done.receive.should be_true }
      custom.delivered.size.should eq(8)
    ensure
      Amber::Mailer::Configuration.reset
    end

    context "at the boundary: assigning nil clears custom_adapter without altering adapter" do
      it "leaves adapter at :custom and causes build_adapter to reject missing custom adapter" do
        Amber::Mailer::Configuration.reset
        config = Amber::Mailer::Configuration.instance
        config.custom_adapter = RecordingDeliveryAdapter1566.new("tmp")
        config.custom_adapter = nil
        config.adapter.should eq(:custom)
        expect_raises(ArgumentError, /Custom mailer adapter is not configured/) do
          config.build_adapter
        end
      ensure
        Amber::Mailer::Configuration.reset
      end
    end

    context "just past the boundary: switching back to :memory or delivering a refused email" do
      it "refuses header-injected emails before invoking custom_adapter" do
        Amber::Mailer::Configuration.reset
        custom = RecordingDeliveryAdapter1566.new("guarded")
        Amber::Mailer::Configuration.configure do |config|
          config.custom_adapter = custom
        end

        refused = WiringTestMailer1566.new.to("ada@example.com").subject("Bad\r\nBcc: evil@example.com").deliver
        refused.is_successful.should be_false
        custom.delivered.should be_empty
      ensure
        Amber::Mailer::Configuration.reset
      end

      it "uses MemoryAdapter after switching adapter away from :custom" do
        Amber::Mailer::Configuration.reset
        Amber::Mailer::Configuration.configure do |config|
          config.custom_adapter = RecordingDeliveryAdapter1566.new("swapped")
          config.adapter = :memory
        end

        Amber::Mailer::Configuration.instance.build_adapter.should be_a(Amber::Mailer::MemoryAdapter)
      ensure
        Amber::Mailer::Configuration.reset
      end
    end
  end

  describe ".register_adapter" do
    it "registers a named factory invoked by build_adapter and enforces delivery_refusal in Base#deliver" do
      Amber::Mailer::Configuration.reset
      recorded = RecordingDeliveryAdapter1566.new("ops@myapp.com")
      Amber::Mailer::Configuration.register_adapter(:postmark_test) do |config|
        config.default_from.should eq("ops@myapp.com")
        recorded
      end
      begin
        Amber::Mailer::Configuration.configure do |config|
          config.adapter = :postmark_test
          config.default_from = "ops@myapp.com"
        end
        WiringTestMailer1566.new.to("ada@example.com").subject("Valid").deliver.is_successful.should be_true
        recorded.delivered.size.should eq(1)

        refused = WiringTestMailer1566.new.to("ada@example.com").subject("Bad\r\nBcc: evil@example.com").deliver
        refused.is_successful.should be_false
        recorded.delivered.size.should eq(1)
      ensure
        Amber::Mailer::Configuration.unregister_adapter(:postmark_test)
        Amber::Mailer::Configuration.reset
      end
    end

    context "at the boundary: registering :custom as a factory" do
      it "uses the registered :custom factory when custom_adapter is nil" do
        Amber::Mailer::Configuration.reset
        Amber::Mailer::Configuration.register_adapter(:custom) { |_cfg| RecordingDeliveryAdapter1566.new("factory") }
        begin
          Amber::Mailer::Configuration.configure { |config| config.adapter = :custom }
          adapter = Amber::Mailer::Configuration.instance.build_adapter
          adapter.should be_a(RecordingDeliveryAdapter1566)
        ensure
          Amber::Mailer::Configuration.unregister_adapter(:custom)
          Amber::Mailer::Configuration.reset
        end
      end
    end

    context "just past the boundary: reserved built-in adapter names and unregistered adapters" do
      it "rejects overriding built-in :memory or :smtp adapters with ArgumentError" do
        [:memory, :smtp].each do |reserved|
          expect_raises(ArgumentError, /Cannot override built-in mailer adapter/) do
            Amber::Mailer::Configuration.register_adapter(reserved) { |_cfg| RecordingDeliveryAdapter1566.new }
          end
        end
      end

      it "raises ArgumentError after unregister_adapter" do
        Amber::Mailer::Configuration.reset
        Amber::Mailer::Configuration.register_adapter(:ephemeral_test) { |_cfg| RecordingDeliveryAdapter1566.new }
        Amber::Mailer::Configuration.unregister_adapter(:ephemeral_test)
        Amber::Mailer::Configuration.configure { |config| config.adapter = :ephemeral_test }
        expect_raises(ArgumentError, /Unknown mailer adapter: ephemeral_test/) do
          Amber::Mailer::Configuration.instance.build_adapter
        end
      ensure
        Amber::Mailer::Configuration.reset
      end
    end
  end

  describe ".unregister_adapter" do
    it "removes a previously registered adapter factory" do
      Amber::Mailer::Configuration.reset
      Amber::Mailer::Configuration.register_adapter(:temp_remove_test) { |_cfg| RecordingDeliveryAdapter1566.new }
      Amber::Mailer::Configuration.unregister_adapter(:temp_remove_test)
      Amber::Mailer::Configuration.configure { |config| config.adapter = :temp_remove_test }
      expect_raises(ArgumentError, /Unknown mailer adapter: temp_remove_test/) do
        Amber::Mailer::Configuration.instance.build_adapter
      end
    ensure
      Amber::Mailer::Configuration.reset
    end

    context "at the boundary: unregistering a name that was never registered" do
      it "is a no-op without raising" do
        Amber::Mailer::Configuration.unregister_adapter(:never_registered_test).should be_nil
      end
    end

    context "just past the boundary: YAML referencing an unregistered adapter name" do
      it "raises ConfigurationError in from_settings after the factory is unregistered" do
        Amber::Mailer::Configuration.register_adapter(:gone_yaml_test) { |_cfg| RecordingDeliveryAdapter1566.new }
        Amber::Mailer::Configuration.unregister_adapter(:gone_yaml_test)
        mailer_settings = Amber::Configuration::AppConfig.from_yaml("mailer:\n  adapter: \"gone_yaml_test\"\n").mailer
        expect_raises(Amber::Exceptions::ConfigurationError, /mailer\.adapter/) do
          Amber::Mailer::Configuration.from_settings(mailer_settings)
        end
      end
    end
  end
end

describe Amber::Environment::Loader do
  describe "#settings" do
    it "leaves a code-configured mailer configuration alone when a settings file loads" do
      instance_before = Amber::Mailer::Configuration.instance
      begin
        configured_in_code = Amber::Mailer::Configuration.new
        configured_in_code.default_from = "code-only@myapp.com"
        Amber::Mailer::Configuration.instance = configured_in_code

        Amber::Environment::Loader.new(:v2_test, "./spec/support/config/").settings
        Amber::Mailer::Configuration.instance.should be(configured_in_code)
      ensure
        Amber::Mailer::Configuration.instance = instance_before
      end
    end

    context "at the boundary: V2 YAML with valid smtp mailer settings" do
      it "loads without raising and exposes mailer settings" do
        loaded = Amber::Environment::Loader.new(:v2_test, "./spec/support/config/").settings
        loaded.mailer.adapter.should eq("smtp")
      end
    end

    context "just past the boundary: V2 YAML with invalid smtp host" do
      it "raises ConfigurationError at load time" do
        dir = File.tempname("amber-mailer-bad-loader")
        Dir.mkdir_p(dir)
        config_path = File.join(dir, "bad_mailer.yml")
        File.write(config_path, <<-YAML)
        server:
          host: 127.0.0.1
          port: 3000
        mailer:
          adapter: "smtp"
          smtp:
            host: ""
        YAML
        begin
          expect_raises(Amber::Exceptions::ConfigurationError, /mailer\.smtp\.host/) do
            Amber::Environment::Loader.new("bad_mailer", dir).settings
          end
        ensure
          File.delete?(config_path)
          Dir.delete(dir) if Dir.exists?(dir)
        end
      end
    end
  end
end

describe Amber::Environment::Settings do
  describe "#app_config=" do
    it "propagates YAML mailer config to Amber::Mailer::Configuration.instance" do
      instance_before = Amber::Mailer::Configuration.instance
      begin
        yaml = <<-YAML
        server:
          host: 127.0.0.1
          port: 3000
        mailer:
          adapter: "smtp"
          default_from: "prod@myapp.com"
          smtp:
            host: "smtp.myapp.com"
        YAML
        app_config = Amber::Configuration::AppConfig.from_yaml(yaml)
        settings = Amber::Environment::Settings.new
        settings.app_config = app_config

        Amber::Mailer::Configuration.instance.adapter.should eq(:smtp)
        Amber::Mailer::Configuration.instance.default_from.should eq("prod@myapp.com")
        Amber::Mailer::Configuration.instance.smtp_host.should eq("smtp.myapp.com")
      ensure
        Amber::Mailer::Configuration.instance = instance_before
      end
    end

    it "does not apply AMBER_MAILER_* to a config assigned in code" do
      instance_before = Amber::Mailer::Configuration.instance
      ENV["AMBER_MAILER_DEFAULT_FROM"] = "env-ignored@myapp.com"
      begin
        Amber::Environment::Settings.new.app_config = Amber::Configuration::AppConfig.from_yaml("mailer:\n  default_from: \"yaml@myapp.com\"\n")
        Amber::Mailer::Configuration.instance.default_from.should eq("yaml@myapp.com")
      ensure
        ENV.delete("AMBER_MAILER_DEFAULT_FROM")
        Amber::Mailer::Configuration.instance = instance_before
      end
    end

    context "at the boundary: config without a mailer: section leaves code configuration intact" do
      it "does not overwrite Amber::Mailer::Configuration.instance when has_mailer_settings? is false" do
        instance_before = Amber::Mailer::Configuration.instance
        begin
          configured_in_code = Amber::Mailer::Configuration.new
          configured_in_code.adapter = :smtp
          configured_in_code.default_from = "code@myapp.com"
          Amber::Mailer::Configuration.instance = configured_in_code

          settings = Amber::Environment::Settings.new
          settings.app_config = Amber::Configuration::AppConfig.from_yaml("server:\n  port: 4000\n")
          Amber::Mailer::Configuration.instance.should be(configured_in_code)
        ensure
          Amber::Mailer::Configuration.instance = instance_before
        end
      end
    end

    context "just past the boundary: invalid mailer: or invalid jobs: section fails atomically" do
      it "keeps previous settings, jobs, and mailer configuration when mailer: is invalid" do
        instance_before = Amber::Mailer::Configuration.instance
        jobs_before = Amber::Jobs.configuration
        settings = Amber::Environment::Settings.new
        app_config_before = settings.to_app_config
        begin
          bad_yaml = <<-YAML
          jobs:
            workers: 4
          mailer:
            adapter: "smtp"
            smtp:
              host: ""
          YAML
          expect_raises(Amber::Exceptions::ConfigurationError, /mailer\.smtp\.host/) do
            settings.app_config = Amber::Configuration::AppConfig.from_yaml(bad_yaml)
          end

          settings.to_app_config.should be(app_config_before)
          Amber::Jobs.configuration.should be(jobs_before)
          Amber::Mailer::Configuration.instance.should be(instance_before)
        ensure
          Amber::Jobs.configuration = jobs_before
          Amber::Mailer::Configuration.instance = instance_before
        end
      end

      it "keeps previous settings, jobs, and mailer configuration when jobs: is invalid" do
        instance_before = Amber::Mailer::Configuration.instance
        jobs_before = Amber::Jobs.configuration
        settings = Amber::Environment::Settings.new
        app_config_before = settings.to_app_config
        begin
          bad_yaml = <<-YAML
          jobs:
            workers: 0
          mailer:
            adapter: "smtp"
            default_from: "prod@myapp.com"
            smtp:
              host: "smtp.myapp.com"
          YAML
          expect_raises(Amber::Exceptions::ConfigurationError, /jobs\.workers/) do
            settings.app_config = Amber::Configuration::AppConfig.from_yaml(bad_yaml)
          end

          settings.to_app_config.should be(app_config_before)
          Amber::Jobs.configuration.should be(jobs_before)
          Amber::Mailer::Configuration.instance.should be(instance_before)
        ensure
          Amber::Jobs.configuration = jobs_before
          Amber::Mailer::Configuration.instance = instance_before
        end
      end
    end
  end
end
