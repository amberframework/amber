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
# first stop report raises; with *raises_on_start_once* the first start report
# raises, as a failing log backend does.
class EndedRunLogBackend < Log::Backend
  @ended_runs = Channel(Nil).new(32)
  @failed_starts = Channel(Nil).new(32)

  def initialize(queue : String, @raises_once : Bool, @raises_on_start_once : Bool = false)
    @starting_message = "Job worker started for queues: #{queue}"
    @ending_message = "Job worker stopped (queues: #{queue})"
    super(:direct)
  end

  def write(entry : Log::Entry) : Nil
    if @raises_on_start_once && entry.message == @starting_message
      @raises_on_start_once = false
      @failed_starts.send(nil)
      raise IO::Error.new("the log is closed")
    end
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

  def wait_for_failed_start : Nil
    select
    when @failed_starts.receive
    when timeout(5.seconds)
      fail "the start log line did not fail within 5 seconds"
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

  def perform : Nil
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
private def with_restart_worker(
  log_raises_once : Bool = false,
  log_raises_on_start_once : Bool = false,
  &block : Amber::Jobs::Worker, HeldPollMemoryAdapter, EndedRunLogBackend -> Nil
) : Nil
  adapter = HeldPollMemoryAdapter.new
  queue = "restart_#{Random::Secure.hex(4)}"
  worker = Amber::Jobs::Worker.new(adapter: adapter, list_of_queues: [queue], polling_interval: 1.day)
  log = EndedRunLogBackend.new(queue, log_raises_once, log_raises_on_start_once)
  Log.builder.bind("amber.jobs.*", :info, log)
  begin
    on_every_thread(-> : Nil { block.call(worker, adapter, log) })
  ensure
    worker.stop
    adapter.release_all_polls
    Log.builder.unbind("amber.jobs.*", :info, log)
  end
end

# Captures *worker*'s latest run before calling the block and waits for that
# run's end signal to close, ensuring `finish_run` has completed.
private def wait_for_latest_run_to_end(worker : Amber::Jobs::Worker, & : -> Nil) : Nil
  target_run = worker.@run_mutex.synchronize { worker.@latest_run }
  yield
  return unless target_run

  select
  when target_run.@end_signal.receive?
  when timeout(5.seconds)
    fail "the worker run did not finish within 5 seconds"
  end
end

# Waits for *worker*'s current latest run (if still live) to close its end
# signal, ensuring `finish_run` has updated `@lifecycle` and `@latest_run`.
private def wait_for_current_run_to_end(worker : Amber::Jobs::Worker) : Nil
  if target_run = worker.@run_mutex.synchronize { worker.@latest_run }
    select
    when target_run.@end_signal.receive?
    when timeout(5.seconds)
      fail "the worker run did not finish within 5 seconds"
    end
  end
end

