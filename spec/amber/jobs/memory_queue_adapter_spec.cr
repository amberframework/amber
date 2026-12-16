require "../../spec_helper"

describe Amber::Jobs::MemoryQueueAdapter do
  describe "#enqueue and #dequeue" do
    it "enqueues and dequeues a job from the default queue" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "TestJob",
        payload: "{}",
        queue: "default"
      )

      adapter.enqueue(envelope)
      adapter.size("default").should eq(1)

      dequeued = adapter.dequeue("default")
      dequeued.should_not be_nil
      dequeued.not_nil!.id.should eq(envelope.id)
      adapter.size("default").should eq(0)
    end

    it "returns nil when dequeuing from an empty queue" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new

      adapter.dequeue("default").should be_nil
    end

    it "returns nil when dequeuing from a non-existent queue" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new

      adapter.dequeue("non_existent").should be_nil
    end

    it "dequeues in FIFO order" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new

      envelope_a = Amber::Jobs::JobEnvelope.new(job_class: "JobA", payload: "{}")
      envelope_b = Amber::Jobs::JobEnvelope.new(job_class: "JobB", payload: "{}")
      envelope_c = Amber::Jobs::JobEnvelope.new(job_class: "JobC", payload: "{}")

      adapter.enqueue(envelope_a)
      adapter.enqueue(envelope_b)
      adapter.enqueue(envelope_c)

      adapter.dequeue("default").not_nil!.id.should eq(envelope_a.id)
      adapter.dequeue("default").not_nil!.id.should eq(envelope_b.id)
      adapter.dequeue("default").not_nil!.id.should eq(envelope_c.id)
    end
  end

  describe "multiple queues" do
    it "keeps queues separate" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new

      default_job = Amber::Jobs::JobEnvelope.new(job_class: "DefaultJob", payload: "{}", queue: "default")
      critical_job = Amber::Jobs::JobEnvelope.new(job_class: "CriticalJob", payload: "{}", queue: "critical")

      adapter.enqueue(default_job)
      adapter.enqueue(critical_job)

      adapter.size("default").should eq(1)
      adapter.size("critical").should eq(1)

      dequeued_critical = adapter.dequeue("critical")
      dequeued_critical.not_nil!.job_class.should eq("CriticalJob")

      dequeued_default = adapter.dequeue("default")
      dequeued_default.not_nil!.job_class.should eq("DefaultJob")
    end
  end

  describe "#schedule" do
    it "schedules a job for future execution" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      future_time = Time.utc + 1.hour

      adapter.schedule(envelope, at: future_time)

      # Should not be available in the immediate queue
      adapter.dequeue("default").should be_nil
      adapter.scheduled_size.should eq(1)
    end

    it "promotes scheduled jobs when their time arrives" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")

      # Schedule in the past so it will be immediately promoted
      past_time = Time.utc - 1.second
      adapter.schedule(envelope, at: past_time)

      # Dequeue triggers promotion
      dequeued = adapter.dequeue("default")
      dequeued.should_not be_nil
      dequeued.not_nil!.id.should eq(envelope.id)
    end
  end

  describe "delayed enqueue" do
    it "places future-scheduled envelopes in the scheduled set" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      future_time = Time.utc + 30.minutes
      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "TestJob",
        payload: "{}",
        scheduled_at: future_time
      )

      adapter.enqueue(envelope)

      adapter.size("default").should eq(0)
      adapter.scheduled_size.should eq(1)
    end

    it "places past-scheduled envelopes directly in the queue" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "TestJob",
        payload: "{}",
        scheduled_at: Time.utc - 1.second
      )

      adapter.enqueue(envelope)

      adapter.size("default").should eq(1)
      adapter.scheduled_size.should eq(0)
    end
  end

  describe "#size" do
    it "returns the number of pending jobs in a queue" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new

      adapter.size("default").should eq(0)

      3.times do |i|
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "Job#{i}", payload: "{}"))
      end

      adapter.size("default").should eq(3)
    end

    it "returns 0 for non-existent queues" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new

      adapter.size("non_existent").should eq(0)
    end
  end

  describe "#clear" do
    it "removes all jobs from a queue" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new

      3.times do |i|
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "Job#{i}", payload: "{}"))
      end

      adapter.size("default").should eq(3)
      adapter.clear("default")
      adapter.size("default").should eq(0)
    end

    it "also clears scheduled jobs for the queue" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "TestJob",
        payload: "{}",
        scheduled_at: Time.utc + 1.hour
      )

      adapter.enqueue(envelope)
      adapter.scheduled_size.should eq(1)

      adapter.clear("default")
      adapter.scheduled_size.should eq(0)
    end

    it "does not affect other queues" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new

      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "DefaultJob", payload: "{}", queue: "default"))
      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "CriticalJob", payload: "{}", queue: "critical"))

      adapter.clear("default")

      adapter.size("default").should eq(0)
      adapter.size("critical").should eq(1)
    end
  end

  describe "#mark_completed" do
    it "marks a job as completed" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      adapter.enqueue(envelope)
      adapter.dequeue("default")

      adapter.mark_completed(envelope.id)
      adapter.completed_size.should eq(1)
    end
  end

  describe "#mark_failed" do
    it "marks a job as failed with an error message" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      adapter.enqueue(envelope)
      adapter.dequeue("default")

      adapter.mark_failed(envelope.id, "Something went wrong")
      adapter.failed_size.should eq(1)
    end
  end

  describe "#retry_failed" do
    it "re-enqueues a failed job" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      adapter.enqueue(envelope)
      adapter.dequeue("default")

      adapter.mark_failed(envelope.id, "Timeout")
      adapter.failed_size.should eq(1)
      adapter.size("default").should eq(0)

      adapter.retry_failed(envelope.id)
      adapter.failed_size.should eq(0)
      adapter.size("default").should eq(1)
    end

    it "is a no-op for non-existent job IDs" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new

      # Should not raise
      adapter.retry_failed("non_existent_id")
    end
  end

  describe "#mark_dead and #dead_jobs" do
    it "marks a job as dead and includes it in dead_jobs" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      adapter.enqueue(envelope)
      adapter.dequeue("default")

      adapter.mark_dead(envelope.id, "Max retries exceeded")
      adapter.dead_size.should eq(1)

      dead = adapter.dead_jobs
      dead.size.should eq(1)
      dead.first.id.should eq(envelope.id)
      dead.first.status.should eq(Amber::Jobs::JobEnvelope::Status::Dead)
    end
  end

  describe "#all_jobs" do
    it "returns all tracked job envelopes" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new

      3.times do |i|
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "Job#{i}", payload: "{}"))
      end

      adapter.all_jobs.size.should eq(3)
    end
  end

  describe "#close" do
    it "clears all data" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new

      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
      adapter.all_jobs.size.should eq(1)

      adapter.close
      adapter.all_jobs.size.should eq(0)
      adapter.size("default").should eq(0)
    end
  end

  describe "thread safety" do
    it "handles concurrent enqueue and dequeue from multiple fibers" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      channel = Channel(Nil).new
      job_count = 100

      # Enqueue from multiple fibers concurrently
      job_count.times do |i|
        spawn do
          adapter.enqueue(Amber::Jobs::JobEnvelope.new(
            job_class: "ConcurrentJob#{i}",
            payload: "{}",
            queue: "default"
          ))
          channel.send(nil)
        end
      end

      job_count.times { channel.receive }

      adapter.size("default").should eq(job_count)

      # Dequeue from multiple fibers concurrently
      dequeued_count = Atomic(Int32).new(0)
      job_count.times do
        spawn do
          if adapter.dequeue("default")
            dequeued_count.add(1)
          end
          channel.send(nil)
        end
      end

      job_count.times { channel.receive }

      dequeued_count.get.should eq(job_count)
      adapter.size("default").should eq(0)
    end
  end
