require "yaml"

module Amber::Configuration
  class JobsConfig
    include YAML::Serializable

    # A `Time::Span` counts whole seconds in an Int64, so an interval is below
    # 2**63 seconds. Infinity is not.
    private INTERVAL_SECONDS_LIMIT = 2.0 ** 63

    property adapter : String = "memory"
    property queues : Array(String) = ["default"]
    property workers : Int32 = 1
    property work_stealing : Bool = false

    # Seconds between queue polls, written as an integer (`2`) or a decimal
    # (`0.5`).
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    property polling_interval_seconds : Float64 = 1.0

    # Seconds between scheduler ticks, written as an integer (`5`) or a
    # decimal (`2.5`).
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    property scheduler_interval_seconds : Float64 = 5.0

    property auto_start : Bool = false

    # The most completed jobs, and separately the most dead jobs, the memory
    # adapter keeps: 1 to `Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT`
    # (10000), 1000 by default. Older ones are forgotten (decision record
    # docs/decisions/0050-memory-adapter-keeps-the-newest-finished-jobs.md).
    @[YAML::Field(converter: Amber::Configuration::JobsConfig::RetainedJobsConverter)]
    getter max_retained_jobs : UInt16 = Amber::Jobs::MemoryQueueAdapter::DEFAULT_MAX_RETAINED_JOBS

    # Reads `max_retained_jobs` as a whole number and raises
    # `Amber::Exceptions::ConfigurationError` when it is outside 1 to
    # `Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT`.
    module RetainedJobsConverter
      def self.from_yaml(context : YAML::ParseContext, node : YAML::Nodes::Node) : UInt16
        JobsConfig.check_written_max_retained_jobs!(Int64.new(context, node))
      end

      def self.to_yaml(value : UInt16, yaml : YAML::Nodes::Builder) : Nil
        value.to_yaml(yaml)
      end
    end

    # Returns the number written for `max_retained_jobs` in the YAML or in
    # `AMBER_JOBS_MAX_RETAINED_JOBS` as a `UInt16`, or raises
    # `Amber::Exceptions::ConfigurationError` naming the setting when it is
    # below 1 or above `Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT`.
    #
    # *written* is an `Int64` because it holds the number as written, before
    # the range check: it may be negative or larger than a `UInt16`, and the
    # refusal must name it rather than fail to parse.
    def self.check_written_max_retained_jobs!(written : Int64) : UInt16
      limit = Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT
      unless 1 <= written <= limit
        raise Amber::Exceptions::ConfigurationError.new(max_retained_jobs_error(written))
      end
      written.to_u16
    end

    # Returns *count*, or raises `Amber::Exceptions::ConfigurationError`
    # naming `jobs.max_retained_jobs` when it is 0 or above
    # `Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT`.
    def self.check_max_retained_jobs!(count : UInt16) : UInt16
      unless 1 <= count <= Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT
        raise Amber::Exceptions::ConfigurationError.new(max_retained_jobs_error(count))
      end
      count
    end

    private def self.max_retained_jobs_error(written : Int64 | UInt16) : String
      "jobs.max_retained_jobs must be between 1 and #{Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT}, got #{written}"
    end

    # Two sections are equal when every setting is.
    def_equals @adapter, @queues, @workers, @work_stealing, @polling_interval_seconds, @scheduler_interval_seconds, @auto_start, @max_retained_jobs

    def initialize
    end

    # Sets `max_retained_jobs`. Raises `Amber::Exceptions::ConfigurationError`
    # below 1 or above `Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT`.
    def max_retained_jobs=(count : UInt16) : UInt16
      @max_retained_jobs = self.class.check_max_retained_jobs!(count)
    end

    def adapter_symbol : Symbol
      case @adapter
      when "memory" then :memory
      else               :memory
      end
    end

    def polling_interval : Time::Span
      @polling_interval_seconds.seconds
    end

    def scheduler_interval : Time::Span
      @scheduler_interval_seconds.seconds
    end

    def validate! : Nil
      unless @workers >= 1
        raise Amber::Exceptions::ConfigurationError.new(
          "jobs.workers must be at least 1, got #{@workers}"
        )
      end

      unless 0 < @polling_interval_seconds < INTERVAL_SECONDS_LIMIT
        raise Amber::Exceptions::ConfigurationError.new(
          "jobs.polling_interval_seconds must be a positive number of seconds that fits a Time::Span, got #{@polling_interval_seconds}"
        )
      end

      unless 0 < @scheduler_interval_seconds < INTERVAL_SECONDS_LIMIT
        raise Amber::Exceptions::ConfigurationError.new(
          "jobs.scheduler_interval_seconds must be a positive number of seconds that fits a Time::Span, got #{@scheduler_interval_seconds}"
        )
      end
    end
  end
end
