require "yaml"

module Amber::Configuration
  class JobsConfig
    include YAML::Serializable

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

      unless @polling_interval_seconds > 0
        raise Amber::Exceptions::ConfigurationError.new(
          "jobs.polling_interval_seconds must be positive, got #{@polling_interval_seconds}"
        )
      end

      unless @scheduler_interval_seconds > 0
        raise Amber::Exceptions::ConfigurationError.new(
          "jobs.scheduler_interval_seconds must be positive, got #{@scheduler_interval_seconds}"
        )
      end
    end
  end
end
