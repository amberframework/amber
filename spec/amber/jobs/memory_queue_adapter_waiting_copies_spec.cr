require "../../spec_helper"

# Reads how many jobs have a waiting copy on record, which no public method
# shows: the record keeps one entry per job waiting to run, so a cleared
# queue must leave none behind (#2216).
private class WaitingCopiesMemoryAdapter < Amber::Jobs::MemoryQueueAdapter
  def waiting_count : UInt32
    @waiting_copy_by_id.size.to_u32
  end
end

private def pending_limit_message(cap : UInt32, refused : Amber::Jobs::JobEnvelope) : String
  "The memory job adapter already holds #{cap} pending jobs (max_pending_jobs), so it refused #{refused.job_class} job #{refused.id}"
end

describe "Amber::Jobs::MemoryQueueAdapter waiting copies (#2216)" do
  describe "#clear" do
    it "forgets the waiting copies of the queue it clears" do
      adapter = WaitingCopiesMemoryAdapter.new
      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "QueuedJob", payload: "{}"))
      adapter.schedule(Amber::Jobs::JobEnvelope.new(job_class: "ScheduledJob", payload: "{}"), 1.hour.from_now)
      adapter.clear("default")

      adapter.waiting_count.should eq 0_u32
    end

    context "at the boundary: another queue's job waits" do
      it "keeps that job's waiting copy" do
        adapter = WaitingCopiesMemoryAdapter.new
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "QueuedJob", payload: "{}"))
        other = Amber::Jobs::JobEnvelope.new(job_class: "OtherQueueJob", payload: "{}", queue: "other")
        adapter.enqueue(other)
        adapter.clear("default")

        adapter.waiting_count.should eq 1_u32
        adapter.dequeue("other").try(&.id).should eq other.id
        adapter.waiting_count.should eq 0_u32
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

        adapter.waiting_count.should eq 1_u32
      end
    end
  end

  describe "#close" do
    it "forgets every waiting copy, queued and scheduled" do
      adapter = WaitingCopiesMemoryAdapter.new
      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "QueuedJob", payload: "{}"))
      adapter.schedule(Amber::Jobs::JobEnvelope.new(job_class: "ScheduledJob", payload: "{}"), 1.hour.from_now)
      adapter.close

      adapter.waiting_count.should eq 0_u32
    end

    context "at the boundary: nothing waiting" do
      it "leaves the record empty, and a job enqueued after it is recorded" do
        adapter = WaitingCopiesMemoryAdapter.new
        adapter.close
        adapter.waiting_count.should eq 0_u32
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "LaterJob", payload: "{}"))

        adapter.waiting_count.should eq 1_u32
      end
    end

    context "just past the boundary: the pending cap reached before close" do
      it "lets one job in after it and refuses a second" do
        adapter = WaitingCopiesMemoryAdapter.new(max_pending_jobs: 1_u32)
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "QueuedJob", payload: "{}"))
        adapter.close
        adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "NextJob", payload: "{}"))
        refused = Amber::Jobs::JobEnvelope.new(job_class: "RefusedJob", payload: "{}")
        error = expect_raises(Amber::Jobs::PendingJobsLimitError) { adapter.enqueue(refused) }
        error.message.should eq pending_limit_message(1_u32, refused)

        adapter.waiting_count.should eq 1_u32
      end
    end
  end
end
