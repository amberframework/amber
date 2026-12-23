require "../../spec_helper"
require "../../../src/amber/testing"

# Breaks the dead-job rule: records nothing, so a stored retry stays where
# `schedule` put it.
class KeepsStoredRetryQueueAdapter < Amber::Jobs::MemoryQueueAdapter
  def record_dead_job(envelope : Amber::Jobs::JobEnvelope, error : String) : Nil
  end
end

# Keeps the record_dead_job half of the rule and breaks the mark_dead half:
# a job marked dead by id stays in its queue.
class KeepsQueuedJobQueueAdapter < Amber::Jobs::MemoryQueueAdapter
  def mark_dead(id : String, error : String) : Nil
  end
end

# Keeps the queued half of the mark_dead rule and breaks the scheduled half:
# a job marked dead by id keeps a retry still in the scheduled list.
class MarkDeadKeepsScheduledRetryQueueAdapter < Amber::Jobs::MemoryQueueAdapter
  def mark_dead(id : String, error : String) : Nil
    if scheduled_size > 0
      mark_failed(id, error)
    else
      super
    end
  end
end

# Takes out a due retry when the job is recorded dead and keeps one scheduled
# for later, as a dead record that checks the clock first would.
class KeepsLaterRetryQueueAdapter < Amber::Jobs::MemoryQueueAdapter
  def record_dead_job(envelope : Amber::Jobs::JobEnvelope, error : String) : Nil
    stored = all_jobs.find { |job| job.id == envelope.id }
    if stored && stored.scheduled_at > Time.utc
      mark_failed(envelope.id, error)
    else
      super
    end
  end
end

describe Amber::Testing::QueueAdapterContract do
  describe ".check_dead_jobs_never_run" do
    it "passes for the memory adapter" do
      Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { Amber::Jobs::MemoryQueueAdapter.new }.should be_nil
    end

    context "at the boundary: the memory adapter holding one pending job at most" do
      it "passes" do
        Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 1_u32) }.should be_nil
      end
    end

    context "just past the boundary: an adapter that leaves a stored copy" do
      it "names a stored retry the adapter kept" do
        error = expect_raises(Spec::AssertionFailed) { Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { KeepsStoredRetryQueueAdapter.new } }
        error.message.should eq "KeepsStoredRetryQueueAdapter: a job recorded dead while its due retry was still scheduled was dequeued again; a dead job must leave no stored copy"
      end

      it "names a queued job mark_dead left in its queue" do
        error = expect_raises(Spec::AssertionFailed) { Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { KeepsQueuedJobQueueAdapter.new } }
        error.message.should eq "KeepsQueuedJobQueueAdapter: a job marked dead while it waited in its queue was dequeued again; a dead job must leave no stored copy"
      end

      it "names a scheduled retry mark_dead kept" do
        error = expect_raises(Spec::AssertionFailed) { Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { MarkDeadKeepsScheduledRetryQueueAdapter.new } }
        error.message.should eq "MarkDeadKeepsScheduledRetryQueueAdapter: a job marked dead while its due retry was still scheduled was dequeued again; a dead job must leave no stored copy"
      end

      it "names a retry scheduled for later that the dead record kept" do
        error = expect_raises(Spec::AssertionFailed) { Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { KeepsLaterRetryQueueAdapter.new } }
        error.message.should eq "KeepsLaterRetryQueueAdapter: a job recorded dead while its retry was scheduled for later was dequeued again; a dead job must leave no stored copy"
      end
    end
  end
end
