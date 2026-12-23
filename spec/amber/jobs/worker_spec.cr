require "../../spec_helper"
require "../../support/captured_log_messages"

# Test job that tracks execution for worker specs
class WorkerTestJob < Amber::Jobs::Job
  include JSON::Serializable

  property value : String

  # Class-level tracking of executed jobs
  @@list_of_executed_values = [] of String
  @@execution_mutex = Mutex.new

  def initialize(@value : String)
  end

  def perform
    @@execution_mutex.synchronize do
      @@list_of_executed_values << @value
    end
  end

  def self.list_of_executed_values : Array(String)
    @@execution_mutex.synchronize do
      @@list_of_executed_values.dup
    end
  end

  def self.clear_executed_values
    @@execution_mutex.synchronize do
      @@list_of_executed_values.clear
    end
  end
end

# Test job that always fails
class FailingTestJob < Amber::Jobs::Job
  include JSON::Serializable

  property error_message : String

  def initialize(@error_message : String)
  end

  def perform
    raise @error_message
  end

  def self.max_retries : Int32
    2
  end

  def self.retry_backoff(attempt : Int32) : Time::Span
    (attempt * 17).seconds
  end
end

# Test job that waits inside `perform` until the spec releases it, so a
# spec can act while a job runs.
class GatedWorkerTestJob < Amber::Jobs::Job
  include JSON::Serializable

  property value : String

  class_getter entered : Channel(Nil) = Channel(Nil).new(1)
  class_getter release : Channel(Nil) = Channel(Nil).new(1)

  def initialize(@value : String)
  end

  def perform
    @@entered.send(nil)
    @@release.receive
  end
end

Amber::Jobs.register(WorkerTestJob)
Amber::Jobs.register(GatedWorkerTestJob)
Amber::Jobs.register(FailingTestJob)

# Waits up to five seconds for a WorkerTestJob with *value* to run.
private def wait_for_worker_test_value(value : String) : Bool
  deadline = Time.instant + 5.seconds
  until WorkerTestJob.list_of_executed_values.includes?(value)
    return false if Time.instant >= deadline
    sleep 10.milliseconds
  end
  true
end

# A memory adapter that counts `dequeue` calls (the worker's polls), and
# raises *raising* from each when given, so a spec can tell a worker that
# runs ready jobs back to back from one that waits between polls.
class DequeueCountingMemoryAdapter < Amber::Jobs::MemoryQueueAdapter
  @dequeue_count = Atomic(UInt32).new(0_u32)

  def initialize(@raising : Exception? = nil)
    super()
  end

  def dequeue_count : UInt32
    @dequeue_count.get
  end

  def dequeue(queue : String) : Amber::Jobs::JobEnvelope?
    @dequeue_count.add(1_u32)
    if error = @raising
      raise error
    end
    super
  end
end

# Waits up to five seconds for *adapter* to have been polled *count* times.
private def wait_for_dequeue_count(adapter : DequeueCountingMemoryAdapter, count : UInt32) : Bool
  deadline = Time.instant + 5.seconds
  until adapter.dequeue_count >= count
    return false if Time.instant >= deadline
    sleep 10.milliseconds
  end
  true
end