# Reads *worker*'s locked live run count and whether `@latest_run` is present.
private def read_worker_run_state(worker : Amber::Jobs::Worker) : Tuple(UInt32, Bool)
  worker.@run_mutex.synchronize do
    {worker.@lifecycle.live_run_count, !worker.@latest_run.nil?}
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

      it "stops cleanly after start, stop, start, first run ends, stop, second run ends, and a later start polls again" do
        with_restart_worker do |worker, adapter, log|
          worker.start
          adapter.wait_for_poll
          worker.is_running?.should be_true
          live_count, has_latest_run = read_worker_run_state(worker)
          live_count.should eq 1_u32
          has_latest_run.should be_true
          adapter.poll_count.should eq 1_u16

          worker.stop
          worker.is_running?.should be_false
          live_count, has_latest_run = read_worker_run_state(worker)
          live_count.should eq 1_u32
          has_latest_run.should be_true

          worker.start
          worker.is_running?.should be_true
          live_count, has_latest_run = read_worker_run_state(worker)
          live_count.should eq 2_u32
          has_latest_run.should be_true
          adapter.expect_no_further_poll

          adapter.release_poll
          log.wait_for_ended_run
          adapter.wait_for_poll
          worker.is_running?.should be_true
          live_count, has_latest_run = read_worker_run_state(worker)
          live_count.should eq 1_u32
          has_latest_run.should be_true
          adapter.poll_count.should eq 2_u16

          worker.stop
          worker.is_running?.should be_false
          wait_for_latest_run_to_end(worker) do
            adapter.release_poll
            log.wait_for_ended_run
          end

          worker.is_running?.should be_false
          live_count, has_latest_run = read_worker_run_state(worker)
          live_count.should eq 0_u32
          has_latest_run.should be_false,
            "rule failed: @latest_run becomes nil when no run is live"
          adapter.expect_no_further_poll

          worker.start
          worker.is_running?.should be_true
          adapter.wait_for_poll
          adapter.release_poll
          adapter.expect_no_further_poll
          adapter.poll_count.should eq 3_u16

          wait_for_latest_run_to_end(worker) do
            worker.stop
            log.wait_for_ended_run
          end
          worker.is_running?.should be_false
          live_count, has_latest_run = read_worker_run_state(worker)
          live_count.should eq 0_u32
          has_latest_run.should be_false,
            "rule failed: @latest_run becomes nil when no run is live"
        end
      end
    end

    context "when a run fails while writing its start log line" do
      it "leaves the worker stopped and the next start polls again" do
        with_restart_worker(log_raises_on_start_once: true) do |worker, adapter, log|
          worker.start
          log.wait_for_failed_start
          wait_for_current_run_to_end(worker)

          worker.is_running?.should be_false,
            "rule failed: the end of a run takes one live run away; when none is left, the worker is not running"
          live_count, has_latest_run = read_worker_run_state(worker)
          live_count.should eq 0_u32
          has_latest_run.should be_false,
            "rule failed: @latest_run becomes nil when no run is live"
          adapter.expect_no_further_poll
          adapter.poll_count.should eq 0_u16

          worker.start
          worker.is_running?.should be_true
          adapter.wait_for_poll
          adapter.release_poll
          adapter.expect_no_further_poll
          adapter.poll_count.should eq 1_u16

          wait_for_latest_run_to_end(worker) do
            worker.stop
            log.wait_for_ended_run
          end
          worker.is_running?.should be_false
          live_count, has_latest_run = read_worker_run_state(worker)
          live_count.should eq 0_u32
          has_latest_run.should be_false,
            "rule failed: @latest_run becomes nil when no run is live"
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
          3.times do
            select
            when returned.receive
            when timeout(5.seconds)
              fail "a concurrent start fiber did not return within 5 seconds"
            end
          end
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

  describe "#stop" do
    it "stops a running worker so it ends without polling again" do
      with_restart_worker do |worker, adapter, log|
        worker.start
        adapter.wait_for_poll
        worker.stop
        worker.is_running?.should be_false
        adapter.release_poll
        log.wait_for_ended_run
        adapter.expect_no_further_poll
        adapter.poll_count.should eq 1_u16
      end
    end

    context "at the boundary: repeated stop while leaving" do
      it "is a no-op and leaves no stray wakeup for the next start" do
        with_restart_worker do |worker, adapter, log|
          worker.start
          adapter.wait_for_poll
          worker.stop
          worker.stop
          worker.is_running?.should be_false
          adapter.release_poll
          log.wait_for_ended_run

          worker.start
          adapter.wait_for_poll
          adapter.release_poll
          adapter.expect_no_further_poll
          worker.stop
          log.wait_for_ended_run
          worker.is_running?.should be_false
          adapter.poll_count.should eq 2_u16
        end
      end
    end

    context "just past the boundary: stop on a worker that never started" do
      it "keeps the worker stopped and leaves no stray wakeup for the first start" do
        with_restart_worker do |worker, adapter, log|
          worker.stop
          worker.is_running?.should be_false

          worker.start
          adapter.wait_for_poll
          adapter.release_poll
          adapter.expect_no_further_poll
          worker.stop
          log.wait_for_ended_run
          worker.is_running?.should be_false
          adapter.poll_count.should eq 1_u16
        end
      end
    end
  end
end

# One move in the real-worker sequence walk.
private enum WorkerWalkMove : UInt8
  Start
  Stop
  FrontRunEnds
end

