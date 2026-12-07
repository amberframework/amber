require "../../spec_helper"

describe Amber::Jobs::Scheduler do
  describe "#initialize" do
    it "creates a scheduler with default interval" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      scheduler = Amber::Jobs::Scheduler.new(adapter: adapter)

      scheduler.adapter.should eq(adapter)
      scheduler.interval.should eq(5.seconds)
      scheduler.is_running?.should be_false
    end

    it "creates a scheduler with custom interval" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      scheduler = Amber::Jobs::Scheduler.new(adapter: adapter, interval: 10.seconds)

      scheduler.interval.should eq(10.seconds)
    end
  end

  describe "#start and #stop" do
    it "starts and stops the scheduler" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      scheduler = Amber::Jobs::Scheduler.new(
        adapter: adapter,
        interval: 50.milliseconds
      )

      scheduler.is_running?.should be_false
      scheduler.start
      scheduler.is_running?.should be_true

      scheduler.stop
      # Give the fiber time to check the flag
      sleep 100.milliseconds
      scheduler.is_running?.should be_false
    end

    it "does not start twice" do
      adapter = Amber::Jobs::MemoryQueueAdapter.new
      scheduler = Amber::Jobs::Scheduler.new(
        adapter: adapter,
        interval: 50.milliseconds
      )

      scheduler.start
      scheduler.start # Should be a no-op
      scheduler.is_running?.should be_true

      scheduler.stop
    end
  end
end

describe "Amber::Jobs::Scheduler#tick" do
  it "promotes a scheduled job whose time has come into its queue" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    envelope = Amber::Jobs::JobEnvelope.new(job_class: "DueJob", payload: "{}")
    adapter.schedule(envelope, at: Time.utc - 1.second)

    Amber::Jobs::Scheduler.new(adapter: adapter).tick

    adapter.size("default").should eq(1)
    adapter.scheduled_size.should eq(0)
  end

  it "leaves a scheduled job whose time has not come in the scheduled set" do
    adapter = Amber::Jobs::MemoryQueueAdapter.new
    envelope = Amber::Jobs::JobEnvelope.new(job_class: "LaterJob", payload: "{}")
    adapter.schedule(envelope, at: Time.utc + 1.minute)

    Amber::Jobs::Scheduler.new(adapter: adapter).tick

    adapter.size("default").should eq(0)
    adapter.scheduled_size.should eq(1)
  end
end
