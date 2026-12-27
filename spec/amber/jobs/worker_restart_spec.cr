require "../../spec_helper"

# Restarting one `Amber::Jobs::Worker` (#2249).
#
# The polling interval is one day, so a second poll in a run comes only from
# a mistake. Each poll reports to the spec and is held until the spec lets it
# go on, and the end of each run is read from the worker's log line.

# A memory adapter that reports each poll and holds it until `release_poll`.
class HeldPollMemoryAdapter < Amber::Jobs::MemoryQueueAdapter
  @poll_count = Atomic(UInt16).new(0_u16)
  @begun_polls = Channel(Nil).new(32)
  @releases = Channel(Nil).new(32)

  def poll_count : UInt16
    @poll_count.get
  end

  def dequeue(queue : String) : Amber::Jobs::JobEnvelope?
    @poll_count.add(1_u16)
    @begun_polls.send(nil)
    @releases.receive?
    super
  end

  # Waits until the next poll has begun; it is held then.
  def wait_for_poll : Nil
    select
    when @begun_polls.receive
    when timeout(5.seconds)
      fail "the worker did not poll within 5 seconds"
    end
  end

  # Lets one held poll go on.
  def release_poll : Nil
    @releases.send(nil)
  end

  # Lets every held and later poll go on.
  def release_all_polls : Nil
    @releases.close
  end

  # Fails when another poll begins. A slow machine can only make this miss a
  # poll that is wrong; it cannot fail a worker that is right.
  def expect_no_further_poll : Nil
    select
    when @begun_polls.receive
      fail "the worker polled again (poll #{poll_count})"
    when timeout(50.milliseconds)
    end
  end
end

# Reports the end of each run of the worker on *queue*. With *raises_once* the
# first report raises, as a failing log backend does.
class EndedRunLogBackend < Log::Backend
  @ended_runs = Channel(Nil).new(32)

  def initialize(queue : String, @raises_once : Bool)
    @ending_message = "Job worker stopped (queues: #{queue})"
    super(:direct)
  end

  def write(entry : Log::Entry) : Nil
    return unless entry.message == @ending_message
    @ended_runs.send(nil)
    if @raises_once
      @raises_once = false
      raise IO::Error.new("the log is closed")
    end
  end

  def wait_for_ended_run : Nil
    select
    when @ended_runs.receive
    when timeout(5.seconds)
      fail "no run ended within 5 seconds"
    end
  end

  def expect_no_further_ended_run : Nil
    select
    when @ended_runs.receive
      fail "one more run ended than the example started"
    when timeout(50.milliseconds)
    end
  end
end

# Holds its worker inside `perform` until the spec releases it.
class HeldRestartJob < Amber::Jobs::Job
  include JSON::Serializable

  class_getter entered : Channel(Nil) = Channel(Nil).new(1)
  class_getter release : Channel(Nil) = Channel(Nil).new(1)

  def initialize
  end

  def perform
    @@entered.send(nil)
    @@release.receive
  end
end

Amber::Jobs.register(HeldRestartJob)

{% if flag?(:execution_context) %}
  # Four threads for the worker's fibers and the example, whatever
  # `CRYSTAL_WORKERS` gives the default context.
  module WorkerRestartThreads
    class_getter context : Fiber::ExecutionContext::Parallel { Fiber::ExecutionContext::Parallel.new("worker-restart", 4) }
  end
{% end %}

# Runs *body* on four threads when the build has execution contexts, and
# raises here what it raised.
private def on_every_thread(body : Proc(Nil)) : Nil
  {% if flag?(:execution_context) %}
    outcome = Channel(Exception?).new(1)
    WorkerRestartThreads.context.spawn do
      body.call
      outcome.send(nil)
    rescue error
      outcome.send(error)
    end
    if error = outcome.receive
      raise error
    end
  {% else %}
    body.call
  {% end %}
end

# Runs the block with a worker that polls a queue of its own once a day, its
# adapter, and the log of its ended runs.
private def with_restart_worker(log_raises_once : Bool = false, &block : Amber::Jobs::Worker, HeldPollMemoryAdapter, EndedRunLogBackend -> Nil) : Nil
  adapter = HeldPollMemoryAdapter.new
  queue = "restart_#{Random::Secure.hex(4)}"
  worker = Amber::Jobs::Worker.new(adapter: adapter, list_of_queues: [queue], polling_interval: 1.day)
  log = EndedRunLogBackend.new(queue, log_raises_once)
  Log.builder.bind("amber.jobs.*", :info, log)
  begin
    on_every_thread(-> : Nil { block.call(worker, adapter, log) })
  ensure
    worker.stop
    adapter.release_all_polls
    Log.builder.unbind("amber.jobs.*", :info, log)
  end
end