describe Amber::Jobs::Worker do
  before_each do
    WorkerTestJob.clear_executed_values
  end

  describe "#process_next_job" do
    it "processes a job from the queue" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      Amber::Jobs.adapter = adapter
      worker = Amber::Jobs::Worker.new(adapter: adapter)

      WorkerTestJob.new(value: "hello").enqueue
      result = worker.process_next_job

      result.should be_true

      # Give the job a moment to be processed (it runs synchronously in process_next_job)
      WorkerTestJob.list_of_executed_values.should contain("hello")
    end

    it "returns false when no jobs are available" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      worker = Amber::Jobs::Worker.new(adapter: adapter)

      result = worker.process_next_job
      result.should be_false
    end

    it "processes jobs from multiple queues in order" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      Amber::Jobs.adapter = adapter
      worker = Amber::Jobs::Worker.new(
        adapter: adapter,
        list_of_queues: ["critical", "default"]
      )

      # Enqueue to default first, then critical
      WorkerTestJob.new(value: "default_job").enqueue(queue: "default")
      WorkerTestJob.new(value: "critical_job").enqueue(queue: "critical")

      # Should process critical first because it is listed first
      worker.process_next_job
      WorkerTestJob.list_of_executed_values.should eq(["critical_job"])

      worker.process_next_job
      WorkerTestJob.list_of_executed_values.should eq(["critical_job", "default_job"])
    end

    it "marks completed jobs" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      Amber::Jobs.adapter = adapter
      worker = Amber::Jobs::Worker.new(adapter: adapter)

      WorkerTestJob.new(value: "complete_me").enqueue
      worker.process_next_job

      adapter.completed_size.should eq(1)
    end

    it "increments jobs_processed counter" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      Amber::Jobs.adapter = adapter
      worker = Amber::Jobs::Worker.new(adapter: adapter)

      worker.jobs_processed.should eq(0)

      WorkerTestJob.new(value: "job1").enqueue
      worker.process_next_job
      worker.jobs_processed.should eq(1)

      WorkerTestJob.new(value: "job2").enqueue
      worker.process_next_job
      worker.jobs_processed.should eq(2)
    end
  end

  describe "failure handling" do
    it "re-enqueues failed jobs with backoff when retries remain" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      Amber::Jobs.adapter = adapter
      worker = Amber::Jobs::Worker.new(adapter: adapter)

      FailingTestJob.new(error_message: "boom").enqueue
      worker.process_next_job

      # Job should have been re-enqueued as scheduled (future time)
      adapter.size("default").should eq(0)
      adapter.scheduled_size.should eq(1)
    end

    it "uses the registered job class's custom retry backoff" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      Amber::Jobs.adapter = adapter
      worker = Amber::Jobs::Worker.new(adapter: adapter)

      before = Time.utc
      FailingTestJob.new(error_message: "custom backoff").enqueue
      worker.process_next_job

      scheduled = adapter.all_jobs.first
      scheduled.attempts.should eq(1)
      scheduled.scheduled_at.should be_close(before + 17.seconds, 1.second)
    end

    it "marks jobs as dead when max retries are exceeded" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      Amber::Jobs.adapter = adapter
      worker = Amber::Jobs::Worker.new(adapter: adapter)

      # Create an envelope that has already been retried max times
      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "FailingTestJob",
        payload: %({"error_message":"final_failure"}),
        max_retries: 2
      )
      # Simulate previous attempts
      envelope.mark_as_running # attempt 1
      envelope.status = Amber::Jobs::JobEnvelope::Status::Pending
      envelope.mark_as_running # attempt 2
      envelope.status = Amber::Jobs::JobEnvelope::Status::Pending

      adapter.enqueue(envelope)
      worker.process_next_job

      # Job should be dead now (3 attempts >= 2 max_retries)
      adapter.dead_size.should eq(1)
    end
  end

  describe "work stealing mode" do
    it "tracks active requests without allowing the count to go negative" do
      Amber::Jobs::Worker.pending_request_count = 0_i64

      Amber::Jobs::Worker.begin_request
      Amber::Jobs::Worker.server_idle?.should be_false
      Amber::Jobs::Worker.pending_request_count.should eq(1_i64)

      Amber::Jobs::Worker.end_request
      Amber::Jobs::Worker.server_idle?.should be_true
      Amber::Jobs::Worker.end_request
      Amber::Jobs::Worker.pending_request_count.should eq(0_i64)
    end

    it "skips processing when idle_only is true and requests are pending" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      Amber::Jobs.adapter = adapter
      worker = Amber::Jobs::Worker.new(
        adapter: adapter,
        idle_only: true
      )

      WorkerTestJob.new(value: "stolen").enqueue

      # Simulate pending HTTP requests
      Amber::Jobs::Worker.pending_request_mutex.synchronize do
        Amber::Jobs::Worker.pending_request_count = 5_i64
      end

      result = worker.process_next_job
      result.should be_false
      WorkerTestJob.list_of_executed_values.should be_empty

      # Reset pending count
      Amber::Jobs::Worker.pending_request_mutex.synchronize do
        Amber::Jobs::Worker.pending_request_count = 0_i64
      end

      result = worker.process_next_job
      result.should be_true
      WorkerTestJob.list_of_executed_values.should contain("stolen")
    end
  end

  describe "#start" do
    it "runs a job queued before it started" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      Amber::Jobs.adapter = adapter
      WorkerTestJob.new(value: "queued first").enqueue
      worker = Amber::Jobs::Worker.new(adapter: adapter, polling_interval: 50.milliseconds)
      worker.start
      begin
        wait_for_worker_test_value("queued first").should be_true
        WorkerTestJob.list_of_executed_values.should eq ["queued first"]
      ensure
        worker.stop
      end
    end

    context "at the boundary: a one-day polling interval, the longest accepted" do
      it "runs a job, and stop ends the wait between polls at once" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new
        Amber::Jobs.adapter = adapter
        WorkerTestJob.new(value: "one day").enqueue(queue: "one_day_queue")
        worker = Amber::Jobs::Worker.new(adapter: adapter, list_of_queues: ["one_day_queue"], polling_interval: 1.day)
        CapturedLogMessages.capture("amber.jobs.worker", :info) do |messages|
          worker.start
          wait_for_worker_test_value("one day").should be_true
          WorkerTestJob.list_of_executed_values.should eq ["one day"]

          worker.stop
          messages.logged_within?("Job worker stopped (queues: one_day_queue)", 5.seconds).should be_true
        end
      end
    end

    context "just past the boundary: one nanosecond past one day" do
      it "is refused by the configuration Amber::Jobs.start builds workers from" do
        configuration = Amber::Jobs::Configuration.new
        error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.polling_interval must be at most 86400 seconds (one day), got 86400.000000001") { configuration.polling_interval = 1.day + 1.nanosecond }
        error.message.should eq "jobs.polling_interval must be at most 86400 seconds (one day), got 86400.000000001"
        configuration.polling_interval.should eq 1.second
      end
    end
  end

  describe "#start with ready jobs (#1598)" do
    it "runs three ready jobs back to back under a one-day polling interval, then waits" do
      adapter = DequeueCountingMemoryAdapter.new
      Amber::Jobs.adapter = adapter
      ["first", "second", "third"].each { |value| WorkerTestJob.new(value: value).enqueue(queue: "drain_queue") }
      worker = Amber::Jobs::Worker.new(adapter: adapter, list_of_queues: ["drain_queue"], polling_interval: 1.day)
      worker.start
      begin
        wait_for_worker_test_value("third").should be_true
        WorkerTestJob.list_of_executed_values.should eq ["first", "second", "third"]
        wait_for_dequeue_count(adapter, 4_u32).should be_true
        sleep 50.milliseconds
        adapter.dequeue_count.should eq 4_u32
      ensure
        worker.stop
      end
    end

    context "at the boundary: one ready job" do
      it "runs it, polls once more and finds nothing, then waits" do
        adapter = DequeueCountingMemoryAdapter.new
        Amber::Jobs.adapter = adapter
        WorkerTestJob.new(value: "only").enqueue(queue: "drain_queue")
        worker = Amber::Jobs::Worker.new(adapter: adapter, list_of_queues: ["drain_queue"], polling_interval: 1.day)
        worker.start
        begin
          wait_for_worker_test_value("only").should be_true
          wait_for_dequeue_count(adapter, 2_u32).should be_true
          sleep 50.milliseconds
          adapter.dequeue_count.should eq 2_u32
        ensure
          worker.stop
        end
      end
    end

    context "just past the boundary: no ready job, or a poll that raises" do
      it "polls once and waits the interval" do
        adapter = DequeueCountingMemoryAdapter.new
        worker = Amber::Jobs::Worker.new(adapter: adapter, list_of_queues: ["drain_queue"], polling_interval: 1.day)
        worker.start
        begin
          wait_for_dequeue_count(adapter, 1_u32).should be_true
          sleep 50.milliseconds
          adapter.dequeue_count.should eq 1_u32
          WorkerTestJob.list_of_executed_values.should be_empty
        ensure
          worker.stop
        end
      end

      it "waits the interval after a poll that raises instead of polling again at once" do
        adapter = DequeueCountingMemoryAdapter.new(raising: IO::Error.new("socket closed"))
        worker = Amber::Jobs::Worker.new(adapter: adapter, list_of_queues: ["drain_queue"], polling_interval: 1.day)
        worker.start
        begin
          wait_for_dequeue_count(adapter, 1_u32).should be_true
          sleep 50.milliseconds
          adapter.dequeue_count.should eq 1_u32
        ensure
          worker.stop
        end
      end
    end

    context "after a stop while a job runs (#1598)" do
      it "waits its first interval in full when started again" do
        adapter = DequeueCountingMemoryAdapter.new
        Amber::Jobs.adapter = adapter
        GatedWorkerTestJob.new(value: "gated").enqueue(queue: "gated_queue")
        worker = Amber::Jobs::Worker.new(adapter: adapter, list_of_queues: ["gated_queue"], polling_interval: 1.day)
        worker.start
        begin
          select
          when GatedWorkerTestJob.entered.receive
          when timeout(5.seconds)
            fail "The gated job never started"
          end
          worker.stop
          GatedWorkerTestJob.release.send(nil)
          wait_for_dequeue_count(adapter, 1_u32).should be_true
          sleep 50.milliseconds
          adapter.dequeue_count.should eq 1_u32

          worker.start
          wait_for_dequeue_count(adapter, 2_u32).should be_true
          sleep 50.milliseconds
          adapter.dequeue_count.should eq 2_u32
        ensure
          worker.stop
        end
      end
    end
  end

  describe "#start and #stop" do
    it "starts and stops the worker" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      worker = Amber::Jobs::Worker.new(
        adapter: adapter,
        polling_interval: 50.milliseconds
      )

      worker.is_running?.should be_false
      worker.start
      worker.is_running?.should be_true

      worker.stop
      worker.is_running?.should be_false
    end
  end
