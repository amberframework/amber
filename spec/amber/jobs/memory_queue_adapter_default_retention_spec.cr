require "../../spec_helper"

# Uses only the adapter's public API from before the cap, so it also runs
# against the parent commit, where the adapter kept every finished job.
describe "Amber::Jobs::MemoryQueueAdapter.new with the default retention of 1000 jobs" do
  it "forgets the oldest completed job when the 1001st completes" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    list_of_ids = Array.new(1_001) do
      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "RetentionJob", payload: "{}"))
      envelope = adapter.dequeue("default") || raise "the job just enqueued was not dequeued"
      adapter.record_completed_job(envelope)
      envelope.id
    end
    adapter.completed_size.should eq 1_000
    tracked_ids = adapter.all_jobs.map(&.id)
    tracked_ids.should_not contain list_of_ids.first
    tracked_ids.should eq list_of_ids[1..]
  end

  it "forgets the oldest dead job when the 1001st dies" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    list_of_ids = Array.new(1_001) do
      adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "RetentionJob", payload: "{}"))
      envelope = adapter.dequeue("default") || raise "the job just enqueued was not dequeued"
      adapter.record_dead_job(envelope, "boom")
      envelope.id
    end
    adapter.dead_size.should eq 1_000
    adapter.dead_jobs.map(&.id).should eq list_of_ids[1..]
    adapter.all_jobs.map(&.id).should_not contain list_of_ids.first
  end
end
