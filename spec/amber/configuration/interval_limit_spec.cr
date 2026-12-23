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

  describe ".positive_error_for" do
    it "returns nil for 1 second" do
      Amber::Configuration::IntervalLimit.positive_error_for("jobs.polling_interval_seconds", 1.0).should be_nil
    end

    context "at the boundary: the smallest positive Float64 and one day" do
      it "returns nil for both" do
        Amber::Configuration::IntervalLimit.positive_error_for("jobs.polling_interval_seconds", 0.0.next_float).should be_nil
        Amber::Configuration::IntervalLimit.positive_error_for("jobs.polling_interval_seconds", 86_400.0).should be_nil
      end
    end

    context "just past the boundary: 0, NaN and one step past one day" do
      it "names the setting and the value at 0" do
        Amber::Configuration::IntervalLimit.positive_error_for("jobs.polling_interval_seconds", 0.0).should_not be_nil
        Amber::Configuration::IntervalLimit.positive_error_for("jobs.polling_interval_seconds", 0.0)
          .should eq "jobs.polling_interval_seconds must be a positive number of seconds, got 0.0"
      end

      it "refuses NaN as not positive" do
        Amber::Configuration::IntervalLimit.positive_error_for("jobs.polling_interval_seconds", Float64::NAN)
          .should eq "jobs.polling_interval_seconds must be a positive number of seconds, got NaN"
      end

      it "gives the one-day message past one day" do
        Amber::Configuration::IntervalLimit.positive_error_for("jobs.polling_interval_seconds", 86_400.0.next_float)
          .should eq "jobs.polling_interval_seconds must be at most 86400 seconds (one day), got 86400.00000000001"
      end
    end
  end

  describe ".check_positive!" do
    it "returns 1 second" do
      Amber::Configuration::IntervalLimit.check_positive!("jobs.scheduler_interval_seconds", 1.0).should eq 1.0
    end

    context "at the boundary: the smallest positive Float64 and one day" do
      it "returns the seconds" do
        Amber::Configuration::IntervalLimit.check_positive!("jobs.scheduler_interval_seconds", 0.0.next_float).should eq 0.0.next_float
        Amber::Configuration::IntervalLimit.check_positive!("jobs.scheduler_interval_seconds", 86_400.0).should eq 86_400.0
      end
    end

    context "just past the boundary: 0 and one step past one day" do
      it "raises ConfigurationError with the message of .positive_error_for at 0" do
        error = expect_raises(Amber::Exceptions::ConfigurationError) do
          Amber::Configuration::IntervalLimit.check_positive!("jobs.scheduler_interval_seconds", 0.0)
        end
        error.message.should eq "jobs.scheduler_interval_seconds must be a positive number of seconds, got 0.0"
      end

      it "raises ConfigurationError with the message of .positive_error_for past one day" do
        error = expect_raises(Amber::Exceptions::ConfigurationError) do
          Amber::Configuration::IntervalLimit.check_positive!("jobs.scheduler_interval_seconds", 86_400.0.next_float)
        end
        error.message.should eq "jobs.scheduler_interval_seconds must be at most 86400 seconds (one day), got 86400.00000000001"
      end
    end
  end

  it "shares its one-day limit with server.request_slots.trim_interval_seconds" do
    Amber::Configuration::MAX_INTERVAL_SECONDS.should eq 86_400.0
    Amber::Configuration::RequestSlotsConfig::MAX_TRIM_INTERVAL_SECONDS.should eq Amber::Configuration::MAX_INTERVAL_SECONDS
  end
end
