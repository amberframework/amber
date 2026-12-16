require "../exceptions/configuration_error"

module Amber::Configuration
  # The longest interval or timeout, in seconds, that a setting takes: one
  # day.
  #
  # Every such setting ends up added to `Time.instant` or handed to `sleep`,
  # and a span near 2**63 seconds overflows that arithmetic with
  # `OverflowError`, far from where the setting was read. A day is far below
  # the overflow and longer than any interval or timeout a server needs
  # (docs/decisions/0048-intervals-and-timeouts-in-seconds-stop-at-one-day.md).
  MAX_INTERVAL_SECONDS = 86_400.0

  # Checks a setting in seconds against `MAX_INTERVAL_SECONDS`.
  module IntervalLimit
    # Returns the error for *seconds* above `MAX_INTERVAL_SECONDS` (or NaN)
    # in the setting named *setting*, or nil when it is within the limit.
    # Values at or below 0 are each setting's own check.
    def self.error_for(setting : String, seconds : Float64) : String?
      return nil if seconds <= MAX_INTERVAL_SECONDS

      "#{setting} must be at most #{MAX_INTERVAL_SECONDS.to_i} seconds (one day), got #{seconds}"
    end

    # Raises `Amber::Exceptions::ConfigurationError` with `error_for`'s
    # message when *seconds* is above `MAX_INTERVAL_SECONDS`, and returns
    # *seconds* otherwise.
    def self.check!(setting : String, seconds : Float64) : Float64
      if message = error_for(setting, seconds)
        raise Amber::Exceptions::ConfigurationError.new(message)
      end
      seconds
    end
  end
end