# Checks the plain-word `start` rule against *state* and returns the next state.
private def verify_lifecycle_start(state : Amber::Jobs::Worker::RunLifecycle) : Amber::Jobs::Worker::RunLifecycle
  actual = state.start
  if state.running?
    expected = Amber::Jobs::Worker::RunTransition.new(
      state,
      Amber::Jobs::Worker::RunAction::NoOp,
      waits_for_previous: false
    )
    actual.should eq(expected),
      "rule failed: a start on a running worker changes nothing (state=#{state}, expected=#{expected}, got=#{actual})"
  else
    expected = Amber::Jobs::Worker::RunTransition.new(
      Amber::Jobs::Worker::RunLifecycle.new(state.live_run_count + 1_u32, running: true),
      Amber::Jobs::Worker::RunAction::StartRun,
      waits_for_previous: state.live_run_count > 0_u32
    )
    actual.should eq(expected),
      "rule failed: a start on a stopped worker adds one live run, makes the worker running, and waits when another run was live before (state=#{state}, expected=#{expected}, got=#{actual})"
  end
  actual.next_lifecycle
end

# Checks the plain-word `stop` rule against *state* and returns the next state.
private def verify_lifecycle_stop(state : Amber::Jobs::Worker::RunLifecycle) : Amber::Jobs::Worker::RunLifecycle
  actual = state.stop
  if state.running?
    expected = Amber::Jobs::Worker::RunTransition.new(
      Amber::Jobs::Worker::RunLifecycle.new(state.live_run_count, running: false),
      Amber::Jobs::Worker::RunAction::StopLatestRun,
      waits_for_previous: false
    )
    actual.should eq(expected),
      "rule failed: a stop on a running worker makes it not running and stops the latest run (state=#{state}, expected=#{expected}, got=#{actual})"
  else
    expected = Amber::Jobs::Worker::RunTransition.new(
      state,
      Amber::Jobs::Worker::RunAction::NoOp,
      waits_for_previous: false
    )
    actual.should eq(expected),
      "rule failed: a stop on a worker that is not running changes nothing (state=#{state}, expected=#{expected}, got=#{actual})"
  end
  actual.next_lifecycle
end

# Checks the plain-word `run_ended` rules against *state* and returns the next state.
private def verify_lifecycle_run_ended(state : Amber::Jobs::Worker::RunLifecycle) : Amber::Jobs::Worker::RunLifecycle
  actual = state.run_ended
  if state.live_run_count == 0_u32
    expected = Amber::Jobs::Worker::RunTransition.new(
      state,
      Amber::Jobs::Worker::RunAction::NoOp,
      waits_for_previous: false
    )
    actual.should eq(expected),
      "rule failed: a run end with no live run changes nothing (state=#{state}, expected=#{expected}, got=#{actual})"
  else
    remaining = state.live_run_count - 1_u32
    expected = Amber::Jobs::Worker::RunTransition.new(
      Amber::Jobs::Worker::RunLifecycle.new(remaining, running: remaining > 0_u32 && state.running?),
      Amber::Jobs::Worker::RunAction::FinishRun,
      waits_for_previous: false
    )
    actual.should eq(expected),
      "rule failed: the end of a run takes one live run away; when none is left, the worker is not running (state=#{state}, expected=#{expected}, got=#{actual})"
  end
  actual.next_lifecycle
end

# Builds every valid sequence of *target_length* moves for the real-worker walk.
private def build_real_worker_sequences(
  target_length : UInt8,
  prefix : Array(WorkerWalkMove),
  running : Bool,
  live_run_count : UInt32,
  sequences : Array(Array(WorkerWalkMove)),
) : Nil
  if prefix.size.to_u8 == target_length
    sequences << prefix.dup
    return
  end

  # Move 1: Start
  prefix << WorkerWalkMove::Start
  next_live_after_start = running ? live_run_count : live_run_count + 1_u32
  build_real_worker_sequences(target_length, prefix, true, next_live_after_start, sequences)
  prefix.pop

  # Move 2: Stop
  prefix << WorkerWalkMove::Stop
  build_real_worker_sequences(target_length, prefix, false, live_run_count, sequences)
  prefix.pop

  # Move 3: Front run ends (valid whenever the front run is stopped and held).
  if live_run_count > 0_u32 && (!running || live_run_count >= 2_u32)
    prefix << WorkerWalkMove::FrontRunEnds
    next_live_after_end = running ? 1_u32 : 0_u32
    build_real_worker_sequences(target_length, prefix, running, next_live_after_end, sequences)
    prefix.pop
  end
