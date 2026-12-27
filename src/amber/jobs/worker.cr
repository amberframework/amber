require "./queue_adapter"
require "./job_envelope"

module Amber::Jobs
  # Raised by `Worker#process_next_job` when a failed job's retry was refused
  # by the adapter and recording the job dead failed too, so the adapter has
  # neither a retry nor a dead record of it. Its message names the job and
  # both errors; its `cause` is the error from recording the job dead. The
  # worker's loop logs its message as an error and goes on to the next job.
  class JobLostError < Exception
  end

  # Executes background jobs by polling the queue adapter.
  #
  # A Worker runs in a background fiber, repeatedly checking configured queues
  # for available jobs. When a job is found, it deserializes and executes it,
  # handling retries and dead job marking on failure.
  #
  # ## Usage
  #
  # ```
  # worker = Amber::Jobs::Worker.new(
  #   adapter: Amber::Jobs.adapter,
  #   list_of_queues: ["default", "critical"],
  #   polling_interval: 1.second
  # )
  # worker.start
  # ```
  #
  # ## Work Stealing
  #
  # When `idle_only` is set to true, the worker will only process jobs when
  # there are no pending HTTP requests. This allows idle web server instances
  # to contribute to job processing without impacting request latency.
  class Worker
    Log = ::Log.for(self)

    getter adapter : QueueAdapter
    getter list_of_queues : Array(String)
    getter polling_interval : Time::Span
    getter? idle_only : Bool = false
    getter jobs_processed : Int64 = 0_i64
    # :nodoc: The five lifecycle states of one `Worker` across `start`, `stop` and a
    # run ending.
    enum RunPhase : UInt8
      Stopped
      Running
      Leaving
      RestartedWhileLeaving
      StoppedBeforeNextRunBegan
    end

    # :nodoc: One event that moves a `Worker` between lifecycle states.
    enum RunEvent : UInt8
      Start
      Stop
      RunEnded
      EarlierRunEnded
    end

    # :nodoc: The action `Worker` takes for one lifecycle transition.
    enum RunAction : UInt8
      NoOp
      StartRun
      StopLatestRun
      FinishRun
    end

    # :nodoc: Outcome of one `Worker.lifecycle_step`: the next phase, the action to
    # take, and whether a new run must wait for the previous run to end before
    # polling.
    struct RunTransition
      getter next_phase : RunPhase
      getter action : RunAction
      getter? waits_for_previous : Bool

      def initialize(
        @next_phase : RunPhase,
        @action : RunAction,
        @waits_for_previous : Bool = false,
      )
      end
    end

    # :nodoc: Single declaration of a `Worker`'s start, stop and restart state rules.
    # `Worker` executes these transitions at runtime, and the restart spec
    # walks the reachable state space through this same declaration.
    #
    # Returns true in every phase between `start` and `stop`.
    def self.lifecycle_running?(phase : RunPhase) : Bool
      phase.running? || phase.restarted_while_leaving?
    end

    # :nodoc: Returns the next phase and action when *event* arrives in *phase*.
    def self.lifecycle_step(phase : RunPhase, event : RunEvent) : RunTransition
      case phase
      in .stopped?
        case event
        in .start?
          RunTransition.new(RunPhase::Running, RunAction::StartRun, waits_for_previous: false)
        in .stop?, .run_ended?, .earlier_run_ended?
          RunTransition.new(RunPhase::Stopped, RunAction::NoOp)
        end
      in .running?
        case event
        in .start?, .earlier_run_ended?
          RunTransition.new(RunPhase::Running, RunAction::NoOp)
        in .stop?
          RunTransition.new(RunPhase::Leaving, RunAction::StopLatestRun)
        in .run_ended?
          RunTransition.new(RunPhase::Stopped, RunAction::FinishRun)
        end
      in .leaving?
        case event
        in .start?
          RunTransition.new(RunPhase::RestartedWhileLeaving, RunAction::StartRun, waits_for_previous: true)
        in .stop?, .earlier_run_ended?
          RunTransition.new(RunPhase::Leaving, RunAction::NoOp)
        in .run_ended?
          RunTransition.new(RunPhase::Stopped, RunAction::FinishRun)
        end
      in .restarted_while_leaving?
        case event
        in .start?
          RunTransition.new(RunPhase::RestartedWhileLeaving, RunAction::NoOp)
        in .stop?
          RunTransition.new(RunPhase::StoppedBeforeNextRunBegan, RunAction::StopLatestRun)
        in .run_ended?
          RunTransition.new(RunPhase::Running, RunAction::FinishRun)
        in .earlier_run_ended?
          RunTransition.new(RunPhase::RestartedWhileLeaving, RunAction::FinishRun)
        end
      in .stopped_before_next_run_began?
        case event
        in .start?
          RunTransition.new(RunPhase::RestartedWhileLeaving, RunAction::StartRun, waits_for_previous: true)
        in .stop?
          RunTransition.new(RunPhase::StoppedBeforeNextRunBegan, RunAction::NoOp)
        in .run_ended?
          RunTransition.new(RunPhase::Leaving, RunAction::FinishRun)
        in .earlier_run_ended?
          RunTransition.new(RunPhase::StoppedBeforeNextRunBegan, RunAction::FinishRun)
        end
      end
    end

    # The current lifecycle phase, guarded by `@run_mutex`.
    @phase : RunPhase = RunPhase::Stopped
    # The front run of the live chain (currently polling or leaving), nil when stopped.
    @active_run : Run?
    # The run the last `start` began, nil when no run is live.
    @latest_run : Run?
    # Guards `@phase`, `@active_run`, `@latest_run`, and `Run#next_run`:
    # `start`, `stop`, `is_running?` and run exit may run on different threads.
    @run_mutex = Mutex.new

    # One run of the worker, from a `start` to the end of its loop. Each run
    # has its own two channels, so a `stop` and the end of a loop reach only
    # the run they belong to. Nothing is sent on them: closing one is the
    # signal, and it stays readable for a fiber that looks later.
    private class Run
      property next_run : Run? = nil
      @stop_signal = Channel(Nil).new
      @end_signal = Channel(Nil).new

      # Asks the run's loop to end, and ends its wait between polls.
      def stop : Nil
        @stop_signal.close
      end

      # Returns true once `stop` was called.
      def stopped? : Bool
        @stop_signal.closed?
      end

      # Waits *polling_interval*, or until `stop` ends the wait.
      def wait_for_next_poll(polling_interval : Time::Span) : Nil
        select
        when @stop_signal.receive?
        when timeout(polling_interval)
        end
      end

      # Tells the next run that this one has ended.
      def mark_as_ended : Nil
        @end_signal.close
      end

      # Waits until the run has ended.
      def wait_until_ended : Nil
        @end_signal.receive?
      end
    end

    # Tracks pending HTTP request count for work-stealing mode.
    # This is incremented/decremented by the HTTP server middleware.
    class_property pending_request_count : Int64 = 0_i64
    class_property pending_request_mutex : Mutex = Mutex.new

    # Records one active HTTP request for idle-only workers. WebSocket
    # connections are intentionally excluded after their HTTP upgrade so a
    # long-lived socket does not make the server look permanently busy.
    def self.begin_request : Nil
      @@pending_request_mutex.synchronize do
        @@pending_request_count += 1
      end
    end

    # Releases one active HTTP request and guards against a negative counter
    # if an application handler exits through an exception.
    def self.end_request : Nil
      @@pending_request_mutex.synchronize do
        @@pending_request_count = Math.max(0_i64, @@pending_request_count - 1)
      end
    end

    def self.server_idle? : Bool
      @@pending_request_mutex.synchronize do
        @@pending_request_count == 0
      end
    end

    # Raises `Amber::Exceptions::ConfigurationError` when *polling_interval*
    # is zero or below (the worker would poll without pausing) or above one
    # day (`Amber::Configuration::MAX_INTERVAL_SECONDS`), with the message
    # `Configuration#polling_interval=` gives.
    def initialize(
      @adapter : QueueAdapter,
      @list_of_queues : Array(String) = ["default"],
      @polling_interval : Time::Span = 1.second,
      @idle_only : Bool = false,
    )
      Amber::Configuration::IntervalLimit.check_positive!("jobs.polling_interval", @polling_interval.total_seconds)
    end

    # Starts the worker in a background fiber.
    #
    # The worker polls all configured queues in order and runs ready jobs
    # back to back: it waits `polling_interval` only after a poll that ran
    # no job, which includes a poll that raised (an adapter error, or a
    # `JobLostError` when a failed job could be neither retried nor recorded
    # dead). Between two jobs it yields, so other fibers run. This is a
    # no-op if the worker is already running.
    #
    # A stopped worker can be started again. When it still finishes a job
    # from before the `stop`, `start` returns at once and polling begins when
    # that job is done, so one loop polls at any time.
    def start : Nil
      @run_mutex.synchronize do
        transition = Worker.lifecycle_step(@phase, RunEvent::Start)
        @phase = transition.next_phase
        return unless transition.action.start_run?

        previous_run = transition.waits_for_previous? ? @latest_run : nil
        run = Run.new
        if latest_run = @latest_run
          latest_run.next_run = run
        else
          @active_run = run
        end
        @latest_run = run
        spawn_run(run, previous_run)
      end
    end

    # Starts one polling fiber with the two runs selected under the lock.
    # Even a run stopped before its first poll waits for its predecessor:
    # the next run waits only for this one.
    private def spawn_run(run : Run, previous_run : Run?) : Nil
      spawn do
        previous_run.wait_until_ended if previous_run
        Log.info { "Job worker started for queues: #{@list_of_queues.join(", ")}" }

        until run.stopped?
          has_run_a_job = false
          begin
            has_run_a_job = process_next_job
          rescue lost : JobLostError
            Log.error(exception: lost) { lost.message.to_s }
          rescue ex
            Log.error(exception: ex) { "Unexpected error in job worker loop" }
          end
          if has_run_a_job
            Fiber.yield
          else
            run.wait_for_next_poll(@polling_interval)
          end
        end

        Log.info { "Job worker stopped (queues: #{@list_of_queues.join(", ")})" }
      ensure
        # Even a failing log backend must release the next run.
        finish_run(run)
      end
    end

    # Advances the lifecycle phase and releases the next run when *run* exits.
    private def finish_run(run : Run) : Nil
      @run_mutex.synchronize do
        next_run = run.next_run
        run.next_run = nil
        if @active_run.same?(run)
          @active_run = next_run
          @latest_run = nil if next_run.nil?
        end
        has_more_waiting = !next_run.nil? && !next_run.next_run.nil?
        event = has_more_waiting ? RunEvent::EarlierRunEnded : RunEvent::RunEnded
        transition = Worker.lifecycle_step(@phase, event)
        @phase = transition.next_phase
        run.mark_as_ended
      end
    end

    # Stops the worker.
    #
    # The worker finishes its current job (if any) and stops; a worker
    # waiting for its next poll stops at once rather than at the end of the
    # wait, which can be as long as a day. This returns without waiting for
    # the current job. It is a no-op if the worker is not running.
    def stop : Nil
      @run_mutex.synchronize do
        transition = Worker.lifecycle_step(@phase, RunEvent::Stop)
        @phase = transition.next_phase
        return unless transition.action.stop_latest_run?

        if latest_run = @latest_run
          latest_run.stop
        end
      end
    end

    # Returns true from `start` until `stop`. After `stop` it is false even
    # while the worker finishes its current job.
    def is_running? : Bool
      @run_mutex.synchronize do
        Worker.lifecycle_running?(@phase)
      end
    end

    # Attempts to dequeue and execute a single job from the configured queues.
    #
    # This method is exposed publicly for testing purposes.
    def process_next_job : Bool
      return false if @idle_only && !is_server_idle?

      @list_of_queues.each do |queue_name|
        if envelope = @adapter.dequeue(queue_name)
          execute(envelope)
          return true
        end
      end

      false
    end

    # Executes a single job envelope.
    #
    # Deserializes the job, runs it, and handles success/failure/retry logic.
    private def execute(envelope : JobEnvelope) : Nil
      envelope.mark_as_running

      begin
        job = Amber::Jobs.deserialize(envelope.job_class, envelope.payload)

        unless job
          error_message = "Unable to deserialize job class: #{envelope.job_class}"
          Log.error { error_message }
          envelope.mark_as_dead(error_message)
          @adapter.record_dead_job(envelope, error_message)
          return
        end

        job.perform
        envelope.mark_as_completed
        @adapter.record_completed_job(envelope)
        @jobs_processed += 1

        Log.debug { "Job #{envelope.id} (#{envelope.job_class}) completed successfully" }
      rescue ex
        handle_failure(envelope, ex)
      end
    end

    # Handles a job execution failure.
    #
    # If the job has not exceeded its max retries, it is handed to the
    # adapter's `schedule` to run again after its backoff. Otherwise, it is
    # marked as dead. Either way the adapter receives the envelope with its
    # attempt count and error. When the adapter's `schedule` raises instead
    # (`PendingJobsLimitError` from a full memory adapter, or an adapter's
    # own error such as `IO::Error`), the job is marked dead with its error
    # and the adapter's, and the worker keeps running. Raises `JobLostError`
    # when recording the job dead raises as well.
    private def handle_failure(envelope : JobEnvelope, exception : Exception) : Nil
      error_message = "#{exception.class}: #{exception.message}"

      Log.warn { "Job #{envelope.id} (#{envelope.job_class}) failed (attempt #{envelope.attempts}/#{envelope.max_retries}): #{error_message}" }

      if envelope.has_exceeded_max_retries?
        envelope.mark_as_dead(error_message)
        @adapter.record_dead_job(envelope, error_message)
        Log.error { "Job #{envelope.id} (#{envelope.job_class}) is dead after #{envelope.attempts} attempts" }
      else
        backoff = calculate_backoff(envelope)
        envelope.schedule_retry(backoff)
        envelope.last_error = error_message
        begin
          @adapter.schedule(envelope, envelope.scheduled_at)
        rescue refusal
          refusal_text = error_text(refusal)
          reason = "#{error_message}; its retry was refused: #{refusal_text}"
          begin
            envelope.mark_as_dead(reason)
            @adapter.record_dead_job(envelope, reason)
          rescue record_error
            raise JobLostError.new(
              "Job #{envelope.id} (#{envelope.job_class}) is lost: its retry was refused (#{refusal_text}) and recording it dead failed (#{error_text(record_error)})",
              cause: record_error
            )
          end
          Log.error(exception: refusal) { "Job #{envelope.id} (#{envelope.job_class}) is dead: #{reason}" }
          return
        end

        Log.info { "Job #{envelope.id} (#{envelope.job_class}) scheduled for retry in #{backoff}" }
      end
    end

    # Returns *error*'s message, or its class name when that message is
    # blank.
    private def error_text(error : Exception) : String
      error.message.presence || error.class.name
    end

    # Calculates the retry backoff for a given envelope.
    #
    # Uses the job class's backoff strategy. If that strategy raises, the
    # error is logged and Amber's default exponential backoff is used, so the
    # job is still retried instead of dropped.
    private def calculate_backoff(envelope : JobEnvelope) : Time::Span
      Amber::Jobs.retry_backoff(envelope.job_class, envelope.attempts)
    rescue ex
      Log.error(exception: ex) { "Retry backoff for #{envelope.job_class} raised; using the default backoff" }
      Amber::Jobs.exponential_backoff(envelope.attempts)
    end

    # Returns true if the HTTP server has no pending requests.
    private def is_server_idle? : Bool
      self.class.server_idle?
    end
  end
end
