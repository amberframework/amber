require "../../spec_helper"

# The websockets settings as an application's settings file sets them. A
# document the settings refuse (an unknown key, a value of the wrong type)
# fails the example and names the refusal.
private def websockets_config_from(yaml : String) : Amber::Configuration::WebSocketsConfig
  Amber::Configuration::WebSocketsConfig.from_yaml(yaml)
rescue ex : YAML::ParseException
  fail "the settings were refused: #{ex.message}"
end

private def errors_validating(config : Amber::Configuration::WebSocketsConfig) : Array(String)
  config.validate!
  [] of String
rescue ex : Amber::Exceptions::ConfigurationError
  ex.list_of_errors
end

module Amber::Configuration
  describe WebSocketsConfig do
    describe "defaults" do
      it "lets a socket join 100 channels and a channel hold 10,000 sockets" do
        config = WebSocketsConfig.new
        config.to_yaml.should contain "max_channels_per_socket: 100\n"
        config.to_yaml.should contain "max_subscribers_per_channel: 10000\n"
        errors_validating(config).should be_empty
      end
    end

    describe "#validate!" do
      it "accepts the defaults" do
        errors_validating(WebSocketsConfig.new).should be_empty
      end

      context "at the boundary: max_channels_per_socket" do
        it "accepts 1 and 10,000" do
          errors_validating(websockets_config_from("max_channels_per_socket: 1")).should be_empty
          errors_validating(websockets_config_from("max_channels_per_socket: 10000")).should be_empty
        end
      end

      context "just past the boundary: max_channels_per_socket" do
        it "refuses 0, naming the setting and its range" do
          expect_raises(Amber::Exceptions::ConfigurationError, "websockets.max_channels_per_socket: 0 is outside 1 to 10000") do
            websockets_config_from("max_channels_per_socket: 0").validate!
          end
        end

        it "refuses 10,001, naming the setting and its range" do
          expect_raises(Amber::Exceptions::ConfigurationError, "websockets.max_channels_per_socket: 10001 is outside 1 to 10000") do
            websockets_config_from("max_channels_per_socket: 10001").validate!
          end
        end
      end

      context "at the boundary: max_subscribers_per_channel" do
        it "accepts 1 and 1,000,000" do
          errors_validating(websockets_config_from("max_subscribers_per_channel: 1")).should be_empty
          errors_validating(websockets_config_from("max_subscribers_per_channel: 1000000")).should be_empty
        end
      end

      context "just past the boundary: max_subscribers_per_channel" do
        it "refuses 0, naming the setting and its range" do
          expect_raises(Amber::Exceptions::ConfigurationError, "websockets.max_subscribers_per_channel: 0 is outside 1 to 1000000") do
            websockets_config_from("max_subscribers_per_channel: 0").validate!
          end
        end

        it "refuses 1,000,001, naming the setting and its range" do
          expect_raises(Amber::Exceptions::ConfigurationError, "websockets.max_subscribers_per_channel: 1000001 is outside 1 to 1000000") do
            websockets_config_from("max_subscribers_per_channel: 1000001").validate!
          end
        end
      end

      context "just past the boundary: a value too large for Int32" do
        it "is refused when the settings are read, naming the type" do
          {"max_channels_per_socket", "max_subscribers_per_channel"}.each do |setting|
            expect_raises(YAML::ParseException, "Can't read Int32") do
              WebSocketsConfig.from_yaml("#{setting}: 2147483648")
            end
          end
        end
      end

      context "just past the boundary: a negative value" do
        it "refuses -1, naming the setting and its range" do
          expect_raises(Amber::Exceptions::ConfigurationError, "websockets.max_channels_per_socket: -1 is outside 1 to 10000") do
            websockets_config_from("max_channels_per_socket: -1").validate!
          end
          expect_raises(Amber::Exceptions::ConfigurationError, "websockets.max_subscribers_per_channel: -1 is outside 1 to 1000000") do
            websockets_config_from("max_subscribers_per_channel: -1").validate!
          end
        end
      end

      it "reports every setting out of range at once" do
        config = websockets_config_from("heartbeat_interval_seconds: 0\nmax_channels_per_socket: 0\nmax_subscribers_per_channel: 0")
        errors_validating(config).should eq [
          "websockets.heartbeat_interval_seconds: 0 is outside 1 to 30",
          "websockets.max_channels_per_socket: 0 is outside 1 to 10000",
          "websockets.max_subscribers_per_channel: 0 is outside 1 to 1000000",
        ]
      end
    end
  end
end
