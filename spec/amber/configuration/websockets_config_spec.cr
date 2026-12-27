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

# The whole message of the error that refuses one `allowed_origins` entry.
private def refusal_of_origin(entry : String) : String
  "Configuration errors:\n  - websockets.allowed_origins: #{entry.inspect} is not an origin; " \
  "write it as a browser sends it, for example \"https://app.example\" " \
  "(lowercase, scheme and host, a port only when it is not the default, no path)"
end

# Expects both ways an entry reaches the settings to refuse it: the settings
# file, checked by `validate!`, and assignment.
private def expect_origin_refused(entry : String) : Nil
  message = refusal_of_origin(entry)
  config = websockets_config_from({"allowed_origins" => [entry]}.to_yaml)
  error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
  error.message.should eq message
  error = expect_raises(Amber::Exceptions::ConfigurationError) do
    Amber::Configuration::WebSocketsConfig.new.allowed_origins = [entry]
  end
  error.message.should eq message
end

private def expect_origin_accepted(entry : String) : Nil
  errors_validating(websockets_config_from({"allowed_origins" => [entry]}.to_yaml)).should be_empty
  config = Amber::Configuration::WebSocketsConfig.new
  config.allowed_origins = [entry]
  config.allowed_origins.should eq [entry]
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

      context "just past the boundary: an allowed origin that names its scheme's default port" do
        {"https://app.example:443", "http://app.example:80", "https://[::1]:443", "http://[::1]:80"}.each do |entry|
          it "refuses #{entry}" do
            expect_origin_refused(entry)
          end
        end
      end

      context "at the boundary: the ports of an allowed origin" do
        {"https://app.example:80", "http://app.example:443",
         "https://app.example:442", "https://app.example:444",
         "http://app.example:79", "http://app.example:81",
         "https://app.example:8443", "http://app.example:8080",
         "https://[::1]", "https://[::1]:8443", "http://[::80]"}.each do |entry|
          it "accepts #{entry}" do
            expect_origin_accepted(entry)
          end
        end
      end

      context "just past the boundary: an allowed origin that is not scheme, host and port" do
        {"https://user@app.example", "https://app.example?q", "https://app.example#f",
         "https://app .example", "https://app.example.", "https://app.example:"}.each do |entry|
          it "refuses #{entry.inspect}" do
            expect_origin_refused(entry)
          end
        end
      end

      context "proof: exhaustive in-memory walk of allowed_origins combinations" do
        it "proves the shared OriginRule facts and every scheme, host, port, and malformed combination through validate! and allowed_origins=" do
          # Literal RFC 6454 section 6.2 / issue #2327 facts checked against the
          # shared declaration so any mistake in the declaration itself fails.
          declared_schemes = WebSocketsConfig::OriginRule::SCHEMES.map { |item| {item.scheme, item.default_port} }
          unless declared_schemes == { {"https", 443_u16}, {"http", 80_u16} }
            fail "rule violated: declared origin schemes are https (default port 443) and http (default port 80) — got #{declared_schemes.inspect}"
          end
          unless WebSocketsConfig::OriginRule::FORBIDDEN_TRAILING == {'.', ':'}
            fail "rule violated: forbidden trailing characters are '.' and ':' — got #{WebSocketsConfig::OriginRule::FORBIDDEN_TRAILING.inspect}"
          end
          unless WebSocketsConfig::OriginRule::FORBIDDEN_CHARS == {'/', '?', '#', '@'}
            fail "rule violated: forbidden authority characters are '/', '?', '#', and '@' — got #{WebSocketsConfig::OriginRule::FORBIDDEN_CHARS.inspect}"
          end
          unless WebSocketsConfig::ANY_ORIGIN == "*"
            fail "rule violated: the any-origin wildcard is \"*\" — got #{WebSocketsConfig::ANY_ORIGIN.inspect}"
          end

          # Literal expected default-port suffix per scheme from RFC 6454 section 6.2.
          literal_default_port = {"https" => ":443", "http" => ":80"}
          hosts = {"app.example", "[::1]", "[::80]", "[::443]"}
          ports = {"", ":79", ":80", ":81", ":442", ":443", ":444", ":4430", ":8080", ":8443", ":"}

          default_port_rule = "an entry naming its scheme's default port is refused at boot and on assignment with the exact configuration error"
          accepted_port_rule = "an entry with no port, the other scheme's default port, an adjacent port, or a non-default port containing the default port digits is accepted"
          malformed_rule = "an entry with a malformed scheme, separator, case, empty host, forbidden character, trailing dot, or trailing colon is refused at boot and on assignment with the exact configuration error"
          wildcard_rule = "the any-origin wildcard \"*\" is accepted at boot and on assignment"

          checked_cases : UInt16 = 0_u16

          # 1. Exhaustive scheme x host x port grid (2 x 4 x 11 = 88 origins x 2 entry points = 176 cases).
          WebSocketsConfig::OriginRule::SCHEMES.each do |scheme_entry|
            scheme = scheme_entry.scheme
            expected_default = literal_default_port[scheme]
            hosts.each do |host|
              ports.each do |port|
                entry = "#{scheme}://#{host}#{port}"
                if port == expected_default
                  assert_origin_refused_by_rule(entry, default_port_rule)
                elsif port == ":"
                  assert_origin_refused_by_rule(entry, malformed_rule)
                else
                  assert_origin_accepted_by_rule(entry, accepted_port_rule)
                end
                checked_cases += 2_u16
              end
            end
          end

          # 2. Malformed tokens across both schemes and both host shapes (2 x 2 x 8 + 2 x 4 = 40 origins x 2 entry points = 80 cases).
          WebSocketsConfig::OriginRule::SCHEMES.each do |scheme_entry|
            scheme = scheme_entry.scheme
            {"app.example", "[::1]"}.each do |host|
              {
                "#{scheme}://#{host}.",
                "#{scheme}://#{host}/",
                "#{scheme}://#{host}?q",
                "#{scheme}://#{host}#f",
                "#{scheme}://user@#{host}",
                "#{scheme}://#{host} ",
                "#{scheme}://#{host}\t",
                "#{scheme.upcase}://#{host}",
              }.each do |entry|
                assert_origin_refused_by_rule(entry, malformed_rule)
                checked_cases += 2_u16
              end
            end

            {
              "#{scheme}://",
              "#{scheme}://APP.example",
              "#{scheme}://[::A]",
              "#{scheme}://app .example",
            }.each do |entry|
              assert_origin_refused_by_rule(entry, malformed_rule)
              checked_cases += 2_u16
            end
          end

          # 3. Scheme-independent malformed origins and the wildcard (6 origins x 2 entry points = 12 cases).
          {"app.example", "ftp://app.example", "ws://app.example", "wss://app.example", ""}.each do |entry|
            assert_origin_refused_by_rule(entry, malformed_rule)
            checked_cases += 2_u16
          end

          assert_origin_accepted_by_rule("*", wildcard_rule)
          checked_cases += 2_u16

          checked_cases.should eq 268_u16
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

