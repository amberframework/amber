require "../../spec_helper"

describe ProductionRefusalHelper do
  it "names the caller's line when the refusal has another message" do
    failure = expect_raises(Spec::AssertionFailed) do
      expect_refusal_in_production(Amber::Configuration::ServerConfig.new, "another refusal")
    end

    failure.file.should eq __FILE__
    failure.line.should eq(__LINE__ - 4)
  end

  it "names the caller's line when the message is only a part of the refusal" do
    failure = expect_raises(Spec::AssertionFailed) do
      expect_refusal_in_production(Amber::Configuration::ServerConfig.new, "server.secret_key_base")
    end

    failure.file.should eq __FILE__
    failure.line.should eq(__LINE__ - 4)
  end

  ["staging", nil].each do |earlier|
    it "puts AMBER_ENV back to #{earlier.inspect} after a failure" do
      before_the_example = ENV["AMBER_ENV"]?
      begin
        ENV["AMBER_ENV"] = earlier
        expect_raises(Spec::AssertionFailed) do
          expect_refusal_in_production(Amber::Configuration::ServerConfig.new, "another refusal")
        end
        ENV["AMBER_ENV"]?.should eq earlier
      ensure
        ENV["AMBER_ENV"] = before_the_example
      end
    end
  end
end
