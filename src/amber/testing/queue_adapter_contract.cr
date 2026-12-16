module Amber::Testing
  # Checks a queue adapter against the dead-job rule of
  # `Amber::Jobs::QueueAdapter`: a job recorded dead never runs, even when a
  # copy of it is still stored (a retry `schedule` stored before it raised,
  # or a job still waiting in its queue). A custom adapter runs it in its own
  # spec, against a fresh, empty adapter for each check
  # (docs/decisions/0063-a-dead-job-leaves-no-stored-copy.md). Most checks
  # schedule retries one second in the past and read them back at once, so
  # the adapter accepts a past time and reads its own writes; one schedules a
  # retry `LATER_RETRY_DELAY` ahead and waits for it to come due, so the
  # whole check takes about that long.
  #
  # ```
  # require "amber/testing"
  #
  # it "meets Amber's dead-job rule" do
  #   Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { RedisQueueAdapter.new(test_redis) }
  # end
  # ```
  module QueueAdapterContract
    # The queue the checks use; the adapter starts with it empty.
    QUEUE = "amber_queue_adapter_contract"

    # How far ahead the check schedules the retry it waits for. Short, since
    # every adapter's spec run waits this long; long enough that the retry is
    # still in the future when the job is recorded dead.
    LATER_RETRY_DELAY = 200.milliseconds

    # Runs the five checks, each on a new adapter from the block, and raises
    # `Spec::AssertionFailed` naming the first rule the adapter breaks:
    #
    # - a retry stored and due, then the job recorded dead with
    #   `record_dead_job`: `promote_due_jobs` and `dequeue` must not return it;
    # - the same retry already promoted into its queue when the job is
    #   recorded dead: `dequeue` must not return it;
    # - a job waiting in its queue, never taken, marked dead with
    #   `mark_dead`: `dequeue` must not return it;
    # - a retry stored and due, then the job marked dead by id with
    #   `mark_dead`: `promote_due_jobs` and `dequeue` must not return it;
    # - a retry stored `LATER_RETRY_DELAY` ahead, then the job recorded dead:
    #   once the retry's time has passed, `promote_due_jobs` and `dequeue`
    #   must not return it.
    def self.check_dead_jobs_never_run(& : -> Amber::Jobs::QueueAdapter) : Nil
      adapter = yield
      envelope = taken_job(adapter)
      adapter.schedule(envelope, Time.utc - 1.second)
      adapter.record_dead_job(envelope, "recorded dead by the contract check")
      adapter.promote_due_jobs
      refuse_dequeued(adapter, envelope, "a job recorded dead while its due retry was still scheduled")

      adapter = yield
      envelope = taken_job(adapter)
      adapter.schedule(envelope, Time.utc - 1.second)
      adapter.promote_due_jobs
      adapter.record_dead_job(envelope, "recorded dead by the contract check")
      refuse_dequeued(adapter, envelope, "a job recorded dead while its retry was already in its queue")

      adapter = yield
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "AmberQueueAdapterContractJob", payload: "{}", queue: QUEUE)
      adapter.enqueue(envelope)
      adapter.mark_dead(envelope.id, "marked dead by the contract check")
      refuse_dequeued(adapter, envelope, "a job marked dead while it waited in its queue")

      adapter = yield
      envelope = taken_job(adapter)
      adapter.schedule(envelope, Time.utc - 1.second)
      adapter.mark_dead(envelope.id, "marked dead by the contract check")
      adapter.promote_due_jobs
      refuse_dequeued(adapter, envelope, "a job marked dead while its due retry was still scheduled")

      adapter = yield
      envelope = taken_job(adapter)
      retry_at = Time.utc + LATER_RETRY_DELAY
      adapter.schedule(envelope, retry_at)
      adapter.record_dead_job(envelope, "recorded dead by the contract check")
      sleep(retry_at - Time.utc + 10.milliseconds) if Time.utc <= retry_at
      adapter.promote_due_jobs
      refuse_dequeued(adapter, envelope, "a job recorded dead while its retry was scheduled for later")
    end

    # Enqueues a job on *adapter* and takes it, as a worker does before it
    # runs the job.
    private def self.taken_job(adapter : Amber::Jobs::QueueAdapter) : Amber::Jobs::JobEnvelope
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "AmberQueueAdapterContractJob", payload: "{}", queue: QUEUE)
      adapter.enqueue(envelope)
      taken = adapter.dequeue(QUEUE)
      unless taken && taken.id == envelope.id
        raise Spec::AssertionFailed.new("#{adapter.class}: dequeue did not return the job just enqueued on an empty #{QUEUE} queue", __FILE__, __LINE__)
      end
      taken
    end

    # Raises when `dequeue` still returns *envelope*'s job.
    private def self.refuse_dequeued(adapter : Amber::Jobs::QueueAdapter, envelope : Amber::Jobs::JobEnvelope, situation : String) : Nil
      if (dequeued = adapter.dequeue(QUEUE)) && dequeued.id == envelope.id
        raise Spec::AssertionFailed.new("#{adapter.class}: #{situation} was dequeued again; a dead job must leave no stored copy", __FILE__, __LINE__)
      end
    end
  end
end