end

describe "Amber::Jobs::MemoryQueueAdapter tracked state" do
  it "shows a job marked failed as Failed with its error in all_jobs" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
    adapter.enqueue(envelope)
    adapter.dequeue("default")

    adapter.mark_failed(envelope.id, "Timeout")

    tracked = adapter.all_jobs.first
    tracked.status.should eq(Amber::Jobs::JobEnvelope::Status::Failed)
    tracked.last_error.should eq("Timeout")
  end

  it "shows a job marked dead as Dead with its error in all_jobs" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
    adapter.enqueue(envelope)
    adapter.dequeue("default")

    adapter.mark_dead(envelope.id, "Max retries exceeded")

    tracked = adapter.all_jobs.first
    tracked.status.should eq(Amber::Jobs::JobEnvelope::Status::Dead)
    tracked.last_error.should eq("Max retries exceeded")
  end

  it "shows a job marked completed as Completed in all_jobs" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
    adapter.enqueue(envelope)
    adapter.dequeue("default")

    adapter.mark_completed(envelope.id)

    adapter.all_jobs.first.status.should eq(Amber::Jobs::JobEnvelope::Status::Completed)
  end

  it "shows a retried failed job as Pending in all_jobs and in its queue" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
    adapter.enqueue(envelope)
    adapter.dequeue("default")
    adapter.mark_failed(envelope.id, "Timeout")

    adapter.retry_failed(envelope.id)

    adapter.all_jobs.first.status.should eq(Amber::Jobs::JobEnvelope::Status::Pending)
    if queued = adapter.dequeue("default")
      queued.status.should eq(Amber::Jobs::JobEnvelope::Status::Pending)
    else
      fail "the retried job was not back in its queue"
    end
  end
