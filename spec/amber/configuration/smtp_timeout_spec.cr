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
          it "loads the #{key} environment override at both limits" do
            variable = "AMBER_MAILER_SMTP_#{key.upcase}"
            previous = ENV[variable]?
            begin
              {0.001, 86_400.0}.each do |seconds|
                ENV[variable] = seconds.to_s
                config = EnvOverride.apply_all(AppConfig.new)
                config.mailer.validate!
                config.mailer.smtp.should eq MailerConfig.from_yaml("smtp:\n  #{key}: #{seconds}").smtp
                config.mailer.smtp.should_not eq SMTPConfig.new
              end
            ensure
              ENV[variable] = previous
            end
          end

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
          it "rejects non-finite and overflow-sized mailer.smtp.#{key} before span conversion" do
            {"inf" => "Infinity", "nan" => "NaN", "1e300" => "1.0e+300"}.each do |written, read|
              config = MailerConfig.from_yaml("adapter: smtp\nsmtp:\n  #{key}: #{written}")
              error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
              error.message.should eq "mailer.smtp.#{key} must be at most 86400 seconds (one day), got #{read}"
            end
          end

          it "names empty and nonnumeric YAML scalars for mailer.smtp.#{key}" do
            {"", "slow"}.each do |value|
              yaml = "adapter: smtp\nsmtp:\n  #{key}: #{value.inspect}"
              error = expect_raises(YAML::ParseException) { MailerConfig.from_yaml(yaml) }
              error.message.should eq "Expected a number of seconds, not #{value.inspect} at line 3, column #{key.size + 5}"
            end
          end

          it "refuses malformed or non-finite #{key} environment overrides" do
            variable = "AMBER_MAILER_SMTP_#{key.upcase}"
            previous = ENV[variable]?
            begin
              {"", "slow", "inf", "-inf", "nan", "1e999"}.each do |written|
                ENV[variable] = written
                error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
                error.message.should eq "#{variable} must be a finite number, got #{written.inspect}"
              end
            ensure
              ENV[variable] = previous
            end
          end

          it "checks both bounds after applying the #{key} environment override" do
            variable = "AMBER_MAILER_SMTP_#{key.upcase}"
            previous = ENV[variable]?
            begin
              {0.001.prev_float, 0.0, -1.0, 86_400.0.next_float, 1e300}.each do |seconds|
                ENV[variable] = seconds.to_s
                config = EnvOverride.apply_all(AppConfig.new)
                limit = seconds < 0.001 ? "at least 0.001 seconds" : "at most 86400 seconds (one day)"
                error = expect_raises(Amber::Exceptions::ConfigurationError) { config.mailer.validate! }
                error.message.should eq "mailer.smtp.#{key} must be #{limit}, got #{seconds}"
              end
            ensure
              ENV[variable] = previous
            end
          end

          it "mailer.smtp.#{key} names the key and the exact invalid duration" do
            {0.001.prev_float, 0.0, -1.0, 86_400.0.next_float}.each do |seconds|
              yaml_value = seconds == 0 ? "0" : seconds.to_s
              config = MailerConfig.from_yaml("adapter: smtp\nsmtp:\n  #{key}: #{yaml_value}")
              limit = seconds < 0.001 ? "at least 0.001 seconds" : "at most 86400 seconds (one day)"
              error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
              error.message.should eq "mailer.smtp.#{key} must be #{limit}, got #{seconds}"
            end
          end
        end
      end
    end
  end
end
