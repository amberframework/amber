require "../../spec_helper"

# Test job classes for spec purposes

class SimpleTestJob < Amber::Jobs::Job
  include JSON::Serializable

  property name : String

  def initialize(@name : String)
  end

  def perform
    # No-op for testing
  end
end

class CustomQueueJob < Amber::Jobs::Job
  include JSON::Serializable

  def initialize
  end

  def perform
  end

  def self.queue : String
    "critical"
  end
end

class CustomRetryJob < Amber::Jobs::Job
  include JSON::Serializable

  def initialize
  end

  def perform
  end

  def self.max_retries : Int32
    5
  end

  def self.retry_backoff(attempt : Int32) : Time::Span
    (attempt * 10).seconds
  end
end

# Register test jobs
Amber::Jobs.register(SimpleTestJob)
Amber::Jobs.register(CustomQueueJob)
Amber::Jobs.register(CustomRetryJob)

describe Amber::Jobs::Job do
  before_each do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    Amber::Jobs.adapter = adapter
  end

  describe ".queue" do
    it "defaults to 'default'" do
      SimpleTestJob.queue.should eq("default")
    end

    it "can be overridden by subclasses" do
      CustomQueueJob.queue.should eq("critical")
    end
  end

  describe ".max_retries" do
    it "defaults to 3" do
      SimpleTestJob.max_retries.should eq(3)
    end

    it "can be overridden by subclasses" do
      CustomRetryJob.max_retries.should eq(5)
    end
  end

  describe ".retry_backoff" do
    it "uses exponential backoff by default" do
      SimpleTestJob.retry_backoff(1).should eq(2.seconds)
      SimpleTestJob.retry_backoff(2).should eq(4.seconds)
      SimpleTestJob.retry_backoff(3).should eq(8.seconds)
    end

    it "can be overridden by subclasses" do
      CustomRetryJob.retry_backoff(1).should eq(10.seconds)
      CustomRetryJob.retry_backoff(2).should eq(20.seconds)
      CustomRetryJob.retry_backoff(3).should eq(30.seconds)
    end
  end

  describe "#enqueue" do
    it "enqueues the job to the default queue" do
      job = SimpleTestJob.new(name: "test")
      envelope = job.enqueue

      envelope.job_class.should eq("SimpleTestJob")
      envelope.queue.should eq("default")
      envelope.status.should eq(Amber::Jobs::JobEnvelope::Status::Pending)
      envelope.max_retries.should eq(3)

      adapter = Amber::Jobs.adapter.as(Amber::Jobs::MemoryQueueAdapter)
      adapter.size("default").should eq(1)
    end

    it "enqueues to the class-defined queue" do
      job = CustomQueueJob.new
      envelope = job.enqueue

      envelope.queue.should eq("critical")

      adapter = Amber::Jobs.adapter.as(Amber::Jobs::MemoryQueueAdapter)
      adapter.size("critical").should eq(1)
    end

    it "allows overriding the queue at enqueue time" do
      job = SimpleTestJob.new(name: "test")
      envelope = job.enqueue(queue: "high_priority")

      envelope.queue.should eq("high_priority")

      adapter = Amber::Jobs.adapter.as(Amber::Jobs::MemoryQueueAdapter)
      adapter.size("high_priority").should eq(1)
    end

    it "allows setting a delay" do
      job = SimpleTestJob.new(name: "test")
      before = Time.utc
      envelope = job.enqueue(delay: 5.minutes)

      envelope.scheduled_at.should be_close(before + 5.minutes, 1.second)

      # Should be in the scheduled set, not the immediate queue
      adapter = Amber::Jobs.adapter.as(Amber::Jobs::MemoryQueueAdapter)
      adapter.size("default").should eq(0)
      adapter.scheduled_size.should eq(1)
    end

    it "serializes job data as JSON payload" do
      job = SimpleTestJob.new(name: "hello_world")
      envelope = job.enqueue

      payload = JSON.parse(envelope.payload)
      payload["name"].as_s.should eq("hello_world")
    end
  end
end

