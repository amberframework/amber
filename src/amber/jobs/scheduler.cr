module Amber::Jobs
  # Handles periodic promotion of scheduled and delayed jobs.
  #
  # The Scheduler runs in a background fiber and periodically checks the queue
  # adapter for scheduled jobs that are ready to execute. This is primarily
  # useful for adapters that separate scheduled jobs from the immediate queue
  # (like the MemoryQueueAdapter).
  #
  # Each tick calls the adapter's `QueueAdapter#promote_due_jobs`, so due jobs
  # reach their queues even when no worker is calling `dequeue`.
  #
  # ## Usage
  #
  # ```
  # scheduler = Amber::Jobs::Scheduler.new(
  #   adapter: adapter,
  #   interval: 5.seconds
  # )
  # scheduler.start
  # ```
  class Scheduler
    Log = ::Log.for(self)

    getter adapter : QueueAdapter
    getter interval : Time::Span
    getter? is_running : Bool = false
    # Holds one wakeup from `stop` for the fiber waiting between ticks.
    @stop_signal = Channel(Nil).new(1)

    # Raises `Amber::Exceptions::ConfigurationError` when *interval* is zero
    # or below (the scheduler would tick without pausing) or above one day
    # (`Amber::Configuration::MAX_INTERVAL_SECONDS`), with the message
    # `Configuration#scheduler_interval=` gives.
    def initialize(@adapter : QueueAdapter, @interval : Time::Span = 5.seconds)
      Amber::Configuration::IntervalLimit.check_positive!("jobs.scheduler_interval", @interval.total_seconds)
    end

    # Starts the scheduler in a background fiber.
    #
    # The scheduler will periodically promote due scheduled jobs into their
    # queues. This is a no-op if the scheduler is already running.
    def start : Nil
      return if @is_running
      @is_running = true

      spawn do
        Log.info { "Job scheduler started with #{@interval} interval" }

        while @is_running
          begin
            tick
          rescue ex
            Log.error(exception: ex) { "Error in job scheduler tick" }
          end
          wait_for_next_tick
        end

        Log.info { "Job scheduler stopped (interval #{@interval})" }
      end
    end

    # Stops the scheduler.
    #
    # A scheduler waiting for its next tick stops at once rather than at the
    # end of the wait, which can be as long as a day.
    def stop : Nil
      @is_running = false
      select
      when @stop_signal.send(nil)
      else
      end
    end

    # Waits `interval`, or until `stop` ends the wait.
    private def wait_for_next_tick : Nil
      select
      when @stop_signal.receive
      when timeout(@interval)
      end
    end

    # Performs a single scheduler tick.
    #
    # This is exposed as a public method primarily for testing purposes, allowing
    # specs to trigger scheduler behavior without running in a fiber.
    def tick : Nil
      @adapter.promote_due_jobs
    end
  end
end
