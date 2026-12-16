require "../../spec_helper"

describe Amber::Jobs::Configuration do
  describe "#initialize" do
    it "sets sensible defaults" do
      config = Amber::Jobs::Configuration.new

      config.adapter.should eq(:memory)
      config.list_of_queues.should eq(["default"])
      config.number_of_workers.should eq(1)
      config.is_work_stealing_enabled?.should be_false
      config.polling_interval.should eq(1.second)
      config.scheduler_interval.should eq(5.seconds)
      config.is_auto_start_enabled?.should be_false
    end
  end

  describe "property setters" do
    it "configures adapter" do
      config = Amber::Jobs::Configuration.new
      config.adapter = :redis
      config.adapter.should eq(:redis)
    end

    it "configures queues" do
      config = Amber::Jobs::Configuration.new
      config.queues = ["default", "critical", "low"]
      config.queues.should eq(["default", "critical", "low"])
      config.list_of_queues.should eq(["default", "critical", "low"])
    end

    it "configures workers count" do
      config = Amber::Jobs::Configuration.new
      config.workers = 4
      config.workers.should eq(4)
      config.number_of_workers.should eq(4)
    end

    it "configures work stealing" do
      config = Amber::Jobs::Configuration.new
      config.work_stealing_enabled = true
      config.work_stealing_enabled?.should be_true
      config.is_work_stealing_enabled?.should be_true
    end

    it "configures polling interval" do
      config = Amber::Jobs::Configuration.new
      config.polling_interval = 500.milliseconds
      config.polling_interval.should eq(500.milliseconds)
    end

    it "configures scheduler interval" do
      config = Amber::Jobs::Configuration.new
      config.scheduler_interval = 10.seconds
      config.scheduler_interval.should eq(10.seconds)
    end

    it "configures auto start" do
      config = Amber::Jobs::Configuration.new
      config.is_auto_start_enabled = true
      config.is_auto_start_enabled?.should be_true
    end
  end

  describe "#max_retained_jobs=" do
    it "keeps 250 jobs" do
      config = Amber::Jobs::Configuration.new
      config.max_retained_jobs.should eq(1_000_u16)
      config.max_retained_jobs = 250
      config.max_retained_jobs.should eq(250_u16)
    end

    context "at the boundary: 1 and 10000" do
      it "accepts both" do
        config = Amber::Jobs::Configuration.new
        config.max_retained_jobs = 1
        config.max_retained_jobs.should eq(1_u16)
        config.max_retained_jobs = 10_000
        config.max_retained_jobs.should eq(10_000_u16)
      end
    end

    context "just past the boundary: 0 and 10001" do
      it "raises ConfigurationError naming the setting and the range, and keeps the value" do
        config = Amber::Jobs::Configuration.new
        error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.max_retained_jobs must be between 1 and 10000, got 0") { config.max_retained_jobs = 0 }
        error.message.should eq("jobs.max_retained_jobs must be between 1 and 10000, got 0")
        error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.max_retained_jobs must be between 1 and 10000, got 10001") { config.max_retained_jobs = 10_001 }
        error.message.should eq("jobs.max_retained_jobs must be between 1 and 10000, got 10001")
        config.max_retained_jobs.should eq(1_000_u16)
      end
    end
  end

  describe "#polling_interval=" do
    it "keeps 250 milliseconds" do
      config = Amber::Jobs::Configuration.new
      config.polling_interval = 250.milliseconds
      config.polling_interval.should eq(250.milliseconds)
    end

    context "at the boundary: one day" do
      it "accepts the interval" do
        config = Amber::Jobs::Configuration.new
        config.polling_interval = 1.day
        config.polling_interval.should eq(1.day)
      end
    end

    context "just past the boundary: one nanosecond past one day" do
      it "raises ConfigurationError naming the setting and the limit, and keeps the interval" do
        config = Amber::Jobs::Configuration.new
        error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.polling_interval must be at most 86400 seconds (one day), got 86400.000000001") { config.polling_interval = 1.day + 1.nanosecond }
        error.message.should eq("jobs.polling_interval must be at most 86400 seconds (one day), got 86400.000000001")
        config.polling_interval.should eq(1.second)
      end
    end
  end

  describe ".unknown_adapter_refusal" do
    it "builds the refusal for a name without raising it (#1598)" do
      error = Amber::Jobs::Configuration.unknown_adapter_refusal("redis")
      error.should be_a Amber::Exceptions::ConfigurationError
      error.message.should eq "jobs.adapter \"redis\" is unknown; available: memory. Set a custom adapter in code " \
                              "with `Amber::Jobs.adapter = ...` and leave jobs.adapter out of the settings."
    end

    context "just past the boundary: a name Amber cannot build" do
      it "names the refused adapter, the known adapters and the code-side alternative (#1598)" do
        message = "jobs.adapter \"durable\" is unknown; available: memory. Set a custom adapter in code " \
                  "with `Amber::Jobs.adapter = ...` and leave jobs.adapter out of the settings."
        error = expect_raises(Amber::Exceptions::ConfigurationError, message) do
          raise Amber::Jobs::Configuration.unknown_adapter_refusal("durable")
        end
        error.message.should eq message
      end
    end

    context "at the boundary: an empty name" do
      it "shows the empty name as \"\" (#1598)" do
        error = Amber::Jobs::Configuration.unknown_adapter_refusal("")
        error.message.should eq "jobs.adapter \"\" is unknown; available: memory. Set a custom adapter in code " \
                                "with `Amber::Jobs.adapter = ...` and leave jobs.adapter out of the settings."
      end
    end
  end

  describe ".from_settings" do
    it "copies jobs.max_retained_jobs" do
      jobs_settings = Amber::Configuration::JobsConfig.from_yaml("max_retained_jobs: 42\n")
      Amber::Jobs::Configuration.from_settings(jobs_settings).max_retained_jobs.should eq(42_u16)
    end

    context "at the boundary: jobs.max_retained_jobs 1 and 10000" do
      it "copies both" do
        Amber::Jobs::Configuration.from_settings(Amber::Configuration::JobsConfig.from_yaml("max_retained_jobs: 1\n")).max_retained_jobs.should eq(1_u16)
        Amber::Jobs::Configuration.from_settings(Amber::Configuration::JobsConfig.from_yaml("max_retained_jobs: 10000\n")).max_retained_jobs.should eq(10_000_u16)
      end
    end

    context "just past the boundary: jobs.max_retained_jobs 10001" do
      it "never builds a configuration: the jobs: settings are refused as they load" do
        expect_raises(Amber::Exceptions::ConfigurationError, "jobs.max_retained_jobs must be between 1 and 10000, got 10001") do
          Amber::Jobs::Configuration.from_settings(Amber::Configuration::JobsConfig.from_yaml("max_retained_jobs: 10001\n"))
        end
      end
    end
  end

  describe "#scheduler_interval=" do
    it "keeps 250 milliseconds" do
      config = Amber::Jobs::Configuration.new
      config.scheduler_interval = 250.milliseconds
      config.scheduler_interval.should eq(250.milliseconds)
    end

    context "at the boundary: one day" do
      it "accepts the interval" do
        config = Amber::Jobs::Configuration.new
        config.scheduler_interval = 1.day
        config.scheduler_interval.should eq(1.day)
      end
    end

    context "just past the boundary: one nanosecond past one day" do
      it "raises ConfigurationError naming the setting and the limit, and keeps the interval" do
        config = Amber::Jobs::Configuration.new
        error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.scheduler_interval must be at most 86400 seconds (one day), got 86400.000000001") { config.scheduler_interval = 1.day + 1.nanosecond }
        error.message.should eq("jobs.scheduler_interval must be at most 86400 seconds (one day), got 86400.000000001")
        config.scheduler_interval.should eq(5.seconds)
      end
    end
  end
end
