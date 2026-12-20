require "../../spec_helper"
require "../../support/csrf_authority_cases"

describe Amber::Configuration::CSRFConfig do
  describe "#after_initialize" do
    it "starts empty and indexes origins at both port boundaries during YAML loading" do
      Amber::Configuration::AppConfig.new.csrf.trusted_origins.should be_empty
      config = Amber::Configuration::AppConfig.from_yaml(<<-YAML).csrf
        server: {}
        csrf:
          trusted_origins: ["http://localhost:0", "https://[::1]:65535", "https://app.example"]
        YAML
      config.trusted_origins.should eq ["http://localhost:0", "https://[::1]:65535", "https://app.example"]
      {"http://localhost:0", "https://[::1]:65535", "https://app.example:443"}.each do |entry|
        origin = Amber::Configuration::CSRFOrigin.parse(entry) || fail "Expected #{entry} to parse"
        config.trusts?(origin).should be_true
      end
    end

    context "at the boundary: the smallest trust list" do
      it "trusts no origins when the section is absent or empty" do
        origin = Amber::Configuration::CSRFOrigin.parse("https://app.example") || fail "Expected origin to parse"
        {"server: {}", "csrf: {}", "csrf: {trusted_origins: []}"}.each do |yaml|
          config = Amber::Configuration::AppConfig.from_yaml(yaml).csrf
          config.trusted_origins.should be_empty
          config.trusts?(origin).should be_false
        end
      end
    end

    context "just past the boundary: csrf.trusted_origins" do
      it "refuses an unknown key in the csrf section" do
        message = "Unknown yaml attribute: allowed_origins at line 1, column 8"
        failure = expect_raises(YAML::ParseException, message) do
          Amber::Configuration::AppConfig.from_yaml("csrf: {allowed_origins: []}")
        end
        failure.message.should eq message
      end

      {"://app.example", "ftp://app.example", "ws://app.example", "httpx://app.example",
       "app.example", "https://app.example/", "https://app.example/path", "https://app.example?x", "https://app.example#x",
       "https://user@app.example", "https://", "https://*", "*", "null", "", "https://[::1%]", "https://[::1%eth0]:65535", "https://app.example:-1",
       "https://app.example:65536", "https://app.example:", "https://app.example:abc"}.each do |entry|
        it "names #{entry.inspect} when refusing the settings file" do
          message = "Invalid csrf.trusted_origins entry #{entry.inspect}. Expected an HTTP or HTTPS origin with an optional port."
          failure = expect_raises(Amber::Exceptions::ConfigurationError, message) do
            Amber::Configuration::AppConfig.from_yaml("server: {}\ncsrf:\n  trusted_origins: [#{entry.inspect}]\n")
          end
          failure.message.should eq message
        end
      end
    end
  end

  describe "#trusted_origins=" do
    it "preserves the last valid list through caller mutations and a refused update" do
      config = Amber::Configuration::CSRFConfig.new
      entries = ["https://first.example"]
      config.trusted_origins = entries
      entries.clear
      config.trusted_origins.clear
      config.trusted_origins.should eq ["https://first.example"]
      first = Amber::Configuration::CSRFOrigin.parse("https://first.example") || fail "Expected the first origin"
      second = Amber::Configuration::CSRFOrigin.parse("https://second.example") || fail "Expected the second origin"
      config.trusts?(first).should be_true
      message = "Invalid csrf.trusted_origins entry \"bad\". Expected an HTTP or HTTPS origin with an optional port."
      failure = expect_raises(Amber::Exceptions::ConfigurationError, message) do
        config.trusted_origins = ["https://second.example", "bad"]
      end
      failure.message.should eq message
      config.trusted_origins.should eq ["https://first.example"]
      config.trusts?(first).should be_true
      config.trusts?(second).should be_false
      config.trusted_origins = ["https://second.example"]
      config.trusts?(first).should be_false
      config.trusts?(second).should be_true
    end

    context "at the boundary: replacing a list" do
      it "accepts both port boundaries and removes all trust on clearing the list" do
        config = Amber::Configuration::CSRFConfig.new
        entries = ["http://localhost:0", "https://app.example:65535"]
        origins = entries.map { |entry| Amber::Configuration::CSRFOrigin.parse(entry) || fail "Expected #{entry} to parse" }
        origins.each { |origin| config.trusts?(origin).should be_false }
        config.trusted_origins = entries
        config.trusted_origins.should eq entries
        origins.each { |origin| config.trusts?(origin).should be_true }
        config.trusted_origins = [] of String
        config.trusted_origins.should be_empty
        origins.each { |origin| config.trusts?(origin).should be_false }
      end
    end

    context "just past the boundary: invalid port" do
      {"http://localhost:-1", "https://app.example:65536"}.each do |entry|
        it "refuses #{entry} before changing the list" do
          config = Amber::Configuration::CSRFConfig.new
          message = "Invalid csrf.trusted_origins entry #{entry.inspect}. Expected an HTTP or HTTPS origin with an optional port."
          failure = expect_raises(Amber::Exceptions::ConfigurationError, message) { config.trusted_origins = [entry] }
          failure.message.should eq message
          config.trusted_origins.should be_empty
        end
      end
    end

    context "just past the boundary: trusted origin characters" do
      CSRFAuthorityCases::LIST_OF_EDGES.each do |accepted, refused|
        it "keeps #{accepted.inspect} trusted after refusing #{refused.inspect}" do
          config = Amber::Configuration::CSRFConfig.new
          entry = "http://#{accepted}"
          config.trusted_origins = [entry]
          origin = Amber::Configuration::CSRFOrigin.parse(entry) || fail "Expected #{entry} to parse"
          config.trusts?(origin).should be_true

          invalid = "http://#{refused}"
          message = "Invalid csrf.trusted_origins entry #{invalid.inspect}. Expected an HTTP or HTTPS origin with an optional port."
          failure = expect_raises(Amber::Exceptions::ConfigurationError, message) { config.trusted_origins = [invalid] }
          failure.message.should eq message
          config.trusted_origins.should eq [entry]
          config.trusts?(origin).should be_true
        end
      end
    end
  end
end