module JobsSpecBilling
  class NamespacedChargeJob < Amber::Jobs::Job
    include JSON::Serializable

    property amount_in_cents : Int32

    def initialize(@amount_in_cents : Int32)
    end

    def perform
    end
  end

  # Registered from inside the module, where the bare name resolves.
  Amber::Jobs.register(NamespacedChargeJob)
end

# Records which adapter entry point a job reached.
class EntryPointSpyAdapter < Amber::Jobs::QueueAdapter
  getter list_of_enqueued = [] of Amber::Jobs::JobEnvelope
  getter list_of_scheduled = [] of {Amber::Jobs::JobEnvelope, Time}

  def enqueue(envelope : Amber::Jobs::JobEnvelope) : Nil
    @list_of_enqueued << envelope
  end

  def dequeue(queue : String) : Amber::Jobs::JobEnvelope?
    nil
  end

  def schedule(envelope : Amber::Jobs::JobEnvelope, at : Time) : Nil
    @list_of_scheduled << {envelope, at}
  end

  def promote_due_jobs : Nil
  end

  def size(queue : String) : Int32
    0
  end

  def clear(queue : String) : Nil
  end

  def mark_completed(id : String) : Nil
  end

  def mark_failed(id : String, error : String) : Nil
  end

  def mark_dead(id : String, error : String) : Nil
  end

  def retry_failed(id : String) : Nil
  end

  def dead_jobs : Array(Amber::Jobs::JobEnvelope)
    [] of Amber::Jobs::JobEnvelope
  end

  def all_jobs : Array(Amber::Jobs::JobEnvelope)
    [] of Amber::Jobs::JobEnvelope
  end
end

describe "Amber::Jobs.register" do
  it "registers a job declared inside a module under the name its envelope records" do
    Amber::Jobs.adapter = Amber::Jobs::MemoryQueueAdapter.new
    envelope = JobsSpecBilling::NamespacedChargeJob.new(amount_in_cents: 100).enqueue

    envelope.job_class.should eq("JobsSpecBilling::NamespacedChargeJob")
    job = Amber::Jobs.deserialize(envelope.job_class, envelope.payload)
    job.should be_a(JobsSpecBilling::NamespacedChargeJob)
    if charge = job.as?(JobsSpecBilling::NamespacedChargeJob)
      charge.amount_in_cents.should eq(100)
    end
  end
end

describe "Amber::Jobs::Job#enqueue entry point" do
  it "hands an immediate job to the adapter's enqueue" do
    spy = EntryPointSpyAdapter.new
    Amber::Jobs.adapter = spy

    SimpleTestJob.new(name: "now").enqueue

    spy.list_of_enqueued.size.should eq(1)
    spy.list_of_scheduled.size.should eq(0)
  end

  it "hands a delayed job to the adapter's schedule with its run time" do
    spy = EntryPointSpyAdapter.new
    Amber::Jobs.adapter = spy

    before = Time.utc
    SimpleTestJob.new(name: "later").enqueue(delay: 5.minutes)

    spy.list_of_enqueued.size.should eq(0)
    spy.list_of_scheduled.size.should eq(1)
    _, run_at = spy.list_of_scheduled.first
    run_at.should be_close(before + 5.minutes, 1.second)
  end
end

describe "Amber::Jobs default retry backoff" do
  it "doubles through attempt 20, the cap" do
    SimpleTestJob.retry_backoff(19).should eq((2_i64 ** 19).seconds)
    SimpleTestJob.retry_backoff(20).should eq((2_i64 ** 20).seconds)
  end

  it "waits 2^20 seconds (about 12 days) at attempt 21 and beyond" do
    SimpleTestJob.retry_backoff(21).should eq((2_i64 ** 20).seconds)
    SimpleTestJob.retry_backoff(64).should eq((2_i64 ** 20).seconds)
  end

  it "stays bounded at attempt 31, where 2^31 overflowed an Int32" do
    SimpleTestJob.retry_backoff(31).should eq((2_i64 ** 20).seconds)
    Amber::Jobs.retry_backoff("UnregisteredJob", 31).should eq((2_i64 ** 20).seconds)
  end
end
