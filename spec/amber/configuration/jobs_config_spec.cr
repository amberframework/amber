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

      context "at the boundary: every name the refusal advertises (#1598)" do
        it "returns a symbol for each name in LIST_OF_SETTINGS_ADAPTER_NAMES" do
          Amber::Jobs::Configuration::LIST_OF_SETTINGS_ADAPTER_NAMES.each do |name|
            config = JobsConfig.new
            config.adapter = name
            config.adapter_symbol.should be_a Symbol
          end
        end
      end

      context "just past the boundary: a name Amber cannot build (#1598)" do
        ["durable", "Memory", "memory ", ""].each do |name|
          it "refuses #{name.inspect} naming the known adapters instead of running on memory" do
            config = JobsConfig.new
            config.adapter = name
            message = "jobs.adapter #{name.inspect} is unknown; available: memory. Set a custom adapter in code " \
                      "with `Amber::Jobs.adapter = ...` and leave jobs.adapter out of the settings."
            error = expect_raises(Amber::Exceptions::ConfigurationError, message) { config.adapter_symbol }
            error.message.should eq message
          end
        end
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

    describe "#max_retained_jobs=" do
      it "keeps 250 jobs" do
        config = JobsConfig.new
        config.max_retained_jobs.should eq 1_000_u16
        config.max_retained_jobs = 250
        config.max_retained_jobs.should eq 250_u16
      end

      context "at the boundary: 1 and 10000" do
        it "accepts both" do
          config = JobsConfig.new
          config.max_retained_jobs = 1
          config.max_retained_jobs.should eq 1_u16
          config.max_retained_jobs = 10_000
          config.max_retained_jobs.should eq 10_000_u16
        end
      end

      context "just past the boundary: 0 and 10001" do
        it "raises ConfigurationError naming the setting and the range, and keeps the value" do
          config = JobsConfig.new
          error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.max_retained_jobs must be between 1 and 10000, got 0") { config.max_retained_jobs = 0 }
          error.message.should eq "jobs.max_retained_jobs must be between 1 and 10000, got 0"
          error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.max_retained_jobs must be between 1 and 10000, got 10001") { config.max_retained_jobs = 10_001 }
          error.message.should eq "jobs.max_retained_jobs must be between 1 and 10000, got 10001"
          config.max_retained_jobs.should eq 1_000_u16
        end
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

    describe "max_retained_jobs from the YAML" do
      it "reads 250" do
        JobsConfig.from_yaml("max_retained_jobs: 250\n").max_retained_jobs.should eq 250_u16
      end

      context "at the boundary: 1 and 10000" do
        it "reads both" do
          JobsConfig.from_yaml("max_retained_jobs: 1\n").max_retained_jobs.should eq 1_u16
          JobsConfig.from_yaml("max_retained_jobs: 10000\n").max_retained_jobs.should eq 10_000_u16
        end
      end

      context "just past the boundary: 0 and 10001, and -1 and 70000, which no UInt16 holds" do
        it "raises ConfigurationError naming the setting and the range" do
          ["0", "10001", "-1", "70000"].each do |value|
            expect_raises(Amber::Exceptions::ConfigurationError, "jobs.max_retained_jobs must be between 1 and 10000, got #{value}") do
              JobsConfig.from_yaml("max_retained_jobs: #{value}\n")
            end
          end
        end
      end
    end

    describe ".check_written_max_retained_jobs!" do
      it "returns 250 as a UInt16" do
        JobsConfig.check_written_max_retained_jobs!(250).should eq 250_u16
      end

      context "at the boundary: 1 and 10000" do
        it "returns both" do
          JobsConfig.check_written_max_retained_jobs!(1).should eq 1_u16
          JobsConfig.check_written_max_retained_jobs!(10_000).should eq 10_000_u16
        end
      end

      context "just past the boundary: 0 and 10001, and numbers no UInt16 holds" do
        it "raises ConfigurationError naming the setting, the range and the number as written" do
          [0_i64, 10_001_i64, -1_i64, 70_000_i64].each do |written|
            expect_raises(Amber::Exceptions::ConfigurationError, "jobs.max_retained_jobs must be between 1 and 10000, got #{written}") do
              JobsConfig.check_written_max_retained_jobs!(written)
            end
          end
        end
      end
    end

    describe ".check_max_retained_jobs!" do
      it "returns 250 as a UInt16" do
        JobsConfig.check_max_retained_jobs!(250).should eq 250_u16
      end

      context "at the boundary: 1 and 10000" do
        it "returns both" do
          JobsConfig.check_max_retained_jobs!(1).should eq 1_u16
          JobsConfig.check_max_retained_jobs!(Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT).should eq 10_000_u16
        end
      end

      context "just past the boundary: 0 and 10001" do
        it "raises ConfigurationError naming the setting and the range" do
          expect_raises(Amber::Exceptions::ConfigurationError, "jobs.max_retained_jobs must be between 1 and 10000, got 0") do
            JobsConfig.check_max_retained_jobs!(0)
          end
          expect_raises(Amber::Exceptions::ConfigurationError, "jobs.max_retained_jobs must be between 1 and 10000, got 10001") do
            JobsConfig.check_max_retained_jobs!(10_001)
          end
        end
      end
    end

    describe JobsConfig::RetainedJobsConverter do
      describe ".to_yaml" do
        it "writes max_retained_jobs as a number that reads back the same" do
          config = JobsConfig.new
          config.max_retained_jobs = 250
          yaml = config.to_yaml
          yaml.should contain "max_retained_jobs: 250"
          JobsConfig.from_yaml(yaml).max_retained_jobs.should eq 250_u16
        end

        context "at the boundary: 10000" do
          it "writes 10000, which reads back" do
            config = JobsConfig.new
            config.max_retained_jobs = 10_000
            JobsConfig.from_yaml(config.to_yaml).max_retained_jobs.should eq 10_000_u16
          end
        end

        context "just past the boundary: 10001 written by hand" do
          it "does not read back" do
            yaml = JobsConfig.new.to_yaml.sub("max_retained_jobs: 1000", "max_retained_jobs: 10001")
            expect_raises(Amber::Exceptions::ConfigurationError, "jobs.max_retained_jobs must be between 1 and 10000, got 10001") do
              JobsConfig.from_yaml(yaml)
            end
          end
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

      it "raises on a negative polling interval from the YAML" do
        error = expect_raises(Amber::Exceptions::ConfigurationError) do
          JobsConfig.from_yaml("polling_interval_seconds: -1\n").validate!
        end
        error.message.should eq "jobs.polling_interval_seconds must be a positive number of seconds, got -1.0"
      end

      it "raises ConfigurationError naming the one-day limit for infinity, 1e300 and 2**63 seconds from the YAML" do
        {"inf" => "Infinity", "1e300" => "1.0e+300", "9223372036854775808" => "9.223372036854776e+18"}.each do |written, read|
          ["polling_interval_seconds", "scheduler_interval_seconds"].each do |setting|
            error = expect_raises(Amber::Exceptions::ConfigurationError) do
              Amber::Jobs::Configuration.from_settings(JobsConfig.from_yaml("#{setting}: #{written}\n"))
            end
            error.message.should eq "jobs.#{setting} must be at most 86400 seconds (one day), got #{read}"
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

      it "raises on a zero scheduler interval set in code" do
        config = JobsConfig.new
        error = expect_raises(Amber::Exceptions::ConfigurationError) { config.scheduler_interval_seconds = 0.0 }
        error.message.should eq "jobs.scheduler_interval_seconds must be a positive number of seconds, got 0.0"
        config.scheduler_interval_seconds.should eq 5.0
      end
    end
  end
end
