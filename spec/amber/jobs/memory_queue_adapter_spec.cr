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

# Enqueues a job and marks it failed without running it, as a caller of the
# public API does. Returns its id.
private def fail_retention_job(adapter : Amber::Jobs::MemoryQueueAdapter) : String
  envelope = Amber::Jobs::JobEnvelope.new(job_class: "RetentionJob", payload: "{}")
  adapter.enqueue(envelope)
  adapter.dequeue("default") || raise "the job just enqueued was not dequeued"
  adapter.mark_failed(envelope.id, "boom")
  envelope.id
end

describe "Amber::Jobs::MemoryQueueAdapter failed-job retention (#2159)" do
  describe "#mark_failed" do
    it "keeps a failed job with its error" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(3_u16)
      id = fail_retention_job(adapter)
      adapter.failed_size.should eq 1
      adapter.all_jobs.find! { |job| job.id == id }.last_error.should eq "boom"
    end

    context "at the boundary: as many failed jobs as max_retained_jobs" do
      it "keeps every one" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(3_u16)
        ids = Array.new(3) { fail_retention_job(adapter) }
        adapter.failed_size.should eq 3
        tracked_job_ids(adapter).should eq ids
      end
    end

    context "just past the boundary: one more failed job than max_retained_jobs" do
      it "forgets the job failed longest ago everywhere and keeps the newest" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(3_u16)
        ids = Array.new(4) { fail_retention_job(adapter) }
        adapter.failed_size.should eq 3
        tracked_job_ids(adapter).should eq ids[1..]
        adapter.retry_failed(ids.first)
        adapter.size("default").should eq 0
      end

      it "counts a job failed again as the newest, so the next one past the cap drops another" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(2_u16)
        first_id = fail_retention_job(adapter)
        second_id = fail_retention_job(adapter)
        adapter.mark_failed(first_id, "boom again")
        third_id = fail_retention_job(adapter)
        adapter.failed_size.should eq 2
        tracked_job_ids(adapter).should eq [first_id, third_id]
        tracked_job_ids(adapter).should_not contain second_id
      end

      it "leaves completed and dead jobs alone" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(1_u16)
        completed_id = finish_retention_job(adapter)
        dead_id = finish_retention_job(adapter, dies: true)
        2.times { fail_retention_job(adapter) }
        adapter.failed_size.should eq 1
        adapter.completed_size.should eq 1
        adapter.dead_size.should eq 1
        tracked_job_ids(adapter).should contain completed_id
        tracked_job_ids(adapter).should contain dead_id
      end
    end
  end

  # The guard in `forget_oldest_past_the_cap` keeps a dropped job tracked
  # while another finished collection holds it; one example per test.
  describe "a job held in two collections when one cap drops it" do
    it "stays in all_jobs while the completed jobs hold it (failed cap drops it)" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(1_u16)
      both_id = finish_retention_job(adapter)
      adapter.mark_failed(both_id, "boom")
      fail_retention_job(adapter)
      adapter.failed_size.should eq 1
      adapter.completed_size.should eq 1
      tracked_job_ids(adapter).should contain both_id
    end

    it "stays in all_jobs while the failed jobs hold it (completed cap drops it)" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(1_u16)
      both_id = finish_retention_job(adapter)
      adapter.mark_failed(both_id, "boom")
      later_id = finish_retention_job(adapter)
      adapter.completed_size.should eq 1
      adapter.failed_size.should eq 1
      tracked_job_ids(adapter).should eq [both_id, later_id]
    end

    it "stays in all_jobs while the dead jobs hold it (failed cap drops it)" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(1_u16)
      both_id = fail_retention_job(adapter)
      adapter.mark_dead(both_id, "boom")
      adapter.mark_failed(both_id, "boom")
      fail_retention_job(adapter)
      adapter.failed_size.should eq 1
      adapter.dead_jobs.map(&.id).should eq [both_id]
      tracked_job_ids(adapter).should contain both_id
    end
  end
end

# The message `PendingJobsLimitError` carries for a cap of *cap* and *refused*.
private def pending_limit_message(cap : UInt32, refused : Amber::Jobs::JobEnvelope) : String
  "The memory job adapter already holds #{cap} pending jobs (max_pending_jobs), so it refused #{refused.job_class} job #{refused.id}"
end

