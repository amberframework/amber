require "../../spec_helper"

# Every entry that takes a jobs polling or scheduler interval refuses a span
# of zero or less (the loop would repeat without pausing) and one past one
# day, with the wording the YAML path gives (#2169).

private def check_interval_entry(name : String, &entry : Time::Span -> Time::Span) : Nil
  context "at the boundary: one nanosecond and one day" do
    it "accepts both" do
      entry.call(1.nanosecond).should eq 1.nanosecond
      entry.call(1.day).should eq 1.day
    end
  end

  [{Time::Span.zero, "0.0"}, {-1.nanosecond, "-1.0e-9"}].each do |(span, written)|
    context "just past the boundary: #{written} seconds" do
      it "raises ConfigurationError with the whole message" do
        error = expect_raises(Amber::Exceptions::ConfigurationError) { entry.call(span) }
        error.message.should eq "#{name} must be a positive number of seconds, got #{written}"
      end
    end
  end

  context "just past the boundary: one nanosecond past one day" do
    it "raises ConfigurationError with the whole message" do
      error = expect_raises(Amber::Exceptions::ConfigurationError) { entry.call(1.day + 1.nanosecond) }
      error.message.should eq "#{name} must be at most 86400 seconds (one day), got 86400.000000001"
    end
  end
end

describe "jobs interval entries (#2169)" do
  describe "Amber::Jobs::Configuration#polling_interval=" do
    check_interval_entry("jobs.polling_interval") do |span|
      configuration = Amber::Jobs::Configuration.new
      configuration.polling_interval = span
      configuration.polling_interval
    end

    it "keeps the previous interval when it refuses one" do
      configuration = Amber::Jobs::Configuration.new
      error = expect_raises(Amber::Exceptions::ConfigurationError) { configuration.polling_interval = Time::Span.zero }
      error.message.should eq "jobs.polling_interval must be a positive number of seconds, got 0.0"
      configuration.polling_interval.should eq 1.second
    end
  end

  describe "Amber::Jobs::Configuration#scheduler_interval=" do
    check_interval_entry("jobs.scheduler_interval") do |span|
      configuration = Amber::Jobs::Configuration.new
      configuration.scheduler_interval = span
      configuration.scheduler_interval
    end

    it "keeps the previous interval when it refuses one" do
      configuration = Amber::Jobs::Configuration.new
      error = expect_raises(Amber::Exceptions::ConfigurationError) { configuration.scheduler_interval = -1.second }
      error.message.should eq "jobs.scheduler_interval must be a positive number of seconds, got -1.0"
      configuration.scheduler_interval.should eq 5.seconds
    end
  end

  describe "Amber::Jobs::Worker.new(polling_interval:)" do
    check_interval_entry("jobs.polling_interval") do |span|
      Amber::Jobs::Worker.new(adapter: Amber::Jobs::MemoryQueueAdapter.new, polling_interval: span).polling_interval
    end
  end

  describe "Amber::Jobs::Scheduler.new(interval:)" do
    check_interval_entry("jobs.scheduler_interval") do |span|
      Amber::Jobs::Scheduler.new(adapter: Amber::Jobs::MemoryQueueAdapter.new, interval: span).interval
    end
  end

  {"polling_interval_seconds", "scheduler_interval_seconds"}.each do |setting|
    describe "Amber::Configuration::JobsConfig##{setting}=" do
      set = ->(config : Amber::Configuration::JobsConfig, seconds : Float64) do
        if setting == "polling_interval_seconds"
          config.polling_interval_seconds = seconds
        else
          config.scheduler_interval_seconds = seconds
        end
      end

      context "at the boundary: the smallest positive Float64 and one day" do
        it "accepts both" do
          config = Amber::Configuration::JobsConfig.new
          set.call(config, 0.0.next_float).should eq 0.0.next_float
          set.call(config, 86_400.0).should eq 86_400.0
          config.validate!
        end
      end

      # 0.0 and -0.0 are equal as Hash keys, so each pair is listed apart.
      [{0.0, "0.0"}, {-0.0, "-0.0"}, {-1.0, "-1.0"}].each do |(seconds, written)|
        context "just past the boundary: #{written}" do
          it "raises ConfigurationError with the message validate! gives, and keeps the value" do
            config = Amber::Configuration::JobsConfig.new
            before = setting == "polling_interval_seconds" ? config.polling_interval_seconds : config.scheduler_interval_seconds
            error = expect_raises(Amber::Exceptions::ConfigurationError) { set.call(config, seconds) }
            error.message.should eq "jobs.#{setting} must be a positive number of seconds, got #{written}"
            after = setting == "polling_interval_seconds" ? config.polling_interval_seconds : config.scheduler_interval_seconds
            after.should eq before
          end
        end
      end

      context "just past the boundary: NaN" do
        it "raises ConfigurationError with the positive-seconds message" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { set.call(Amber::Configuration::JobsConfig.new, Float64::NAN) }
          error.message.should eq "jobs.#{setting} must be a positive number of seconds, got NaN"
        end
      end
    end
  end
end