end

# Dequeues the only job in "default" and yields it, as a worker would run it.
private def with_running_job(adapter : Amber::Jobs::MemoryQueueAdapter, & : Amber::Jobs::JobEnvelope ->) : Nil
  adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
  if running = adapter.dequeue("default")
    yield running
  else
    fail "the job was not in its queue"
  end
end

describe "Amber::Jobs::MemoryQueueAdapter and a job dropped while it ran" do
  it "does not bring back a job dropped by close when the worker records it completed" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    with_running_job(adapter) do |running|
      adapter.close

      adapter.record_completed_job(running)

      adapter.all_jobs.size.should eq(0)
      adapter.completed_size.should eq(0)
    end
  end

  it "does not bring back a job dropped by close when the worker records it dead" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    with_running_job(adapter) do |running|
      adapter.close

      adapter.record_dead_job(running, "boom")

      adapter.all_jobs.size.should eq(0)
      adapter.dead_size.should eq(0)
    end
  end

  it "still records a running job that clear left tracked" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    with_running_job(adapter) do |running|
      adapter.clear("default")

      adapter.record_completed_job(running)

      adapter.completed_size.should eq(1)
    end
  end
end

# Enqueues a job on *adapter*, takes it as a worker would and records it
# completed (or, with *dies*, dead). Returns its id.
private def finish_retention_job(adapter : Amber::Jobs::MemoryQueueAdapter, dies : Bool = false) : String
  adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "RetentionJob", payload: "{}"))
  envelope = adapter.dequeue("default") || raise "the job just enqueued was not dequeued"
  if dies
    adapter.record_dead_job(envelope, "boom")
  else
    adapter.record_completed_job(envelope)
  end
  envelope.id
end

# The ids of every job *adapter* still tracks.
private def tracked_job_ids(adapter : Amber::Jobs::MemoryQueueAdapter) : Array(String)
  adapter.all_jobs.map(&.id)
end