end

# Fails on its only allowed attempt.
class OneShotFailingTestJob < Amber::Jobs::Job
  include JSON::Serializable

  def initialize
  end

  def perform
    raise "boom"
  end

  def self.max_retries : Int32
    1
  end
end

# Fails every time and allows enough retries to reach large attempt numbers.
class ManyRetriesFailingTestJob < Amber::Jobs::Job
  include JSON::Serializable

  def initialize
  end

  def perform
    raise "transient"
  end

  def self.max_retries : Int32
    40
  end
end

Amber::Jobs.register(OneShotFailingTestJob)
Amber::Jobs.register(ManyRetriesFailingTestJob)

# An envelope for `ManyRetriesFailingTestJob` that has already run
# `previous_attempts` times.
private def many_retries_envelope(previous_attempts : Int32) : Amber::Jobs::JobEnvelope
  envelope = Amber::Jobs::JobEnvelope.new(job_class: "ManyRetriesFailingTestJob", payload: "{}", max_retries: 40)
  envelope.attempts = previous_attempts
  envelope
end

describe "Amber::Jobs::Worker envelope state" do
  it "records the attempt, the Completed status and no error for a job that succeeds" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    Amber::Jobs.adapter = adapter
    worker = Amber::Jobs::Worker.new(adapter: adapter)

    WorkerTestJob.new(value: "tracked").enqueue
    worker.process_next_job

    tracked = adapter.all_jobs.first
    tracked.attempts.should eq(1)
    tracked.status.should eq(Amber::Jobs::JobEnvelope::Status::Completed)
    tracked.last_error.should be_nil
  end

  it "records the attempt, the Dead status and the error for a job that dies" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    Amber::Jobs.adapter = adapter
    worker = Amber::Jobs::Worker.new(adapter: adapter)

    OneShotFailingTestJob.new.enqueue
    worker.process_next_job

    dead = adapter.dead_jobs.first
    dead.attempts.should eq(1)
    dead.status.should eq(Amber::Jobs::JobEnvelope::Status::Dead)

    tracked = adapter.all_jobs.first
    tracked.attempts.should eq(1)
    tracked.status.should eq(Amber::Jobs::JobEnvelope::Status::Dead)
    tracked.last_error.should eq("Exception: boom")
  end

  it "records the attempt and the error on a job scheduled for retry" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    Amber::Jobs.adapter = adapter
    worker = Amber::Jobs::Worker.new(adapter: adapter)

    FailingTestJob.new(error_message: "retry me").enqueue
    worker.process_next_job

    tracked = adapter.all_jobs.first
    tracked.attempts.should eq(1)
    tracked.status.should eq(Amber::Jobs::JobEnvelope::Status::Pending)
    tracked.last_error.should eq("Exception: retry me")
  end