describe "Amber::Jobs::Worker restart (#2249)" do
  describe "#is_running?" do
    context "#stop on a worker that is not running" do
      it "leaves nothing behind for the first start: one poll, then the wait" do
        with_restart_worker do |worker, adapter, log|
          worker.is_running?.should be_false
          worker.stop
          worker.is_running?.should be_false

          worker.start
          worker.is_running?.should be_true
          adapter.wait_for_poll
          adapter.release_poll
          adapter.expect_no_further_poll

          worker.stop
          log.wait_for_ended_run
          worker.is_running?.should be_false
          adapter.poll_count.should eq 1_u16
        end
      end

      it "leaves nothing behind for the next start after a run has ended" do
        with_restart_worker do |worker, adapter, log|
          worker.start
          adapter.wait_for_poll
          adapter.release_poll
          worker.stop
          log.wait_for_ended_run
          worker.stop
          worker.is_running?.should be_false

          worker.start
          worker.is_running?.should be_true
          adapter.wait_for_poll
          adapter.release_poll
          adapter.expect_no_further_poll

          worker.stop
          log.wait_for_ended_run
          adapter.poll_count.should eq 2_u16
        end
      end
    end

    context "at the boundary: restarting while the previous job is running" do
      context "#stop during a job, then #start at once" do
        it "polls exactly once more, after the job is done" do
          with_restart_worker do |worker, adapter, log|
            adapter.enqueue(Amber::Jobs::JobEnvelope.new(job_class: "HeldRestartJob", payload: "{}", queue: worker.list_of_queues.first))
            worker.start
            adapter.wait_for_poll
            adapter.release_poll
            select
            when HeldRestartJob.entered.receive
            when timeout(5.seconds)
              fail "the job did not start within 5 seconds"
            end

            begin
              worker.is_running?.should be_true
              worker.stop
              worker.is_running?.should be_false
              worker.start
              worker.is_running?.should be_true
              adapter.expect_no_further_poll
            ensure
              HeldRestartJob.release.send(nil)
            end
            log.wait_for_ended_run
            adapter.wait_for_poll
            worker.is_running?.should be_true
            adapter.release_poll
            adapter.expect_no_further_poll

            worker.stop
            log.wait_for_ended_run
            worker.is_running?.should be_false
            adapter.poll_count.should eq 2_u16
            worker.jobs_processed.should eq 1_i64
          end
        end
      end
    end

    context "#start while the previous run is still leaving" do
      it "begins polling once that run has ended, in one loop" do
        with_restart_worker do |worker, adapter, log|
          worker.start
          adapter.wait_for_poll
          worker.stop
          worker.start
          worker.is_running?.should be_true
          adapter.expect_no_further_poll

          adapter.release_poll
          log.wait_for_ended_run
          worker.is_running?.should be_true
          adapter.wait_for_poll
          adapter.release_poll
          adapter.expect_no_further_poll

          worker.stop
          log.wait_for_ended_run
          adapter.poll_count.should eq 2_u16
        end
      end

      it "waits for it also when a run between the two was stopped before it began" do
        with_restart_worker do |worker, adapter, log|
          worker.start
          adapter.wait_for_poll
          worker.stop
          worker.start
          worker.stop
          worker.is_running?.should be_false
          worker.start
          worker.is_running?.should be_true
          adapter.expect_no_further_poll

          adapter.release_poll
          2.times { log.wait_for_ended_run }
          worker.is_running?.should be_true
          adapter.wait_for_poll
          adapter.release_poll
          adapter.expect_no_further_poll

          worker.stop
          log.wait_for_ended_run
          adapter.poll_count.should eq 2_u16
        end
      end

      it "begins when that run ended with an error from a log backend" do
        with_restart_worker(log_raises_once: true) do |worker, adapter, log|
          worker.start
          adapter.wait_for_poll
          worker.stop
          worker.start
          adapter.release_poll
          log.wait_for_ended_run

          worker.is_running?.should be_true
          adapter.wait_for_poll
          adapter.release_poll
          worker.stop
          log.wait_for_ended_run
          adapter.poll_count.should eq 2_u16
        end
      end
    end

    context "just past the boundary: stopping a restart before its first poll" do
      context "#stop, #start and #stop in quick succession" do
        it "ends with a stopped worker that polls no more" do
          with_restart_worker do |worker, adapter, log|
            worker.start
            adapter.wait_for_poll
            worker.is_running?.should be_true
            worker.stop
            worker.is_running?.should be_false
            worker.start
            worker.is_running?.should be_true
            worker.stop
            worker.is_running?.should be_false

            adapter.release_poll
            2.times { log.wait_for_ended_run }
            adapter.expect_no_further_poll
            adapter.poll_count.should eq 1_u16
            worker.is_running?.should be_false
          end
        end
      end
    end
  end

  context "#start on a running worker" do
    it "starts no second run" do
      with_restart_worker do |worker, adapter, log|
        worker.start
        adapter.wait_for_poll
        worker.start
        adapter.release_poll
        adapter.expect_no_further_poll

        worker.stop
        log.wait_for_ended_run
        log.expect_no_further_ended_run
        adapter.poll_count.should eq 1_u16
      end
    end

    it "starts one run when three fibers start it at the same moment, 4000 times" do
      with_restart_worker do |worker, adapter, log|
        4000.times do
          ready = Atomic(UInt8).new(0_u8)
          returned = Channel(Nil).new(3)
          3.times do
            spawn do
              ready.add(1_u8)
              # Spins, so that the three leave together on several threads,
              # and yields now and then, for a build with one thread.
              spin_count = 0_u16
              until ready.get == 3_u8
                spin_count &+= 1_u16
                spin_count % 1000_u16 == 0_u16 ? Fiber.yield : Intrinsics.pause
              end
              worker.start
              returned.send(nil)
            end
          end
          3.times { returned.receive }
          adapter.wait_for_poll
          adapter.release_poll
          worker.stop
          log.wait_for_ended_run
        end
        adapter.expect_no_further_poll
        adapter.poll_count.should eq 4000_u16
      end
    end
  end
end
