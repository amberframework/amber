require "../../spec_helper"

describe ProductionRefusalHelper do
  # The start of the failure for a refusal with another message. The backtrace
  # that follows it differs by machine.
  another_message = "Expected Amber::Exceptions::ConfigurationError with message containing: \"another refusal\"\n" \
                    "     got Amber::Exceptions::ConfigurationError with message: " \
                    "\"server.secret_key_base must be set in production\"\n"

  it "names the caller's line when the refusal has another message" do
    failure = expect_raises(Spec::AssertionFailed, another_message) do
      expect_refusal_in_production(Amber::Configuration::ServerConfig.new, "another refusal")
    end

    failure.file.should eq __FILE__
    failure.line.should eq(__LINE__ - 4)
  end

  it "names the caller's line when the message is only a part of the refusal" do
    only_a_part = "Expected: \"server.secret_key_base\"\n" \
                  "     got: \"server.secret_key_base must be set in production\""
    failure = expect_raises(Spec::AssertionFailed, only_a_part) do
      expect_refusal_in_production(Amber::Configuration::ServerConfig.new, "server.secret_key_base")
    end

    failure.file.should eq __FILE__
    failure.line.should eq(__LINE__ - 4)
    failure.message.should eq only_a_part
  end

  ["staging", nil].each do |earlier|
    it "puts AMBER_ENV back to #{earlier.inspect} after a failure" do
      before_the_example = ENV["AMBER_ENV"]?
      begin
        ENV["AMBER_ENV"] = earlier
        expect_raises(Spec::AssertionFailed, another_message) do
          expect_refusal_in_production(Amber::Configuration::ServerConfig.new, "another refusal")
        end
        ENV["AMBER_ENV"]?.should eq earlier
      ensure
        ENV["AMBER_ENV"] = before_the_example
      end
    end
  end
end