end

describe "Amber::Jobs::Worker dead letters" do
  it "schedules a retry on the attempt before the last" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    Amber::Jobs.adapter = adapter
    worker = Amber::Jobs::Worker.new(adapter: adapter)

    FailingTestJob.new(error_message: "first").enqueue # max_retries is 2
    worker.process_next_job

    adapter.scheduled_size.should eq(1)
    adapter.dead_size.should eq(0)
    adapter.failed_size.should eq(0)
  end

  it "moves a job to the dead set once, and nowhere else, on its last attempt" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    Amber::Jobs.adapter = adapter
    worker = Amber::Jobs::Worker.new(adapter: adapter)

    envelope = Amber::Jobs::JobEnvelope.new(
      job_class: "FailingTestJob",
      payload: %({"error_message":"last"}),
      max_retries: 2
    )
    envelope.attempts = 1
    adapter.enqueue(envelope)
    worker.process_next_job

    adapter.dead_size.should eq(1)
    adapter.failed_size.should eq(0)
    adapter.scheduled_size.should eq(0)
    adapter.dead_jobs.first.attempts.should eq(2)
  end

  it "moves a job it cannot deserialize to the dead set only" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    worker = Amber::Jobs::Worker.new(adapter: adapter)

    adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "MissingJob", payload: "{}"))
    worker.process_next_job

    adapter.dead_size.should eq(1)
    adapter.failed_size.should eq(0)
    adapter.dead_jobs.first.last_error.should eq("Unable to deserialize job class: MissingJob")
  end
