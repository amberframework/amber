require "./job_envelope"

module Amber::Jobs
  # Abstract base class for job queue storage adapters.
  #
  # All queue storage implementations should inherit from this class and implement
  # the required abstract methods. This allows the Amber jobs system to work with
  # any backend storage system (in-memory, Redis, database, etc.) through a unified
  # interface.
  #
  # ## Built-in Adapters
  #
  # - `MemoryQueueAdapter` - Thread-safe in-memory queue (default, always available)
  #
  # ## Example Custom Adapter
  #
  # ```
  # class RedisQueueAdapter < Amber::Jobs::QueueAdapter
  #   def initialize(@redis : Redis::Client)
  #   end
  #
  #   def enqueue(envelope : JobEnvelope)
  #     @redis.lpush("queue:#{envelope.queue}", envelope.to_json)
  #   end
  #
  #   def schedule(envelope : JobEnvelope, at : Time) : Nil
  #     envelope.scheduled_at = at
  #     @redis.zadd("scheduled", at.to_unix.to_f, envelope.to_json)
  #   end
  #
  #   def promote_due_jobs : Nil
  #     # Move due entries of "scheduled" into their queues.
  #   end
  #
  #   # ... implement other abstract methods
  # end
  # ```
  abstract class QueueAdapter
    # Adds a job envelope to the queue for processing.
    abstract def enqueue(envelope : JobEnvelope) : Nil

    # Removes and returns the next ready job from the specified queue.
    # Returns nil if the queue is empty or no jobs are ready.
    abstract def dequeue(queue : String) : JobEnvelope?

    # Schedules a job envelope for execution at a specific time.
    #
    # `Job#enqueue(delay:)` and the worker's retries both arrive here, so a
    # scheduled job must reach `dequeue` once its time has come: either
    # `promote_due_jobs` moves it into its queue, or `dequeue` returns due
    # scheduled jobs on its own. Raise only when nothing was stored, where the
    # adapter can tell: when `schedule` raises for a retry, the worker records
    # the job dead, and `record_dead_job` must then take out any copy that
    # was stored after all (docs/decisions/0063-a-dead-job-leaves-no-stored-copy.md).
    abstract def schedule(envelope : JobEnvelope, at : Time) : Nil

    # Moves every scheduled job whose time has come into its queue. The
    # `Scheduler` calls this on each tick. An adapter whose `dequeue` already
    # returns due scheduled jobs implements it as an empty method.
    abstract def promote_due_jobs : Nil

    # Returns the number of pending jobs in the specified queue.
    abstract def size(queue : String) : Int32

    # Removes all jobs from the specified queue.
    abstract def clear(queue : String) : Nil

    # Marks a job as completed by its ID.
    abstract def mark_completed(id : String) : Nil

    # Marks a job as failed by its ID, recording the error message.
    abstract def mark_failed(id : String, error : String) : Nil

    # Re-enqueues a failed job for retry by its ID.
    abstract def retry_failed(id : String) : Nil

    # Returns all jobs that have been marked as dead (exceeded max retries).
    abstract def dead_jobs : Array(JobEnvelope)

    # Returns all jobs across all queues. Useful for monitoring and inspection.
    abstract def all_jobs : Array(JobEnvelope)

    # Optional methods with default implementations.
    #
    # An adapter that overrides `mark_completed` or `mark_dead` keeps the
    # `id : String` restriction, as in the abstract definitions above.

    # Marks a job as dead (it will not be retried), recording the error
    # message. Adapters without a separate dead set inherit this default,
    # which records the job as failed. A dead job never runs: an override
    # takes any copy of the job still stored in a queue or the scheduled set
    # out of it, and an adapter that inherits this default does so in
    # `mark_failed` (docs/decisions/0063-a-dead-job-leaves-no-stored-copy.md).
    # `Amber::Testing::QueueAdapterContract` checks it.
    def mark_dead(id : String, error : String) : Nil
      mark_failed(id, error)
    end

    # Records a completed job from the envelope the worker ran, which carries
    # its attempt count and status. The worker calls this. The default
    # forwards to `mark_completed(id)`; adapters that store envelope state
    # override it.
    def record_completed_job(envelope : JobEnvelope) : Nil
      mark_completed(envelope.id)
    end

    # Records a dead job from the envelope the worker ran, which carries its
    # attempt count, status and error. The worker calls this. The default
    # forwards to `mark_dead(id, error)`; adapters that store envelope state
    # override it, and the override takes any stored copy of the job (a
    # retry `schedule` stored before it raised) out of every queue and the
    # scheduled set, as `mark_dead` does.
    def record_dead_job(envelope : JobEnvelope, error : String) : Nil
      mark_dead(envelope.id, error)
    end

    # Called when the adapter is being shut down.
    # Override this method to perform cleanup operations.
    def close : Nil
      # Default implementation does nothing
    end

    # Returns true if the adapter is healthy and ready to handle operations.
    # Override this method to implement health checks for your storage backend.
    def healthy? : Bool
      true
    end
  end
end
