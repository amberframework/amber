require "../../spec_helper"

describe Amber::Configuration::IntervalLimit do
  describe ".error_for" do
    it "returns nil for 30 seconds" do
      Amber::Configuration::IntervalLimit.error_for("server.http2.drain_timeout_seconds", 30.0).should be_nil
    end

    context "at the boundary: one day" do
      it "returns nil for 86400 seconds" do
        Amber::Configuration::IntervalLimit.error_for("jobs.polling_interval_seconds", 86_400.0).should be_nil
      end
    end

    context "just past the boundary: one step past one day" do
      it "names the setting, the limit and the value" do
        Amber::Configuration::IntervalLimit.error_for("jobs.polling_interval_seconds", 86_400.0.next_float).should_not be_nil
        Amber::Configuration::IntervalLimit.error_for("jobs.polling_interval_seconds", 86_400.0.next_float)
          .should eq "jobs.polling_interval_seconds must be at most 86400 seconds (one day), got 86400.00000000001"
      end

      it "refuses NaN, which no comparison passes" do
        Amber::Configuration::IntervalLimit.error_for("jobs.polling_interval_seconds", Float64::NAN)
          .should eq "jobs.polling_interval_seconds must be at most 86400 seconds (one day), got NaN"
      end
    end
  end

  describe ".check!" do
    it "returns 30 seconds" do
      Amber::Configuration::IntervalLimit.check!("server.http2.drain_timeout_seconds", 30.0).should eq 30.0
    end

    context "at the boundary: one day" do
      it "returns the seconds" do
        Amber::Configuration::IntervalLimit.check!("server.http2.idle_timeout_seconds", 86_400.0).should eq 86_400.0
      end
    end

    context "just past the boundary: one step past one day" do
      it "raises ConfigurationError with the message of .error_for" do
        error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.idle_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001") do
          Amber::Configuration::IntervalLimit.check!("server.http2.idle_timeout_seconds", 86_400.0.next_float)
        end
        error.message.should eq "server.http2.idle_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001"
      end
    end
  end

  it "shares its one-day limit with server.request_slots.trim_interval_seconds" do
    Amber::Configuration::MAX_INTERVAL_SECONDS.should eq 86_400.0
    Amber::Configuration::RequestSlotsConfig::MAX_TRIM_INTERVAL_SECONDS.should eq Amber::Configuration::MAX_INTERVAL_SECONDS
  end
end