end

describe "Amber::Jobs::Worker retry backoff at high attempt numbers" do
  it "schedules the retry for attempt 30" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    Amber::Jobs.adapter = adapter
    worker = Amber::Jobs::Worker.new(adapter: adapter)

    adapter.enqueue(many_retries_envelope(29))
    worker.process_next_job

    adapter.scheduled_size.should eq(1)
  end

  it "schedules the retry for attempt 31 instead of dropping the job" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    Amber::Jobs.adapter = adapter
    worker = Amber::Jobs::Worker.new(adapter: adapter)

    adapter.enqueue(many_retries_envelope(30))
    worker.process_next_job

    adapter.scheduled_size.should eq(1)
    adapter.all_jobs.first.attempts.should eq(31)
  end
end

# Fails every time, and its own backoff strategy raises.
class BrokenBackoffFailingTestJob < Amber::Jobs::Job
  include JSON::Serializable

  def initialize
  end

  def perform
    raise "transient"
  end

  def self.retry_backoff(attempt : Int32) : Time::Span
    raise ArgumentError.new("no backoff for attempt #{attempt}")
  end
end

Amber::Jobs.register(BrokenBackoffFailingTestJob)

describe "Amber::Jobs::Worker with a backoff strategy that raises" do
  it "schedules the retry with the default backoff instead of dropping the job" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    Amber::Jobs.adapter = adapter
    worker = Amber::Jobs::Worker.new(adapter: adapter)

    before = Time.utc
    BrokenBackoffFailingTestJob.new.enqueue
    worker.process_next_job

    adapter.scheduled_size.should eq(1)
    adapter.all_jobs.first.scheduled_at.should be_close(before + 2.seconds, 1.second)
  end
end

# Fails after doing what other workers would do meanwhile on the memory
# adapter: it takes `taken` more jobs from the "crowd" queue (each enqueued
# just before, so the pending count is unchanged), then enqueues `filled`
# jobs there so the queues stand full when its retry arrives.
class PendingCapCrowdingJob < Amber::Jobs::Job
  include JSON::Serializable

  property taken : Int32
  property filled : Int32

  def initialize(@taken : Int32, @filled : Int32)
  end

  def perform
    adapter = Amber::Jobs.adapter
    @taken.times do
      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "WorkerTestJob", payload: %({"value":"crowd"}), queue: "crowd"))
      adapter.dequeue("crowd")
    end
    @filled.times do
      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "WorkerTestJob", payload: %({"value":"crowd"}), queue: "crowd"))
    end
    raise "boom"
  end
