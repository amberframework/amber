require "../../spec_helper"

module Amber::Configuration
  describe MailerConfig do
    describe "#validate!" do
      it "applies independent SMTP timeout overrides before building the adapter" do
        overrides = {
          "AMBER_MAILER_SMTP_CONNECT_TIMEOUT"          => "0.001",
          "AMBER_MAILER_SMTP_READ_TIMEOUT"             => "0.25",
          "AMBER_MAILER_SMTP_WRITE_TIMEOUT"            => "86400",
          "AMBER_MAILER_SMTP_DATA_TERMINATION_TIMEOUT" => "2",
        }
        previous = overrides.keys.to_h { |key| {key, ENV[key]?} }
        begin
          overrides.each { |key, value| ENV[key] = value }
          config = AppConfig.new
          config.mailer.adapter = "smtp"
          EnvOverride.apply_all(config)
          adapter = Amber::Mailer::Configuration.from_settings(config.mailer).build_adapter
          fail "Expected SMTP adapter" unless adapter.is_a?(Amber::Mailer::SMTPAdapter)
          adapter.connect_timeout.should eq 1.millisecond
          adapter.read_timeout.should eq 250.milliseconds
          adapter.write_timeout.should eq 1.day
          adapter.data_termination_timeout.should eq 2.seconds
        ensure
          previous.each { |key, value| ENV[key] = value }
        end
      end

      context "at the boundary: one millisecond and one day" do
        {"connect_timeout", "read_timeout", "write_timeout", "data_termination_timeout"}.each do |key|
          it "mailer.smtp.#{key} retains one millisecond and one day through YAML" do
            {0.001, 86_400.0}.each do |seconds|
              config = MailerConfig.from_yaml("adapter: smtp\nsmtp:\n  #{key}: #{seconds}")
              config.validate!
              config.smtp.should_not eq SMTPConfig.new
              adapter = Amber::Mailer::Configuration.from_settings(config).build_adapter
              fail "Expected SMTP adapter" unless adapter.is_a?(Amber::Mailer::SMTPAdapter)
              {
                "connect_timeout"          => adapter.connect_timeout,
                "read_timeout"             => adapter.read_timeout,
                "write_timeout"            => adapter.write_timeout,
                "data_termination_timeout" => adapter.data_termination_timeout,
              }[key].should eq seconds.seconds
            end
          end
        end
      end

      context "just past the boundary: short and long intervals" do
        {"connect_timeout", "read_timeout", "write_timeout", "data_termination_timeout"}.each do |key|
          it "mailer.smtp.#{key} names the key and the exact invalid duration" do
            {0.001.prev_float, 0.0, -1.0, 86_400.0.next_float}.each do |seconds|
              yaml_value = seconds == 0 ? "0" : seconds.to_s
              config = MailerConfig.from_yaml("adapter: smtp\nsmtp:\n  #{key}: #{yaml_value}")
              error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
              limit = seconds < 0.001 ? "at least 0.001 seconds" : "at most 86400 seconds (one day)"
              error.message.should eq "mailer.smtp.#{key} must be #{limit}, got #{seconds}"
            end
          end
        end
      end
    end
  end
end
