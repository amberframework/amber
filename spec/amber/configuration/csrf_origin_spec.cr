require "../../spec_helper"
require "../../support/csrf_authority_cases"

describe Amber::Configuration::CSRFOrigin do
  describe ".parse" do
    it "normalizes the scheme, host and default port" do
      origin = Amber::Configuration::CSRFOrigin.parse("HTTPS://APP.EXAMPLE:443")
      origin.should_not be_nil
      origin.should eq Amber::Configuration::CSRFOrigin.parse("https://app.example")
    end

    context "at the boundary: serialized origin" do
      {
        {"https://[2001:0DB8:0:0:0:0:0:1]:443", "https://[2001:db8::1]"},
        {"https://[0:0:0:0:0:0:0:1]", "https://[::1]"},
        {"http://[::ffff:c0a8:101]", "http://[::ffff:192.168.1.1]"},
      }.each do |value, equivalent|
        it "compares #{value} by IPv6 address" do
          origin = Amber::Configuration::CSRFOrigin.parse(value) || fail "Expected #{value} to parse"
          origin.should eq Amber::Configuration::CSRFOrigin.parse(equivalent)
        end
      end

      it "accepts a single host with an explicit port" do
        Amber::Configuration::CSRFOrigin.parse("http://a:0").should_not be_nil
        Amber::Configuration::CSRFOrigin.parse("https://[::1]:65535").should_not be_nil
      end
    end

    context "just past the boundary: serialized origin" do
      it "refuses a missing or unsupported scheme, an extra slash and an overflowing port" do
        Amber::Configuration::CSRFOrigin.parse("app.example").should be_nil
        {"", "ftp", "ws", "httpx"}.each do |scheme|
          Amber::Configuration::CSRFOrigin.parse("#{scheme}://app.example").should be_nil
          Amber::Configuration::CSRFOrigin.from_authority(scheme, "app.example").should be_nil
        end
        Amber::Configuration::CSRFOrigin.parse("https://app.example/").should be_nil
        Amber::Configuration::CSRFOrigin.parse("https://[::1]:65536").should be_nil
        message = "Invalid csrf.trusted_origins entry \"https://[::1]:65536\". Expected an HTTP or HTTPS origin with an optional port."
        failure = expect_raises(Amber::Exceptions::ConfigurationError, message) do
          Amber::Configuration::CSRFConfig.new.trusted_origins = ["https://[::1]:65536"]
        end
        failure.message.should eq message
      end
    end
  end

  describe ".from_authority" do
    it "compares effective ports within the same scheme" do
      origin = Amber::Configuration::CSRFOrigin.from_authority("http", "app.example:80")
      origin.should_not be_nil
      origin.should eq Amber::Configuration::CSRFOrigin.from_authority("http", "app.example")
      origin.should_not eq Amber::Configuration::CSRFOrigin.from_authority("https", "app.example:80")
      secure = Amber::Configuration::CSRFOrigin.parse("https://app.example") || fail "Expected HTTPS to parse"
      Amber::Configuration::CSRFOrigin.from_authority("HTTPS", "app.example:443").should eq secure
      Amber::Configuration::CSRFOrigin.from_authority("https", "app.example").should eq secure
    end

    context "at the boundary: authority" do
      it "accepts the first and last port" do
        Amber::Configuration::CSRFOrigin.from_authority("http", "localhost:0").should_not be_nil
        Amber::Configuration::CSRFOrigin.from_authority("http", "localhost:65535").should_not be_nil
      end
    end

    context "just past the boundary: authority" do
      it "refuses a missing host, malformed address or out-of-range port" do
        {"", ":80", "::1", "[invalid]", "localhost:-1", "localhost:65536"}.each do |authority|
          Amber::Configuration::CSRFOrigin.from_authority("http", authority).should be_nil
          entry = "http://#{authority}"
          message = "Invalid csrf.trusted_origins entry #{entry.inspect}. Expected an HTTP or HTTPS origin with an optional port."
          failure = expect_raises(Amber::Exceptions::ConfigurationError, message) do
            Amber::Configuration::CSRFConfig.new.trusted_origins = [entry]
          end
          failure.message.should eq message
        end
      end
    end
  end

  context "at the boundary: authority characters" do
    CSRFAuthorityCases::LIST_OF_EDGES.each do |accepted, refused|
      it "parses #{accepted.inspect} and refuses #{refused.inspect} in both forms" do
        origin = Amber::Configuration::CSRFOrigin.parse("http://#{accepted}")
        origin.should_not be_nil
        Amber::Configuration::CSRFOrigin.from_authority("http", accepted).should eq origin
        Amber::Configuration::CSRFOrigin.parse("http://#{refused}").should be_nil
        Amber::Configuration::CSRFOrigin.from_authority("http", refused).should be_nil
      end
    end
  end
end
