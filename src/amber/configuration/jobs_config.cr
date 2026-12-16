require "yaml"
require "./interval_limit"

module Amber::Configuration
  class JobsConfig
    include YAML::Serializable

    property adapter : String = "memory"
    property queues : Array(String) = ["default"]
    property workers : Int32 = 1
    property work_stealing : Bool = false

    # Seconds between queue polls, written as an integer (`2`) or a decimal
    # (`0.5`), at most `MAX_INTERVAL_SECONDS` (one day).
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    getter polling_interval_seconds : Float64 = 1.0

    # Seconds between scheduler ticks, written as an integer (`5`) or a
    # decimal (`2.5`), at most `MAX_INTERVAL_SECONDS` (one day).
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    getter scheduler_interval_seconds : Float64 = 5.0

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
        raise Amber::Exceptions::ConfigurationError.new(
          "jobs.max_retained_jobs must be between 1 and #{limit}, got #{written}"
        )
      end
      written.to_u16
    end

    # Returns *count*, or raises `Amber::Exceptions::ConfigurationError`
    # naming `jobs.max_retained_jobs` when it is 0 or above
    # `Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT`.
    def self.check_max_retained_jobs!(count : UInt16) : UInt16
      check_written_max_retained_jobs!(count.to_i64)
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

    # Returns the adapter symbol for the `adapter` setting: `:memory` for
    # `"memory"`. Raises `Amber::Exceptions::ConfigurationError` naming the
    # known adapters for any other name, so a misspelled or custom name never
    # runs on memory. Each name in
    # `Amber::Jobs::Configuration::LIST_OF_SETTINGS_ADAPTER_NAMES` needs a
    # branch here; a spec checks that every listed name returns a symbol.
    def adapter_symbol : Symbol
      return :memory if @adapter == "memory"
      raise Amber::Jobs::Configuration.unknown_adapter_refusal(@adapter)
    end

    # Sets the seconds between queue polls. Raises
    # `Amber::Exceptions::ConfigurationError` at 0 or below and above
    # `MAX_INTERVAL_SECONDS`, with the message `validate!` gives.
    def polling_interval_seconds=(seconds : Float64) : Float64
      @polling_interval_seconds = IntervalLimit.check_positive!("jobs.polling_interval_seconds", seconds)
    end

    # Sets the seconds between scheduler ticks. Raises
    # `Amber::Exceptions::ConfigurationError` at 0 or below and above
    # `MAX_INTERVAL_SECONDS`, with the message `validate!` gives.
    def scheduler_interval_seconds=(seconds : Float64) : Float64
      @scheduler_interval_seconds = IntervalLimit.check_positive!("jobs.scheduler_interval_seconds", seconds)
    end

    def polling_interval : Time::Span
      @polling_interval_seconds.seconds
    end

    def scheduler_interval : Time::Span
      @scheduler_interval_seconds.seconds
    end

    # Raises `Amber::Exceptions::ConfigurationError` listing every `jobs`
    # setting it refuses, so one boot reports them all; a single refusal
    # keeps its own message.
    def validate! : Nil
      list_of_refusals = [] of Amber::Exceptions::ConfigurationError

      unless @workers >= 1
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "jobs.workers must be at least 1, got #{@workers}"
        )
      end

      Amber::Exceptions::ConfigurationError.collect(list_of_refusals) do
        check_interval!("jobs.polling_interval_seconds", @polling_interval_seconds)
      end
      Amber::Exceptions::ConfigurationError.collect(list_of_refusals) do
        check_interval!("jobs.scheduler_interval_seconds", @scheduler_interval_seconds)
      end

      Amber::Exceptions::ConfigurationError.raise_collected(list_of_refusals)
    end

    # The YAML loader sets the intervals without the setters, so `validate!`
    # checks them with the setters' check.
    private def check_interval!(setting : String, seconds : Float64) : Nil
      IntervalLimit.check_positive!(setting, seconds)
    end
  end
end
