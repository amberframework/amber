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
        error = expect_raises(Spec::AssertionFailed) do
          Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { KeepsStoredRetryQueueAdapter.new }
        end
        error.message.should eq "KeepsStoredRetryQueueAdapter: a job recorded dead while its due retry was still scheduled was dequeued again; a dead job must leave no stored copy"
      end

      it "names a queued job mark_dead left in its queue" do
        error = expect_raises(Spec::AssertionFailed) do
          Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { KeepsQueuedJobQueueAdapter.new }
        end
        error.message.should eq "KeepsQueuedJobQueueAdapter: a job marked dead while it waited in its queue was dequeued again; a dead job must leave no stored copy"
      end
    end
  end
end