end

Amber::Jobs.register(PendingCapCrowdingJob)

describe "Amber::Jobs::Worker retry refused by the memory adapter's pending cap (#2159)" do
  describe "#process_next_job" do
    it "schedules the retry of a failed job while the queues have room" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 2_u32)
      Amber::Jobs.adapter = adapter
      worker = Amber::Jobs::Worker.new(adapter: adapter)

      failed = PendingCapCrowdingJob.new(taken: 0, filled: 1).enqueue
      worker.process_next_job

      adapter.scheduled_size.should eq 1
      adapter.dead_size.should eq 0
      adapter.all_jobs.find { |job| job.id == failed.id }.try(&.last_error).should eq "Exception: boom"
    end

    context "at the boundary: as many jobs running as the cap, queues full" do
      it "lets the retry in past the cap" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 2_u32)
        Amber::Jobs.adapter = adapter
        worker = Amber::Jobs::Worker.new(adapter: adapter)

        PendingCapCrowdingJob.new(taken: 1, filled: 2).enqueue
        worker.process_next_job

        adapter.scheduled_size.should eq 1
        adapter.size("crowd").should eq 2
        adapter.dead_size.should eq 0
      end
    end

    context "just past the boundary: one more job running than the cap, queues full" do
      it "records the job dead, naming its error and the refusal, instead of losing it" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 2_u32)
        Amber::Jobs.adapter = adapter
        worker = Amber::Jobs::Worker.new(adapter: adapter)

        failed = PendingCapCrowdingJob.new(taken: 2, filled: 2).enqueue
        worker.process_next_job.should be_true

        adapter.scheduled_size.should eq 0
        adapter.dead_size.should eq 1
        dead = adapter.dead_jobs.first
        dead.id.should eq failed.id
        dead.status.should eq Amber::Jobs::JobEnvelope::Status::Dead
        refusal = "The memory job adapter already holds 2 pending jobs (max_pending_jobs), so it refused PendingCapCrowdingJob job #{failed.id}"
        dead.last_error.should eq "Exception: boom; its retry was refused: #{refusal}"

        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.schedule(failed, 1.minute.from_now) }
        error.message.should eq refusal
      end
    end
  end
end

# A memory adapter whose `schedule` raises *error*, the way a database or
# Redis adapter can when its connection drops while a worker retries a job.
# With *record_error*, `record_dead_job` raises it too.
class RetryRaisingMemoryAdapter < Amber::Jobs::MemoryQueueAdapter
  getter schedule_calls : UInt8 = 0_u8

  def initialize(@error : Exception, @record_error : Exception? = nil)
    super()
  end

  def schedule(envelope : Amber::Jobs::JobEnvelope, at : Time) : Nil
    @schedule_calls += 1
    raise @error
  end

  def record_dead_job(envelope : Amber::Jobs::JobEnvelope, error : String) : Nil
    if record_error = @record_error
      raise record_error
    end
    super
  end
end

# A `FailingTestJob` envelope (max_retries 2) that has already run
# *previous_attempts* times.
private def failing_envelope(error_message : String, previous_attempts : Int32) : Amber::Jobs::JobEnvelope
  envelope = Amber::Jobs::JobEnvelope.new(
    job_class: "FailingTestJob",
    payload: %({"error_message":"#{error_message}"}),
    max_retries: 2
  )
  envelope.attempts = previous_attempts
  envelope
end

