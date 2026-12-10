require "../../spec_helper"

# A queue adapter built like the guide's Redis example: `schedule` keeps jobs
# in their own set, `dequeue` reads only the ready queues, and
# `promote_due_jobs` is the one way a scheduled job becomes ready. Its
# `mark_completed` and `mark_dead` overrides leave the parameters
# unrestricted, as an adapter written before `record_completed_job` might.
class SeparateScheduleAdapter < Amber::Jobs::QueueAdapter
  getter list_of_completed_ids = [] of String
  getter list_of_dead_ids = [] of String

  @ready = Hash(String, Deque(Amber::Jobs::JobEnvelope)).new
  @scheduled = [] of Amber::Jobs::JobEnvelope

  def enqueue(envelope : Amber::Jobs::JobEnvelope) : Nil
    ready_queue(envelope.queue).push(envelope)
  end

  def dequeue(queue : String) : Amber::Jobs::JobEnvelope?
    ready_queue(queue).shift?
  end

  def schedule(envelope : Amber::Jobs::JobEnvelope, at : Time) : Nil
    envelope.scheduled_at = at
    @scheduled << envelope
  end

  def promote_due_jobs : Nil
    now = Time.utc
    list_of_due, @scheduled = @scheduled.partition { |envelope| envelope.scheduled_at <= now }
    list_of_due.each { |envelope| ready_queue(envelope.queue).push(envelope) }
  end

  def size(queue : String) : Int32
    ready_queue(queue).size
  end

  def scheduled_size : Int32
    @scheduled.size
  end

  def clear(queue : String) : Nil
    ready_queue(queue).clear
  end

  def mark_completed(id) : Nil
    @list_of_completed_ids << id.to_s
  end

  def mark_failed(id : String, error : String) : Nil
  end

  def mark_dead(id, error) : Nil
    @list_of_dead_ids << id.to_s
  end

  def retry_failed(id : String) : Nil
  end

  def dead_jobs : Array(Amber::Jobs::JobEnvelope)
    [] of Amber::Jobs::JobEnvelope
  end

  def all_jobs : Array(Amber::Jobs::JobEnvelope)
    [] of Amber::Jobs::JobEnvelope
  end

  private def ready_queue(name : String) : Deque(Amber::Jobs::JobEnvelope)
    @ready[name] ||= Deque(Amber::Jobs::JobEnvelope).new
  end
end

# Counts its runs, and fails on its first run when built with
# `fails_first_run: true`. Retries without waiting.
class SeparateScheduleTestJob < Amber::Jobs::Job
  include JSON::Serializable

  property label : String
  property? fails_first_run : Bool

  @@run_counts = Hash(String, Int32).new(0)

  def initialize(@label : String, @fails_first_run : Bool = false)
  end

  def perform
    @@run_counts[@label] += 1
    raise "first run fails" if fails_first_run? && @@run_counts[@label] == 1
  end

  def self.run_count(label : String) : Int32
    @@run_counts[label]
  end

  def self.retry_backoff(attempt : Int32) : Time::Span
    0.seconds
  end
end

# Fails on its only allowed attempt.
class SeparateScheduleDyingJob < Amber::Jobs::Job
  include JSON::Serializable

  def initialize
  end

  def perform
    raise "dies"
  end

  def self.max_retries : Int32
    1
  end
end

Amber::Jobs.register(SeparateScheduleTestJob)
Amber::Jobs.register(SeparateScheduleDyingJob)

describe "A queue adapter that keeps scheduled jobs apart from ready jobs" do
  it "runs a delayed job once the scheduler promotes it, and not before" do
    adapter = SeparateScheduleAdapter.new
    Amber::Jobs.adapter = adapter
    worker = Amber::Jobs::Worker.new(adapter: adapter)
    scheduler = Amber::Jobs::Scheduler.new(adapter: adapter)

    SeparateScheduleTestJob.new(label: "delayed").enqueue(delay: 10.milliseconds)
    worker.process_next_job.should be_false
    scheduler.tick
    worker.process_next_job.should be_false
    SeparateScheduleTestJob.run_count("delayed").should eq(0)

    sleep 20.milliseconds
    scheduler.tick
    worker.process_next_job.should be_true

    SeparateScheduleTestJob.run_count("delayed").should eq(1)
  end

  it "runs a retried job again once the scheduler promotes it" do
    adapter = SeparateScheduleAdapter.new
    Amber::Jobs.adapter = adapter
    worker = Amber::Jobs::Worker.new(adapter: adapter)
    scheduler = Amber::Jobs::Scheduler.new(adapter: adapter)

    envelope = SeparateScheduleTestJob.new(label: "retried", fails_first_run: true).enqueue
    worker.process_next_job.should be_true
    adapter.scheduled_size.should eq(1)
    worker.process_next_job.should be_false

    scheduler.tick
    worker.process_next_job.should be_true

    SeparateScheduleTestJob.run_count("retried").should eq(2)
    adapter.list_of_completed_ids.should eq([envelope.id])
  end

  it "hands unrestricted mark_completed and mark_dead overrides the job id" do
    adapter = SeparateScheduleAdapter.new
    Amber::Jobs.adapter = adapter
    worker = Amber::Jobs::Worker.new(adapter: adapter)

    completed = SeparateScheduleTestJob.new(label: "completed").enqueue
    dying = SeparateScheduleDyingJob.new.enqueue
    worker.process_next_job
    worker.process_next_job

    adapter.list_of_completed_ids.should eq([completed.id])
    adapter.list_of_dead_ids.should eq([dying.id])
  end
end
