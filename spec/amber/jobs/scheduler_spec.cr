require "../../spec_helper"
require "../../support/captured_log_messages"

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

  describe "#start" do
    it "logs its interval when it starts" do
      scheduler = Amber::Jobs::Scheduler.new(adapter: Amber::Jobs::MemoryQueueAdapter.new, interval: 50.milliseconds)
      CapturedLogMessages.capture("amber.jobs.scheduler", :info) do |messages|
        scheduler.start
        begin
          messages.logged_within?("Job scheduler started with 00:00:00.050000000 interval", 5.seconds).should be_true
        ensure
          scheduler.stop
        end
      end
    end

    context "at the boundary: a one-day interval, the longest accepted" do
      it "starts, and stop ends the wait between ticks at once" do
        scheduler = Amber::Jobs::Scheduler.new(adapter: Amber::Jobs::MemoryQueueAdapter.new, interval: 1.day)
        CapturedLogMessages.capture("amber.jobs.scheduler", :info) do |messages|
          scheduler.start
          messages.logged_within?("Job scheduler started with 1.00:00:00 interval", 5.seconds).should be_true

          scheduler.stop
          messages.logged_within?("Job scheduler with 1.00:00:00 interval stopped", 5.seconds).should be_true
        end
      end
    end

    context "just past the boundary: one nanosecond past one day" do
      it "is refused by the configuration Amber::Jobs.start builds the scheduler from" do
        configuration = Amber::Jobs::Configuration.new
        error = expect_raises(Amber::Exceptions::ConfigurationError, "jobs.scheduler_interval must be at most 86400 seconds (one day), got 86400.000000001") { configuration.scheduler_interval = 1.day + 1.nanosecond }
        error.message.should eq "jobs.scheduler_interval must be at most 86400 seconds (one day), got 86400.000000001"
        configuration.scheduler_interval.should eq 5.seconds
      end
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