describe "Amber::Jobs::MemoryQueueAdapter pending-job cap (#2159)" do
  describe ".new" do
    it "lets 100000 jobs wait by default" do
      Amber::Jobs::MemoryQueueAdapter.new.max_pending_jobs.should eq 100_000_u32
    end

    context "at the boundary: 1 and 1000000 pending jobs" do
      it "accepts both" do
        Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32).max_pending_jobs.should eq 1_u32
        Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_000_000_u32).max_pending_jobs.should eq 1_000_000_u32
      end
    end

    context "just past the boundary: 0 and 1000001 pending jobs" do
      it "raises ArgumentError with the whole message for 0" do
        error = expect_raises(ArgumentError) { Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 0_u32) }
        error.message.should eq "max_pending_jobs must be between 1 and 1000000, got 0"
      end

      it "raises ArgumentError with the whole message for 1000001" do
        error = expect_raises(ArgumentError) { Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_000_001_u32) }
        error.message.should eq "max_pending_jobs must be between 1 and 1000000, got 1000001"
      end
    end
  end

  describe "#enqueue" do
    it "accepts a job below the cap" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 3_u32)
      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
      adapter.size("default").should eq 1
    end

    context "at the boundary: as many pending jobs as the cap, queued and scheduled together" do
      it "accepts each" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 3_u32)
        adapter.schedule(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"), 1.hour.from_now)
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}", queue: "other"))
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
        (adapter.size("default") + adapter.size("other") + adapter.scheduled_size).should eq 3
      end
    end

    context "just past the boundary: one more pending job than the cap" do
      it "refuses a new job with PendingJobsLimitError and keeps the others" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 3_u32)
        3.times { adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")) }
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(refused) }
        error.message.should eq pending_limit_message(3_u32, refused)
        adapter.size("default").should eq 3
        tracked_job_ids(adapter).should_not contain refused.id
      end

      it "counts scheduled jobs toward the cap" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        adapter.schedule(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"), 1.hour.from_now)
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(refused) }
        error.message.should eq pending_limit_message(1_u32, refused)
      end

      it "refuses the same pending job enqueued again" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        pending = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        adapter.enqueue(pending)
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(pending) }
        error.message.should eq pending_limit_message(1_u32, pending)
        adapter.size("default").should eq 1
      end

      it "refuses a finished job enqueued again" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        finished_id = finish_retention_job(adapter)
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
        finished = adapter.all_jobs.find! { |job| job.id == finished_id }
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(finished) }
        error.message.should eq pending_limit_message(1_u32, finished)
      end

      it "accepts a new job again once a worker takes one" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 3_u32)
        3.times { adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")) }
        adapter.dequeue("default")
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
        adapter.size("default").should eq 3
      end
    end
  end

  describe "#retry_failed" do
    it "puts a failed job back in its queue below the cap" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
      failed_id = fail_retention_job(adapter)
      adapter.retry_failed(failed_id)
      adapter.size("default").should eq 1
      adapter.failed_size.should eq 0
    end

    context "at the boundary: one place left under the cap" do
      it "fills it" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 2_u32)
        failed_id = fail_retention_job(adapter)
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
        adapter.retry_failed(failed_id)
        adapter.size("default").should eq 2
      end
    end

    context "just past the boundary: no place left under the cap" do
      it "raises PendingJobsLimitError and keeps the job failed" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        failed_id = fail_retention_job(adapter)
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
        failed = adapter.all_jobs.find! { |job| job.id == failed_id }
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.retry_failed(failed_id) }
        error.message.should eq pending_limit_message(1_u32, failed)
        adapter.failed_size.should eq 1
        adapter.size("default").should eq 1
      end
    end
  end

  describe "#dequeue" do
    it "hands out the next job and frees its place under the cap" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
      first = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      adapter.enqueue(first)
      adapter.dequeue("default").try(&.id).should eq first.id
      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
      adapter.size("default").should eq 1
    end

    context "at the boundary: a dequeue from a full adapter" do
      it "makes room for exactly one more job" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 2_u32)
        2.times { adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")) }
        adapter.dequeue("default")
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(refused) }
        error.message.should eq pending_limit_message(2_u32, refused)
      end
    end

    context "just past the boundary: a dequeue from a queue with nothing ready" do
      it "returns nil and frees no place" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        adapter.schedule(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"), 1.hour.from_now)
        adapter.dequeue("default").should be_nil
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(refused) }
        error.message.should eq pending_limit_message(1_u32, refused)
      end
    end

    context "at the boundary: as many jobs running as the cap" do
      it "remembers each, so each worker's retry is let in past the cap" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 2_u32)
        first = Amber::Jobs::JobEnvelope.new(job_class: "FirstJob", payload: "{}")
        second = Amber::Jobs::JobEnvelope.new(job_class: "SecondJob", payload: "{}")
        adapter.enqueue(first)
        adapter.enqueue(second)
        2.times { adapter.dequeue("default") }
        2.times { adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")) }
        adapter.schedule(first, 1.minute.from_now)
        adapter.schedule(second, 1.minute.from_now)
        adapter.scheduled_size.should eq 2
        adapter.size("default").should eq 2
      end
    end

    context "just past the boundary: one more job running than the cap" do
      it "forgets the oldest running job, so its retry is refused like a new job" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 2_u32)
        oldest = Amber::Jobs::JobEnvelope.new(job_class: "OldestJob", payload: "{}")
        second = Amber::Jobs::JobEnvelope.new(job_class: "SecondJob", payload: "{}")
        third = Amber::Jobs::JobEnvelope.new(job_class: "ThirdJob", payload: "{}")
        adapter.enqueue(oldest)
        adapter.enqueue(second)
        2.times { adapter.dequeue("default") }
        adapter.enqueue(third)
        adapter.dequeue("default")
        2.times { adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")) }
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.schedule(oldest, 1.minute.from_now) }
        error.message.should eq pending_limit_message(2_u32, oldest)
        adapter.schedule(second, 1.minute.from_now)
        adapter.schedule(third, 1.minute.from_now)
        adapter.scheduled_size.should eq 2
      end
    end
  end

  describe "#schedule" do
    it "accepts a job below the cap" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 3_u32)
      adapter.schedule(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"), 1.hour.from_now)
      adapter.scheduled_size.should eq 1
    end

    context "at the boundary: as many scheduled jobs as the cap" do
      it "accepts each" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 3_u32)
        3.times { adapter.schedule(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"), 1.hour.from_now) }
        adapter.scheduled_size.should eq 3
      end
    end

    context "just past the boundary: one more pending job than the cap" do
      it "refuses a new job with PendingJobsLimitError" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 3_u32)
        3.times { adapter.schedule(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"), 1.hour.from_now) }
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.schedule(refused, 1.hour.from_now) }
        error.message.should eq pending_limit_message(3_u32, refused)
        adapter.scheduled_size.should eq 3
      end

      it "accepts a worker's retry of a job it already tracks" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 3_u32)
        running = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
        adapter.enqueue(running)
        adapter.dequeue("default")
        3.times { adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")) }
        adapter.schedule(running, 1.minute.from_now)
        adapter.scheduled_size.should eq 1
        adapter.size("default").should eq 3
      end

      it "refuses a job marked failed after dequeue like a new job" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        failed = Amber::Jobs::JobEnvelope.new(job_class: "FailedJob", payload: "{}")
        adapter.enqueue(failed)
        adapter.dequeue("default")
        adapter.mark_failed(failed.id, "boom")
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.schedule(failed, 1.minute.from_now) }
        error.message.should eq pending_limit_message(1_u32, failed)
      end

      it "refuses a job recorded dead after dequeue like a new job" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        dead = Amber::Jobs::JobEnvelope.new(job_class: "DeadJob", payload: "{}")
        adapter.enqueue(dead)
        adapter.dequeue("default")
        adapter.record_dead_job(dead, "boom")
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.schedule(dead, 1.minute.from_now) }
        error.message.should eq pending_limit_message(1_u32, dead)
        adapter.scheduled_size.should eq 0
      end

      it "lets a worker's retry in once, then refuses it like a new job" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        running = Amber::Jobs::JobEnvelope.new(job_class: "RetriedJob", payload: "{}")
        adapter.enqueue(running)
        adapter.dequeue("default")
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}"))
        adapter.schedule(running, 1.minute.from_now)
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.schedule(running, 2.minutes.from_now) }
        error.message.should eq pending_limit_message(1_u32, running)
        adapter.scheduled_size.should eq 1
      end
    end
  end