describe "Amber::Jobs::Worker retry whose adapter's schedule raises (#2194)" do
  describe "#process_next_job" do
    it "schedules the retry when the adapter accepts it" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      worker = Amber::Jobs::Worker.new(adapter: adapter)

      adapter.enqueue(failing_envelope("boom", 0))
      worker.process_next_job.should be_true

      adapter.scheduled_size.should eq 1
      adapter.dead_size.should eq 0
    end

    context "at the boundary: the attempt before the last, and schedule raises IO::Error" do
      it "records the job dead naming both errors, and runs the next job" do
        previous_adapter = Amber::Jobs.adapter
        adapter = RetryRaisingMemoryAdapter.new(IO::Error.new("connection reset"))
        Amber::Jobs.adapter = adapter
        worker = Amber::Jobs::Worker.new(adapter: adapter)

        failed = failing_envelope("boom", 0)
        adapter.enqueue(failed)
        worker.process_next_job.should be_true

        adapter.schedule_calls.should eq 1
        adapter.dead_size.should eq 1
        dead = adapter.dead_jobs.first
        dead.id.should eq failed.id
        dead.status.should eq Amber::Jobs::JobEnvelope::Status::Dead
        dead.last_error.should eq "Exception: boom; its retry was refused: connection reset"

        WorkerTestJob.new(value: "after-a-refused-retry").enqueue
        worker.process_next_job.should be_true
        WorkerTestJob.list_of_executed_values.should contain "after-a-refused-retry"
      ensure
        Amber::Jobs.adapter = previous_adapter if previous_adapter
      end
    end

    context "just past the boundary: the last attempt, or an adapter error with a blank message" do
      it "records a job on its last attempt dead without calling schedule" do
        adapter = RetryRaisingMemoryAdapter.new(IO::Error.new("connection reset"))
        worker = Amber::Jobs::Worker.new(adapter: adapter)

        adapter.enqueue(failing_envelope("last", 1))
        worker.process_next_job.should be_true

        adapter.schedule_calls.should eq 0
        adapter.dead_jobs.first.last_error.should eq "Exception: last"
      end

      it "names the adapter error's class when its message is blank" do
        adapter = RetryRaisingMemoryAdapter.new(IO::Error.new(""))
        worker = Amber::Jobs::Worker.new(adapter: adapter)

        failed = failing_envelope("boom", 0)
        adapter.enqueue(failed)
        worker.process_next_job.should be_true

        adapter.dead_jobs.first.last_error.should eq "Exception: boom; its retry was refused: IO::Error"
      end

      it "raises JobLostError naming the job and both errors when recording it dead fails too" do
        record_error = IO::Error.new("still down")
        adapter = RetryRaisingMemoryAdapter.new(IO::Error.new("connection reset"), record_error)
        worker = Amber::Jobs::Worker.new(adapter: adapter)

        failed = failing_envelope("boom", 0)
        adapter.enqueue(failed)
        error = expect_raises(Amber::Jobs::JobLostError) { worker.process_next_job }
        error.message.should eq "Job #{failed.id} (FailingTestJob) is lost: its retry was refused (connection reset) and recording it dead failed (still down)"
        error.cause.should be record_error
        adapter.dead_size.should eq 0
      end
    end
  end
end

# A memory adapter whose `dequeue` raises *error*, the way an adapter can
# when its connection drops between polls.
class DequeueRaisingMemoryAdapter < Amber::Jobs::MemoryQueueAdapter
  def initialize(@error : Exception)
    super()
  end

  def dequeue(queue : String) : Amber::Jobs::JobEnvelope?
    raise @error
  end
end

