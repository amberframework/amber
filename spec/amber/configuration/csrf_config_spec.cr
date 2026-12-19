require "../../spec_helper"

describe Amber::Configuration::AppConfig do
  context "just past the boundary: csrf.trusted_origins" do
    {"app.example", "https://app.example/", "https://app.example/path", "https://app.example?x", "https://app.example#x",
     "https://user@app.example", "https://", "https://*", "*", "null", "", "https://app.example:-1",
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