end

# The ids `dequeue` hands out from "default" after every due job is promoted.
private def dequeued_ids(adapter : Amber::Jobs::MemoryQueueAdapter) : Array(String)
  adapter.promote_due_jobs
  list_of_ids = [] of String
  while envelope = adapter.dequeue("default")
    list_of_ids << envelope.id
  end
  list_of_ids
end

# A job envelope stored with `schedule` at *at*, never taken.
private def scheduled_copy(adapter : Amber::Jobs::MemoryQueueAdapter, job_class : String, at : Time) : Amber::Jobs::JobEnvelope
  envelope = Amber::Jobs::JobEnvelope.new(job_class: job_class, payload: "{}")
  adapter.schedule(envelope, at)
  envelope
end

# A memory adapter whose promotion clock runs `clock_offset` ahead of the
# wall clock, so a spec can promote a job and then step the clock back.
private class ClockSteppingMemoryAdapter < Amber::Jobs::MemoryQueueAdapter
  property clock_offset : Time::Span = Time::Span.zero

  private def current_time : Time
    Time.utc + clock_offset
  end
end

describe "Amber::Jobs::MemoryQueueAdapter a dead job leaves no stored copy (#2196)" do
  describe "#record_dead_job" do
    it "records a job it handed out dead and leaves other scheduled jobs alone" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      other = scheduled_copy(adapter, "OtherJob", 1.hour.from_now)
      taken = Amber::Jobs::JobEnvelope.new(job_class: "TakenJob", payload: "{}")
      adapter.enqueue(taken)
      adapter.dequeue("default")
      adapter.record_dead_job(taken, "boom")

      adapter.dead_jobs.map(&.id).should eq [taken.id]
      adapter.scheduled_size.should eq 1
      adapter.all_jobs.map(&.id).should contain other.id
    end

    context "at the boundary: three stored copies share one scheduled_at" do
      it "takes out only the dead job, first, middle or last among them" do
        at = 1.hour.ago
        3.times do |dead_position|
          adapter = Amber::Jobs::MemoryQueueAdapter.new
          list_of_copies = (0..2).map { |position| scheduled_copy(adapter, "SameTimeJob#{position}", at) }
          dead = list_of_copies[dead_position]
          adapter.record_dead_job(dead, "boom")

          adapter.scheduled_size.should eq 2
          adapter.dead_jobs.map(&.id).should eq [dead.id]
          dequeued_ids(adapter).sort.should eq list_of_copies.reject(dead).map(&.id).sort
        end
      end
    end

    context "just past the boundary: neighbors one nanosecond earlier and later, and a copy already queued" do
      it "leaves both neighbors scheduled" do
        at = 1.hour.ago
        adapter = Amber::Jobs::MemoryQueueAdapter.new
        earlier = scheduled_copy(adapter, "EarlierJob", at - 1.nanosecond)
        dead = scheduled_copy(adapter, "DeadJob", at)
        later = scheduled_copy(adapter, "LaterJob", at + 1.nanosecond)
        adapter.record_dead_job(dead, "boom")

        adapter.scheduled_size.should eq 2
        dequeued_ids(adapter).should eq [earlier.id, later.id]
      end

      it "takes a due copy out of its queue, so its place counts free" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        due = scheduled_copy(adapter, "DueJob", Time.utc - 1.second)
        adapter.promote_due_jobs
        adapter.size("default").should eq 1
        adapter.record_dead_job(due, "boom")

        adapter.size("default").should eq 0
        adapter.dequeue("default").should be_nil
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "NextJob", payload: "{}"))
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(refused) }
        error.message.should eq pending_limit_message(1_u32, refused)
      end

      it "takes a copy out of its queue after the clock stepped back to before its time" do
        adapter = ClockSteppingMemoryAdapter.new
        promoted = scheduled_copy(adapter, "PromotedJob", 1.hour.from_now)
        adapter.clock_offset = 2.hours
        adapter.promote_due_jobs
        adapter.size("default").should eq 1
        adapter.clock_offset = Time::Span.zero
        adapter.record_dead_job(promoted, "boom")

        adapter.size("default").should eq 0
        adapter.dequeue("default").should be_nil
        adapter.dead_jobs.map(&.id).should eq [promoted.id]
      end
    end
  end

  describe "#mark_dead" do
    it "takes a job waiting in its queue out of it" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      waiting = Amber::Jobs::JobEnvelope.new(job_class: "WaitingJob", payload: "{}")
      adapter.enqueue(waiting)
      adapter.mark_dead(waiting.id, "boom")

      adapter.size("default").should eq 0
      adapter.dead_jobs.map(&.id).should eq [waiting.id]
    end

    context "at the boundary: a scheduled job sharing its time with another" do
      it "takes out only the job marked dead" do
        at = 1.hour.ago
        adapter = Amber::Jobs::MemoryQueueAdapter.new
        kept = scheduled_copy(adapter, "KeptJob", at)
        dead = scheduled_copy(adapter, "DeadJob", at)
        adapter.mark_dead(dead.id, "boom")

        adapter.scheduled_size.should eq 1
        adapter.dead_jobs.map(&.id).should eq [dead.id]
        dequeued_ids(adapter).should eq [kept.id]
      end
    end

    context "just past the boundary: an id the adapter does not hold" do
      it "changes nothing and leaves a later enqueue refused at the cap" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "WaitingJob", payload: "{}"))
        adapter.mark_dead("no-such-id", "boom")

        adapter.size("default").should eq 1
        adapter.dead_size.should eq 0
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(refused) }
        error.message.should eq pending_limit_message(1_u32, refused)
      end
    end
  end