# Checks that OriginRule.allowed_entry?, validate!, and allowed_origins= all
# refuse *entry* with the exact ConfigurationError message, naming *rule* on
# any discrepancy.
private def assert_origin_refused_by_rule(entry : String, rule : String) : Nil
  expected_message = refusal_of_origin(entry)

  if Amber::Configuration::WebSocketsConfig::OriginRule.allowed_entry?(entry)
    fail "rule violated: #{rule} (entry=#{entry.inspect}, via=OriginRule.allowed_entry?): expected false, got true"
  end

  {:validate, :assign}.each do |entry_point|
    raised_message : String? = nil
    begin
      case entry_point
      when :validate
        websockets_config_from({"allowed_origins" => [entry]}.to_yaml).validate!
      when :assign
        Amber::Configuration::WebSocketsConfig.new.allowed_origins = [entry]
      end
    rescue ex : Amber::Exceptions::ConfigurationError
      raised_message = ex.message
    end

    if raised_message.nil?
      fail "rule violated: #{rule} (entry=#{entry.inspect}, via=#{entry_point}): expected Amber::Exceptions::ConfigurationError, got none"
    end
    if raised_message != expected_message
      fail "rule violated: #{rule} (entry=#{entry.inspect}, via=#{entry_point}): expected message #{expected_message.inspect}, got #{raised_message.inspect}"
    end
  end
end

# Checks that OriginRule.allowed_entry?, validate!, and allowed_origins= all
# accept *entry* without error, naming *rule* on any discrepancy.
private def assert_origin_accepted_by_rule(entry : String, rule : String) : Nil
  unless Amber::Configuration::WebSocketsConfig::OriginRule.allowed_entry?(entry)
    fail "rule violated: #{rule} (entry=#{entry.inspect}, via=OriginRule.allowed_entry?): expected true, got false"
  end

  {:validate, :assign}.each do |entry_point|
    begin
      case entry_point
      when :validate
        websockets_config_from({"allowed_origins" => [entry]}.to_yaml).validate!
      when :assign
        config = Amber::Configuration::WebSocketsConfig.new
        config.allowed_origins = [entry]
        unless config.allowed_origins == [entry]
          fail "rule violated: #{rule} (entry=#{entry.inspect}, via=:assign): stored #{config.allowed_origins.inspect}, expected #{[entry].inspect}"
        end
      end
    rescue ex : Amber::Exceptions::ConfigurationError
      fail "rule violated: #{rule} (entry=#{entry.inspect}, via=#{entry_point}): unexpected ConfigurationError: #{ex.message}"
    end
  end
end
