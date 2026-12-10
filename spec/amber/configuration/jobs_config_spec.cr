require "../../spec_helper"

module Amber::Configuration
  describe JobsConfig do
    describe "defaults" do
      it "has sensible default values" do
        config = JobsConfig.new
        config.adapter.should eq "memory"
        config.queues.should eq ["default"]
        config.workers.should eq 1
        config.work_stealing.should be_false
        config.polling_interval_seconds.should eq 1.0
        config.scheduler_interval_seconds.should eq 5.0
        config.auto_start.should be_false
      end
    end

    describe "YAML deserialization" do
      it "deserializes from YAML" do
        yaml = <<-YAML
        adapter: "memory"
        queues:
          - default
          - critical
          - low
        workers: 4
        work_stealing: true
        polling_interval_seconds: 0.5
        scheduler_interval_seconds: 10.0
        auto_start: true
        YAML

        config = JobsConfig.from_yaml(yaml)
        config.adapter.should eq "memory"
        config.queues.should eq ["default", "critical", "low"]
        config.workers.should eq 4
        config.work_stealing.should be_true
        config.polling_interval_seconds.should eq 0.5
        config.scheduler_interval_seconds.should eq 10.0
        config.auto_start.should be_true
      end

      it "reads seconds written as an alias of another interval" do
        config = JobsConfig.from_yaml("polling_interval_seconds: &interval 0.5\nscheduler_interval_seconds: *interval\n")
        config.polling_interval_seconds.should eq 0.5
        config.scheduler_interval_seconds.should eq 0.5

        config = JobsConfig.from_yaml("polling_interval_seconds: &interval 2\nscheduler_interval_seconds: *interval\n")
        config.scheduler_interval_seconds.should eq 2.0
      end

      it "reads seconds written with digit separators" do
        config = JobsConfig.from_yaml("polling_interval_seconds: 1_000.5\nscheduler_interval_seconds: 1_000\n")
        config.polling_interval_seconds.should eq 1000.5
        config.scheduler_interval_seconds.should eq 1000.0
      end

      it "refuses seconds that are not a number" do
        ["soon", "5s", "1_x", "[1]"].each do |value|
          expect_raises(YAML::ParseException, /number of seconds/) do
            JobsConfig.from_yaml("queues: [default]\npolling_interval_seconds: #{value}\n")
          end
        end
      end
    end

    describe "#adapter_symbol" do
      it "returns :memory for memory adapter" do
        config = JobsConfig.new
        config.adapter = "memory"
        config.adapter_symbol.should eq :memory
      end
    end

    describe "#polling_interval" do
      it "returns Time::Span from seconds" do
        config = JobsConfig.new
        config.polling_interval_seconds = 2.5
        config.polling_interval.should eq 2.5.seconds
      end
    end

    describe "#scheduler_interval" do
      it "returns Time::Span from seconds" do
        config = JobsConfig.new
        config.scheduler_interval_seconds = 10.0
        config.scheduler_interval.should eq 10.seconds
      end
    end

    describe "#validate!" do
      it "passes for valid config" do
        config = JobsConfig.new
        config.validate! # should not raise
      end

      it "raises on zero workers" do
        config = JobsConfig.new
        config.workers = 0
        expect_raises(Amber::Exceptions::ConfigurationError, /jobs\.workers/) do
          config.validate!
        end
      end

      it "raises on negative polling interval" do
        config = JobsConfig.new
        config.polling_interval_seconds = -1.0
        expect_raises(Amber::Exceptions::ConfigurationError, /polling_interval/) do
          config.validate!
        end
      end

      it "raises on an interval too long for a Time::Span, infinity included" do
        ["inf", "1e300", "9223372036854775808"].each do |seconds|
          expect_raises(Amber::Exceptions::ConfigurationError, /jobs\.polling_interval_seconds/) do
            Amber::Jobs::Configuration.from_settings(JobsConfig.from_yaml("polling_interval_seconds: #{seconds}\n"))
          end
          expect_raises(Amber::Exceptions::ConfigurationError, /jobs\.scheduler_interval_seconds/) do
            Amber::Jobs::Configuration.from_settings(JobsConfig.from_yaml("scheduler_interval_seconds: #{seconds}\n"))
          end
        end
      end

      it "accepts the longest interval a Time::Span holds" do
        longest = (2.0 ** 63).prev_float
        config = JobsConfig.new
        config.polling_interval_seconds = longest
        config.scheduler_interval_seconds = longest
        Amber::Jobs::Configuration.from_settings(config).polling_interval.total_seconds.should eq longest
      end

      it "raises on zero scheduler interval" do
        config = JobsConfig.new
        config.scheduler_interval_seconds = 0.0
        expect_raises(Amber::Exceptions::ConfigurationError, /scheduler_interval/) do
          config.validate!
        end
      end
    end
  end
end
