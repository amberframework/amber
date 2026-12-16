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

    describe "#polling_interval_seconds=" do
      it "keeps 2.5 seconds" do
        config = JobsConfig.new
        config.polling_interval_seconds = 2.5
        config.polling_interval_seconds.should eq 2.5
      end

      context "at the boundary: one day" do
        it "accepts 86400 seconds" do
          config = JobsConfig.new
          config.polling_interval_seconds = 86_400.0
          config.validate!
          config.polling_interval_seconds.should eq 86_400.0
        end
      end

      context "just past the boundary: one step past one day" do
        it "raises ConfigurationError naming the setting and the limit, and keeps the value" do
          config = JobsConfig.new
          error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.polling_interval_seconds must be at most 86400 seconds (one day), got 86400.00000000001") { config.polling_interval_seconds = 86_400.0.next_float }
          error.message.should eq "jobs.polling_interval_seconds must be at most 86400 seconds (one day), got 86400.00000000001"
          config.polling_interval_seconds.should eq 1.0
        end
      end
    end

    describe "#scheduler_interval_seconds=" do
      it "keeps 2.5 seconds" do
        config = JobsConfig.new
        config.scheduler_interval_seconds = 2.5
        config.scheduler_interval_seconds.should eq 2.5
      end

      context "at the boundary: one day" do
        it "accepts 86400 seconds" do
          config = JobsConfig.new
          config.scheduler_interval_seconds = 86_400.0
          config.validate!
          config.scheduler_interval_seconds.should eq 86_400.0
        end
      end

      context "just past the boundary: one step past one day" do
        it "raises ConfigurationError naming the setting and the limit, and keeps the value" do
          config = JobsConfig.new
          error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.scheduler_interval_seconds must be at most 86400 seconds (one day), got 86400.00000000001") { config.scheduler_interval_seconds = 86_400.0.next_float }
          error.message.should eq "jobs.scheduler_interval_seconds must be at most 86400 seconds (one day), got 86400.00000000001"
          config.scheduler_interval_seconds.should eq 5.0
        end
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

      context "at the boundary: one day" do
        it "accepts 86400 seconds for each interval from the YAML" do
          ["polling_interval_seconds", "scheduler_interval_seconds"].each do |setting|
            from_yaml = JobsConfig.from_yaml("#{setting}: 86400\n")
            from_yaml.validate!
            configuration = Amber::Jobs::Configuration.from_settings(from_yaml)
            interval = setting == "polling_interval_seconds" ? configuration.polling_interval : configuration.scheduler_interval
            interval.should eq 1.day
          end
        end
      end

      context "just past the boundary: one step past one day" do
        it "raises ConfigurationError naming the setting and the limit for each interval from the YAML" do
          ["polling_interval_seconds", "scheduler_interval_seconds"].each do |setting|
            error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.#{setting} must be at most 86400 seconds (one day), got 86400.00000000001") do
              Amber::Jobs::Configuration.from_settings(JobsConfig.from_yaml("#{setting}: 86400.00000000001\n"))
            end
            error.message.should eq "jobs.#{setting} must be at most 86400 seconds (one day), got 86400.00000000001"
          end
        end
      end

      it "refuses 0 with the positive-seconds message, as before the one-day limit" do
        ["polling_interval_seconds", "scheduler_interval_seconds"].each do |setting|
          error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.#{setting} must be a positive number of seconds, got 0.0") do
            JobsConfig.from_yaml("#{setting}: 0\n").validate!
          end
          error.message.should eq "jobs.#{setting} must be a positive number of seconds, got 0.0"
        end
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