describe "Amber::Jobs::MemoryQueueAdapter retention" do
  describe ".new" do
    it "keeps 1000 completed and 1000 dead jobs by default" do
      Amber::Jobs::MemoryQueueAdapter.new.max_retained_jobs.should eq 1_000_u16
    end

    context "at the boundary: 1 and 10000 retained jobs" do
      it "accepts both" do
        Amber::Jobs::MemoryQueueAdapter.new(1_u16).max_retained_jobs.should eq 1_u16
        Amber::Jobs::MemoryQueueAdapter.new(Amber::Jobs::MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT).max_retained_jobs.should eq 10_000_u16
      end
    end

    context "just past the boundary: 0 and 10001 retained jobs" do
      it "raises ArgumentError naming the limit" do
        expect_raises(ArgumentError, "max_retained_jobs must be between 1 and 10000, got 0") do
          Amber::Jobs::MemoryQueueAdapter.new(0_u16)
        end
        expect_raises(ArgumentError, "max_retained_jobs must be between 1 and 10000, got 10001") do
          Amber::Jobs::MemoryQueueAdapter.new(10_001_u16)
        end
      end
    end
  end

  describe "#record_completed_job" do
    it "keeps a completed job" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(3_u16)
      id = finish_retention_job(adapter)
      adapter.completed_size.should eq 1
      tracked_job_ids(adapter).should eq [id]
    end

    context "at the boundary: as many completed jobs as the cap" do
      it "keeps every one" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(3_u16)
        ids = Array.new(3) { finish_retention_job(adapter) }
        adapter.completed_size.should eq 3
        tracked_job_ids(adapter).should eq ids
      end
    end

    context "just past the boundary: one more completed job than the cap" do
      it "forgets the oldest completed job everywhere and keeps the newest" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(3_u16)
        ids = Array.new(4) { finish_retention_job(adapter) }
        adapter.completed_size.should eq 3
        tracked_job_ids(adapter).should eq ids[1..]
        tracked_job_ids(adapter).should_not contain ids.first
      end

      it "keeps a dropped job in all_jobs while the dead jobs still hold it" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(1_u16)
        both = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
        adapter.enqueue(both)
        adapter.dequeue("default")
        adapter.mark_completed(both.id)
        adapter.mark_dead(both.id, "boom")
        later_id = finish_retention_job(adapter)
        adapter.completed_size.should eq 1
        tracked_job_ids(adapter).should eq [both.id, later_id]
        adapter.dead_jobs.map(&.id).should eq [both.id]
      end

      it "counts a job completed again as the newest, so the next one past the cap drops another" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(2_u16)
        first = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
        adapter.enqueue(first)
        adapter.dequeue("default")
        adapter.record_completed_job(first)
        second_id = finish_retention_job(adapter)
        adapter.record_completed_job(first)
        third_id = finish_retention_job(adapter)
        adapter.completed_size.should eq 2
        tracked_job_ids(adapter).should contain first.id
        tracked_job_ids(adapter).should contain third_id
        tracked_job_ids(adapter).should_not contain second_id
      end

      it "leaves pending jobs and dead jobs alone" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(3_u16)
        dead_id = finish_retention_job(adapter, dies: true)
        pending = Amber::Jobs::JobEnvelope.new(job_class: "PendingJob", payload: "{}", queue: "later")
        adapter.enqueue(pending)
        4.times { finish_retention_job(adapter) }
        adapter.completed_size.should eq 3
        adapter.dead_size.should eq 1
        adapter.size("later").should eq 1
        tracked_job_ids(adapter).should contain dead_id
        tracked_job_ids(adapter).should contain pending.id
      end
    end
  end

  describe "#record_dead_job" do
    it "keeps a dead job" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(3_u16)
      id = finish_retention_job(adapter, dies: true)
      adapter.dead_jobs.map(&.id).should eq [id]
    end

    context "at the boundary: as many dead jobs as the cap" do
      it "keeps every one" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(3_u16)
        ids = Array.new(3) { finish_retention_job(adapter, dies: true) }
        adapter.dead_size.should eq 3
        adapter.dead_jobs.map(&.id).should eq ids
      end
    end

    context "just past the boundary: one more dead job than the cap" do
      it "forgets the oldest dead job everywhere and keeps the newest" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(3_u16)
        ids = Array.new(4) { finish_retention_job(adapter, dies: true) }
        adapter.dead_size.should eq 3
        adapter.dead_jobs.map(&.id).should eq ids[1..]
        tracked_job_ids(adapter).should eq ids[1..]
        adapter.dead_jobs.map(&.id).should_not contain ids.first
      end

      it "counts a job that dies again as the newest, so the next one past the cap drops another" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(2_u16)
        first = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
        adapter.enqueue(first)
        adapter.dequeue("default")
        adapter.record_dead_job(first, "boom")
        second_id = finish_retention_job(adapter, dies: true)
        adapter.record_dead_job(first, "boom again")
        third_id = finish_retention_job(adapter, dies: true)
        adapter.dead_jobs.map(&.id).should contain first.id
        adapter.dead_jobs.map(&.id).should contain third_id
        adapter.dead_jobs.map(&.id).should_not contain second_id
      end
    end
  end

  describe "#mark_completed" do
    it "marks a tracked job completed" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(1_u16)
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      adapter.enqueue(envelope)
      adapter.mark_completed(envelope.id)
      adapter.completed_size.should eq 1
    end

    context "at the boundary: a cap of 1 and one completed job" do
      it "keeps it" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(1_u16)
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
        adapter.enqueue(envelope)
        adapter.mark_completed(envelope.id)
        tracked_job_ids(adapter).should contain envelope.id
      end
    end

    context "just past the boundary: a cap of 1 and a second completed job" do
      it "forgets the first" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(1_u16)
        first = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
        second = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
        adapter.enqueue(first)
        adapter.enqueue(second)
        adapter.dequeue("default")
        adapter.dequeue("default")
        adapter.mark_completed(first.id)
        adapter.mark_completed(second.id)
        adapter.completed_size.should eq 1
        tracked_job_ids(adapter).should eq [second.id]
        tracked_job_ids(adapter).should_not contain first.id
      end
    end
  end

  describe "#mark_dead" do
    it "marks a tracked job dead" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(1_u16)
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      adapter.enqueue(envelope)
      adapter.mark_dead(envelope.id, "boom")
      adapter.dead_jobs.map(&.id).should eq [envelope.id]
    end

    context "at the boundary: a cap of 1 and one dead job" do
      it "keeps it" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(1_u16)
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
        adapter.enqueue(envelope)
        adapter.mark_dead(envelope.id, "boom")
        adapter.dead_size.should eq 1
      end
    end

    context "just past the boundary: a cap of 1 and a second dead job" do
      it "forgets the first" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(1_u16)
        first = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
        second = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
        adapter.enqueue(first)
        adapter.enqueue(second)
        adapter.dequeue("default")
        adapter.dequeue("default")
        adapter.mark_dead(first.id, "boom")
        adapter.mark_dead(second.id, "boom")
        adapter.dead_jobs.map(&.id).should eq [second.id]
        tracked_job_ids(adapter).should eq [second.id]
        adapter.dead_jobs.map(&.id).should_not contain first.id
      end
    end
  end
end
