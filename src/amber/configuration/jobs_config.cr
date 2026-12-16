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

    # Two sections are equal when every setting is.
    def_equals @adapter, @queues, @workers, @work_stealing, @polling_interval_seconds, @scheduler_interval_seconds, @auto_start

    def initialize
    end

    def adapter_symbol : Symbol
      case @adapter
      when "memory" then :memory
      else               :memory
      end
    end

    # Sets the seconds between queue polls. Raises
    # `Amber::Exceptions::ConfigurationError` above `MAX_INTERVAL_SECONDS`;
    # `validate!` refuses 0 and below.
    def polling_interval_seconds=(seconds : Float64) : Float64
      @polling_interval_seconds = IntervalLimit.check!("jobs.polling_interval_seconds", seconds)
    end

    # Sets the seconds between scheduler ticks. Raises
    # `Amber::Exceptions::ConfigurationError` above `MAX_INTERVAL_SECONDS`;
    # `validate!` refuses 0 and below.
    def scheduler_interval_seconds=(seconds : Float64) : Float64
      @scheduler_interval_seconds = IntervalLimit.check!("jobs.scheduler_interval_seconds", seconds)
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

      check_interval!("jobs.polling_interval_seconds", @polling_interval_seconds)
      check_interval!("jobs.scheduler_interval_seconds", @scheduler_interval_seconds)
    end

    private def check_interval!(setting : String, seconds : Float64) : Nil
      unless seconds > 0
        raise Amber::Exceptions::ConfigurationError.new(
          "#{setting} must be a positive number of seconds, got #{seconds}"
        )
      end
      IntervalLimit.check!(setting, seconds)
    end
  end
end