end

describe "Amber::Jobs::Worker::RunLifecycle proof (#2249)" do
  describe "#start" do
    it "adds one live run and starts without waiting from stopped" do
      stopped = Amber::Jobs::Worker::RunLifecycle.new
      stopped.live_run_count.should eq 0_u32
      stopped.running?.should be_false

      transition = stopped.start
      transition.should eq Amber::Jobs::Worker::RunTransition.new(
        Amber::Jobs::Worker::RunLifecycle.new(1_u32, running: true),
        Amber::Jobs::Worker::RunAction::StartRun,
        waits_for_previous: false
      )
    end

    context "at the boundary: restarting while another run is live" do
      it "adds one live run, marks running, and waits for the previous run up to UInt32::MAX" do
        one_leaving = Amber::Jobs::Worker::RunLifecycle.new(1_u32, running: false)
        one_leaving.start.should eq Amber::Jobs::Worker::RunTransition.new(
          Amber::Jobs::Worker::RunLifecycle.new(2_u32, running: true),
          Amber::Jobs::Worker::RunAction::StartRun,
          waits_for_previous: true
        )

        two_leaving = Amber::Jobs::Worker::RunLifecycle.new(2_u32, running: false)
        two_leaving.start.should eq Amber::Jobs::Worker::RunTransition.new(
          Amber::Jobs::Worker::RunLifecycle.new(3_u32, running: true),
          Amber::Jobs::Worker::RunAction::StartRun,
          waits_for_previous: true
        )

        near_max = Amber::Jobs::Worker::RunLifecycle.new(UInt32::MAX - 1_u32, running: false)
        near_max.start.should eq Amber::Jobs::Worker::RunTransition.new(
          Amber::Jobs::Worker::RunLifecycle.new(UInt32::MAX, running: true),
          Amber::Jobs::Worker::RunAction::StartRun,
          waits_for_previous: true
        )
      end
    end

    context "just past the boundary: start on a running worker or past UInt32::MAX live runs" do
      it "changes nothing on a running worker and raises OverflowError past UInt32::MAX" do
        running = Amber::Jobs::Worker::RunLifecycle.new(1_u32, running: true)
        running.start.should eq Amber::Jobs::Worker::RunTransition.new(
          running,
          Amber::Jobs::Worker::RunAction::NoOp,
          waits_for_previous: false
        )

        restarted = Amber::Jobs::Worker::RunLifecycle.new(2_u32, running: true)
        restarted.start.should eq Amber::Jobs::Worker::RunTransition.new(
          restarted,
          Amber::Jobs::Worker::RunAction::NoOp,
          waits_for_previous: false
        )

        at_max = Amber::Jobs::Worker::RunLifecycle.new(UInt32::MAX, running: false)
        expect_raises(OverflowError, "Arithmetic overflow") do
          at_max.start
        end
      end
    end
  end

  describe "#stop" do
    it "makes a running worker not running and stops the latest run" do
      running = Amber::Jobs::Worker::RunLifecycle.new(1_u32, running: true)
      running.stop.should eq Amber::Jobs::Worker::RunTransition.new(
        Amber::Jobs::Worker::RunLifecycle.new(1_u32, running: false),
        Amber::Jobs::Worker::RunAction::StopLatestRun,
        waits_for_previous: false
      )
    end

    context "at the boundary: stopping while an earlier run is still leaving" do
      it "makes the worker not running and stops the latest run" do
        restarted = Amber::Jobs::Worker::RunLifecycle.new(2_u32, running: true)
        restarted.stop.should eq Amber::Jobs::Worker::RunTransition.new(
          Amber::Jobs::Worker::RunLifecycle.new(2_u32, running: false),
          Amber::Jobs::Worker::RunAction::StopLatestRun,
          waits_for_previous: false
        )

        at_max = Amber::Jobs::Worker::RunLifecycle.new(UInt32::MAX, running: true)
        at_max.stop.should eq Amber::Jobs::Worker::RunTransition.new(
          Amber::Jobs::Worker::RunLifecycle.new(UInt32::MAX, running: false),
          Amber::Jobs::Worker::RunAction::StopLatestRun,
          waits_for_previous: false
        )
      end
    end

    context "just past the boundary: stop when the worker is not running" do
      it "changes nothing in every non-running state" do
        {0_u32, 1_u32, 2_u32}.each do |live_count|
          stopped = Amber::Jobs::Worker::RunLifecycle.new(live_count, running: false)
          transition = stopped.stop
          transition.should eq Amber::Jobs::Worker::RunTransition.new(
            stopped,
            Amber::Jobs::Worker::RunAction::NoOp,
            waits_for_previous: false
          )
          transition.action.stop_latest_run?.should be_false
        end
      end
    end
  end

  describe "#run_ended" do
    it "takes one live run away and stays running when another run remains" do
      restarted = Amber::Jobs::Worker::RunLifecycle.new(2_u32, running: true)
      restarted.run_ended.should eq Amber::Jobs::Worker::RunTransition.new(
        Amber::Jobs::Worker::RunLifecycle.new(1_u32, running: true),
        Amber::Jobs::Worker::RunAction::FinishRun,
        waits_for_previous: false
      )
    end

    context "at the boundary: the last live run ends" do
      it "takes the last live run away and leaves the worker not running" do
        running = Amber::Jobs::Worker::RunLifecycle.new(1_u32, running: true)
        running.run_ended.should eq Amber::Jobs::Worker::RunTransition.new(
          Amber::Jobs::Worker::RunLifecycle.new(0_u32, running: false),
          Amber::Jobs::Worker::RunAction::FinishRun,
          waits_for_previous: false
        )

        leaving = Amber::Jobs::Worker::RunLifecycle.new(1_u32, running: false)
        leaving.run_ended.should eq Amber::Jobs::Worker::RunTransition.new(
          Amber::Jobs::Worker::RunLifecycle.new(0_u32, running: false),
          Amber::Jobs::Worker::RunAction::FinishRun,
          waits_for_previous: false
        )

        at_max = Amber::Jobs::Worker::RunLifecycle.new(UInt32::MAX, running: true)
        at_max.run_ended.should eq Amber::Jobs::Worker::RunTransition.new(
          Amber::Jobs::Worker::RunLifecycle.new(UInt32::MAX - 1_u32, running: true),
          Amber::Jobs::Worker::RunAction::FinishRun,
          waits_for_previous: false
        )
      end
    end

    context "just past the boundary: a run ends with no live run" do
      it "changes nothing" do
        stopped = Amber::Jobs::Worker::RunLifecycle.new(0_u32, running: false)
        transition = stopped.run_ended
        transition.should eq Amber::Jobs::Worker::RunTransition.new(
          stopped,
          Amber::Jobs::Worker::RunAction::NoOp,
          waits_for_previous: false
        )
        transition.action.finish_run?.should be_false
      end
    end
  end

  describe "breadth-first walk of RunLifecycle" do
    it "walks every reachable state up to 4 live runs, verifies every rule, and drains every state" do
      max_live_runs = 4_u32
      initial = Amber::Jobs::Worker::RunLifecycle.new
      visited = Set(Amber::Jobs::Worker::RunLifecycle).new
      visited << initial
      queue = Deque(Amber::Jobs::Worker::RunLifecycle).new
      queue << initial
      transitions_checked = 0_u8

      while current = queue.shift?
        if current.running? || current.live_run_count < max_live_runs
          after_start = verify_lifecycle_start(current)
          transitions_checked += 1_u8
          if visited.add?(after_start)
            queue << after_start
          end
        end

        after_stop = verify_lifecycle_stop(current)
        transitions_checked += 1_u8
        if visited.add?(after_stop)
          queue << after_stop
        end

        after_end = verify_lifecycle_run_ended(current)
        transitions_checked += 1_u8
        if visited.add?(after_end)
          queue << after_end
        end
      end

      drains_checked = 0_u8
      visited.each do |state|
        drained = state
        if state.running?
          while drained.live_run_count > 1_u32
            drained = verify_lifecycle_run_ended(drained)
          end
          drained.should eq(Amber::Jobs::Worker::RunLifecycle.new(1_u32, running: true)),
            "rule failed: every running state drains to one live run and stays running (started at #{state}, ended at #{drained})"
          final_after_last_run = verify_lifecycle_run_ended(drained)
          final_after_last_run.should eq(Amber::Jobs::Worker::RunLifecycle.new(0_u32, running: false)),
            "rule failed: the end of a run takes one live run away; when none is left, the worker is not running (started at #{state}, ended at #{final_after_last_run})"
        else
          while drained.live_run_count > 0_u32
            drained = verify_lifecycle_run_ended(drained)
          end
          drained.should eq(Amber::Jobs::Worker::RunLifecycle.new(0_u32, running: false)),
            "rule failed: every non-running state drains to zero live runs and stays not running (started at #{state}, ended at #{drained})"
        end
        drains_checked += 1_u8
      end

      visited.size.to_u8.should eq 9_u8
      transitions_checked.should eq 26_u8
      drains_checked.should eq 9_u8
    end
  end

  describe "real Worker sequence walk" do
    it "matches literal expectations after every step for every sequence up to length 6" do
      sequences = Array(Array(WorkerWalkMove)).new
      build_real_worker_sequences(6_u8, Array(WorkerWalkMove).new, false, 0_u32, sequences)

      review_sequence = [
        WorkerWalkMove::Start,
        WorkerWalkMove::Stop,
        WorkerWalkMove::Start,
        WorkerWalkMove::FrontRunEnds,
        WorkerWalkMove::Stop,
        WorkerWalkMove::FrontRunEnds,
      ]
      sequences.should contain(review_sequence)

      sequences_checked = 0_u8
      steps_checked = 0_u16

      with_restart_worker do |worker, adapter, log|
        sequences.each do |sequence|
          base_polls = adapter.poll_count
          expected_running = false
          expected_live = 0_u32
          expected_polls = 0_u16

          sequence.each_with_index do |move, step_index|
            case move
            in .start?
              was_running = expected_running
              was_live = expected_live
              worker.start
              if !was_running
                expected_running = true
                expected_live += 1_u32
                if was_live == 0_u32
                  adapter.wait_for_poll
                  expected_polls += 1_u16
                else
                  # Yield once so a broken start that fails to wait can poll right away.
                  Fiber.yield
                end
              end
            in .stop?
              worker.stop
              expected_running = false
            in .front_run_ends?
              if expected_running
                ended_count = expected_live - 1_u32
                adapter.release_poll
                ended_count.times { log.wait_for_ended_run }
                adapter.wait_for_poll
                expected_live = 1_u32
                expected_polls += 1_u16
              else
                ended_count = expected_live
                wait_for_latest_run_to_end(worker) do
                  adapter.release_poll
                  ended_count.times { log.wait_for_ended_run }
                end
                expected_live = 0_u32
              end
            end

            worker.is_running?.should eq(expected_running),
              "rule failed: is_running? mismatch after #{move} at step #{step_index} of #{sequence}"
            live_count, has_latest_run = read_worker_run_state(worker)
            live_count.should eq(expected_live),
              "rule failed: live_run_count mismatch after #{move} at step #{step_index} of #{sequence}"
            has_latest_run.should eq(expected_live > 0_u32),
              "rule failed: @latest_run becomes nil when no run is live (after #{move} at step #{step_index} of #{sequence})"
            actual_polls = adapter.poll_count - base_polls
            actual_polls.should eq(expected_polls),
              "rule failed: poll_count mismatch after #{move} at step #{step_index} of #{sequence}"

            steps_checked += 1_u16
          end

          # Drain any live runs so the next sequence starts cleanly from (0, false).
          if expected_running
            worker.stop
            expected_running = false
          end
          if expected_live > 0_u32
            wait_for_latest_run_to_end(worker) do
              adapter.release_poll
              expected_live.times { log.wait_for_ended_run }
            end
          end

          worker.is_running?.should be_false
          live_count, has_latest_run = read_worker_run_state(worker)
          live_count.should eq 0_u32
          has_latest_run.should be_false,
            "rule failed: @latest_run becomes nil when no run is live (after draining #{sequence})"

          sequences_checked += 1_u8
        end
      end

      sequences_checked.should eq 138_u8
      steps_checked.should eq 828_u16
    end
  end
end