end

# A memory adapter that tells how many jobs have a waiting copy on record.
private class WaitingCopiesMemoryAdapter < Amber::Jobs::MemoryQueueAdapter
  def waiting_count : Int32
    @waiting_copy_by_id.size
  end
end

describe "Amber::Jobs::MemoryQueueAdapter a job waits at most once (#2216)" do
  describe "#schedule" do
    it "takes the job's queued copy out when the same job is scheduled" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TwiceStoredJob", payload: "{}")
      adapter.enqueue(envelope)
      adapter.schedule(envelope, 1.hour.from_now)

      adapter.size("default").should eq 0
      adapter.scheduled_size.should eq 1
    end

    context "at the boundary: the same job scheduled twice, at two times" do
      it "keeps only the later copy, which dequeue hands out once" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "TwiceScheduledJob", payload: "{}")
        adapter.schedule(envelope, 2.hours.ago)
        adapter.schedule(envelope, 1.hour.ago)

        adapter.scheduled_size.should eq 1
        adapter.all_jobs.find! { |job| job.id == envelope.id }.scheduled_at.should be > 90.minutes.ago
        dequeued_ids(adapter).should eq [envelope.id]
      end
    end

    context "just past the boundary: the pending cap already reached" do
      it "refuses to store the job again and leaves its queued copy waiting" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "CappedJob", payload: "{}")
        adapter.enqueue(envelope)
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.schedule(envelope, 1.hour.from_now) }
        error.message.should eq pending_limit_message(1_u32, envelope)

        adapter.scheduled_size.should eq 0
        dequeued_ids(adapter).should eq [envelope.id]
      end
    end
  end

  describe "#enqueue" do
    it "keeps one queued copy of a job enqueued twice" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TwiceQueuedJob", payload: "{}")
      adapter.enqueue(envelope)
      adapter.enqueue(envelope)

      dequeued_ids(adapter).should eq [envelope.id]
    end

    context "at the boundary: a scheduled job enqueued again to run now" do
      it "takes the scheduled copy out" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new
        envelope = scheduled_copy(adapter, "RescheduledJob", 1.hour.from_now)
        adapter.enqueue(envelope)

        adapter.scheduled_size.should eq 0
        dequeued_ids(adapter).should eq [envelope.id]
      end
    end

    context "just past the boundary: two jobs with their own ids" do
      it "keeps both, and refuses a third at a cap of 2" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 2_u32)
        first = Amber::Jobs::JobEnvelope.new(job_class: "FirstJob", payload: "{}")
        second = Amber::Jobs::JobEnvelope.new(job_class: "SecondJob", payload: "{}")
        adapter.enqueue(first)
        adapter.enqueue(second)
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(refused) }
        error.message.should eq pending_limit_message(2_u32, refused)

        dequeued_ids(adapter).should eq [first.id, second.id]
      end
    end
  end

  describe "#record_dead_job" do
    it "leaves nothing to dequeue for a job enqueued and then scheduled" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TwiceStoredJob", payload: "{}")
      adapter.enqueue(envelope)
      adapter.schedule(envelope, 1.hour.ago)
      adapter.record_dead_job(envelope, "boom")

      dequeued_ids(adapter).should be_empty
      adapter.dead_jobs.map(&.id).should eq [envelope.id]
    end

    context "at the boundary: the second copy scheduled for later" do
      it "takes it out of the scheduled list" do
        adapter = WaitingCopiesMemoryAdapter.new
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "LaterRetryJob", payload: "{}")
        adapter.enqueue(envelope)
        adapter.schedule(envelope, 1.hour.from_now)
        adapter.record_dead_job(envelope, "boom")

        adapter.scheduled_size.should eq 0
        adapter.size("default").should eq 0
        adapter.waiting_count.should eq 0
      end
    end

    context "just past the boundary: another job waiting under its own id" do
      it "leaves that job waiting, and its place still counts at the cap" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        dead = Amber::Jobs::JobEnvelope.new(job_class: "DeadJob", payload: "{}")
        adapter.enqueue(dead)
        adapter.dequeue("default")
        kept = Amber::Jobs::JobEnvelope.new(job_class: "KeptJob", payload: "{}")
        adapter.enqueue(kept)
        adapter.record_dead_job(dead, "boom")
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(refused) }
        error.message.should eq pending_limit_message(1_u32, refused)

        dequeued_ids(adapter).should eq [kept.id]
      end
    end
  end

  describe "#mark_dead" do
    it "leaves nothing to dequeue for a job scheduled and then enqueued" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = scheduled_copy(adapter, "TwiceStoredJob", 1.hour.ago)
      adapter.enqueue(envelope)
      adapter.mark_dead(envelope.id, "boom")

      dequeued_ids(adapter).should be_empty
      adapter.dead_jobs.map(&.id).should eq [envelope.id]
    end

    context "at the boundary: the second copy scheduled for later" do
      it "takes it out of the scheduled list" do
        adapter = WaitingCopiesMemoryAdapter.new
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "LaterRetryJob", payload: "{}")
        adapter.enqueue(envelope)
        adapter.schedule(envelope, 1.hour.from_now)
        adapter.mark_dead(envelope.id, "boom")

        adapter.scheduled_size.should eq 0
        adapter.size("default").should eq 0
        adapter.waiting_count.should eq 0
      end
    end

    context "just past the boundary: a job taken by dequeue, with no copy waiting" do
      it "records it dead, and the next job fits under a cap of 1 while a second is refused" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        taken = Amber::Jobs::JobEnvelope.new(job_class: "TakenJob", payload: "{}")
        adapter.enqueue(taken)
        adapter.dequeue("default")
        adapter.mark_dead(taken.id, "boom")
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "NextJob", payload: "{}"))
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(refused) }
        error.message.should eq pending_limit_message(1_u32, refused)

        adapter.dead_jobs.map(&.id).should eq [taken.id]
      end
    end
  end

  describe "#retry_failed" do
    it "keeps one queued copy of a failed job that still waited" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "FailedWaitingJob", payload: "{}")
      adapter.enqueue(envelope)
      adapter.mark_failed(envelope.id, "boom")
      adapter.retry_failed(envelope.id)

      dequeued_ids(adapter).should eq [envelope.id]
    end

    context "at the boundary: a failed job whose copy is still scheduled" do
      it "moves it from the scheduled list to its queue" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new
        envelope = scheduled_copy(adapter, "FailedScheduledJob", 1.hour.from_now)
        adapter.mark_failed(envelope.id, "boom")
        adapter.retry_failed(envelope.id)

        adapter.scheduled_size.should eq 0
        adapter.size("default").should eq 1
      end
    end

    context "just past the boundary: the pending cap already reached" do
      it "refuses the retry and leaves the waiting copy where it was" do
        adapter = Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32)
        envelope = scheduled_copy(adapter, "FailedCappedJob", 1.hour.ago)
        adapter.mark_failed(envelope.id, "boom")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.retry_failed(envelope.id) }
        error.message.should eq pending_limit_message(1_u32, envelope)

        adapter.scheduled_size.should eq 1
        dequeued_ids(adapter).should eq [envelope.id]
      end
    end
  end

  describe "#clear" do
    it "forgets the waiting copies of the queue it clears" do
      adapter = WaitingCopiesMemoryAdapter.new
      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "QueuedJob", payload: "{}"))
      scheduled_copy(adapter, "ScheduledJob", 1.hour.from_now)
      adapter.clear("default")

      adapter.waiting_count.should eq 0
    end

    context "at the boundary: another queue's job waits" do
      it "keeps that job's waiting copy" do
        adapter = WaitingCopiesMemoryAdapter.new
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "QueuedJob", payload: "{}"))
        other = Amber::Jobs::JobEnvelope.new(job_class: "OtherQueueJob", payload: "{}", queue: "other")
        adapter.enqueue(other)
        adapter.clear("default")

        adapter.waiting_count.should eq 1
        adapter.dequeue("other").try(&.id).should eq other.id
        adapter.waiting_count.should eq 0
      end
    end

    context "just past the boundary: a queue with no jobs" do
      it "changes nothing, and the cap still refuses one more job" do
        adapter = WaitingCopiesMemoryAdapter.new(max_pending_jobs: 1_u32)
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "QueuedJob", payload: "{}"))
        adapter.clear("empty")
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(refused) }
        error.message.should eq pending_limit_message(1_u32, refused)

        adapter.waiting_count.should eq 1
      end
    end
  end
end