describe "Amber::Jobs::Worker loop when a job is lost (#2194)" do
  describe "#start" do
    it "logs the dead job's reason when only the retry is refused, and keeps running" do
      adapter = RetryRaisingMemoryAdapter.new(IO::Error.new("connection reset"))
      worker = Amber::Jobs::Worker.new(adapter: adapter, polling_interval: 20.milliseconds)
      failed = failing_envelope("boom", 0)
      adapter.enqueue(failed)

      CapturedLogMessages.capture("amber.jobs.worker", :error) do |messages|
        worker.start
        begin
          messages.logged_within?("Job #{failed.id} (FailingTestJob) is dead: Exception: boom; its retry was refused: connection reset", 5.seconds).should be_true
          adapter.dead_size.should eq 1
        ensure
          worker.stop
        end
      end
    end

    context "at the boundary: a job lost because recording it dead fails too" do
      it "logs the lost job with its own message and runs the next job" do
        adapter = RetryRaisingMemoryAdapter.new(IO::Error.new("connection reset"), IO::Error.new("still down"))
        worker = Amber::Jobs::Worker.new(adapter: adapter, polling_interval: 20.milliseconds)
        failed = failing_envelope("boom", 0)
        adapter.enqueue(failed)
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "WorkerTestJob", payload: %({"value":"after a lost job"})))

        CapturedLogMessages.capture("amber.jobs.worker", :error) do |messages|
          worker.start
          begin
            messages.logged_within?("Job #{failed.id} (FailingTestJob) is lost: its retry was refused (connection reset) and recording it dead failed (still down)", 5.seconds).should be_true
            wait_for_worker_test_value("after a lost job").should be_true
            messages.logged_within?("Unexpected error in job worker loop", 50.milliseconds).should be_false
          ensure
            worker.stop
          end
        end
      end
    end

    context "just past the boundary: any other error from the adapter" do
      it "keeps the loop's general message for it" do
        adapter = DequeueRaisingMemoryAdapter.new(IO::Error.new("socket closed"))
        worker = Amber::Jobs::Worker.new(adapter: adapter, polling_interval: 20.milliseconds)

        error = expect_raises(IO::Error) { worker.process_next_job }
        error.message.should eq "socket closed"

        CapturedLogMessages.capture("amber.jobs.worker", :error) do |messages|
          worker.start
          begin
            messages.logged_within?("Unexpected error in job worker loop", 5.seconds).should be_true
          ensure
            worker.stop
          end
        end
      end
    end
  end
end

# A memory adapter whose `schedule` stores the job and then raises *error*,
# the way a durable adapter can when the write succeeds and the reply is
# lost. With *promote_first*, the stored retry is moved into its queue
# before the raise, as a scheduler tick could do meanwhile.
class StoreThenRaiseMemoryAdapter < Amber::Jobs::MemoryQueueAdapter
  def initialize(@error : Exception, @promote_first : Bool = false)
    super()
  end

  def schedule(envelope : Amber::Jobs::JobEnvelope, at : Time) : Nil
    super(envelope, @promote_first ? Time.utc - 1.second : at)
    promote_due_jobs if @promote_first
    raise @error
  end
end

describe "Amber::Jobs::Worker retry stored before the adapter raises (#2196)" do
  describe "#process_next_job" do
    it "leaves a retry the adapter stored without raising scheduled, and nothing dead" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      worker = Amber::Jobs::Worker.new(adapter: adapter)
      adapter.enqueue(failing_envelope("boom", 0))
      worker.process_next_job.should be_true

      adapter.scheduled_size.should eq 1
      adapter.dead_size.should eq 0
    end

    context "at the boundary: the retry stored for later, then schedule raises" do
      it "leaves the job dead only" do
        adapter = StoreThenRaiseMemoryAdapter.new(IO::Error.new("reply lost"))
        worker = Amber::Jobs::Worker.new(adapter: adapter)
        failed = failing_envelope("boom", 0)
        adapter.enqueue(failed)
        worker.process_next_job.should be_true

        adapter.dead_jobs.map(&.id).should eq [failed.id]
        adapter.dead_jobs.first.last_error.should eq "Exception: boom; its retry was refused: reply lost"
        adapter.scheduled_size.should eq 0
      end
    end

    context "just past the boundary: the retry already promoted into its queue when schedule raises" do
      it "leaves the job dead only, and nothing to dequeue" do
        adapter = StoreThenRaiseMemoryAdapter.new(IO::Error.new("reply lost"), promote_first: true)
        worker = Amber::Jobs::Worker.new(adapter: adapter)
        failed = failing_envelope("boom", 0)
        adapter.enqueue(failed)
        worker.process_next_job.should be_true

        adapter.dead_jobs.map(&.id).should eq [failed.id]
        adapter.size("default").should eq 0
        adapter.dequeue("default").should be_nil

        stored = Amber::Jobs::JobEnvelope.new(job_class: "StoredJob", payload: "{}")
        error = expect_raises(IO::Error) { adapter.schedule(stored, Time.utc) }
        error.message.should eq "reply lost"
        adapter.size("default").should eq 1
      end
    end
  end
end
