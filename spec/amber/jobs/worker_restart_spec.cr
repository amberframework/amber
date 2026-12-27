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

# One simulated run in the in-memory proof walk of `Worker.lifecycle_step`.
private struct ProofRun
  getter? stopped : Bool
  getter? polling : Bool
  getter? stopped_before_polling : Bool

  def initialize(
    @stopped : Bool,
    @polling : Bool,
    @stopped_before_polling : Bool,
  )
  end
end

# One reachable worker snapshot in the in-memory proof walk.
private record ProofSnapshot,
  phase : Amber::Jobs::Worker::RunPhase,
  runs : Array(ProofRun),
  stray_stops : UInt8 = 0_u8

private def check_proof_invariants(snapshot : ProofSnapshot, step_label : String) : Nil
  polling_count = snapshot.runs.count(&.polling?).to_u8
  (polling_count <= 1_u8).should be_true,
    "rule failed: at most one loop polls at any time (#{step_label}: polling=#{polling_count}, phase=#{snapshot.phase})"

  snapshot.stray_stops.should eq(0_u8),
    "rule failed: a stop when not running leaves no stray signal behind (#{step_label})"

  expected_running = !snapshot.runs.empty? && !snapshot.runs.last.stopped?
  Amber::Jobs::Worker.lifecycle_running?(snapshot.phase).should eq(expected_running),
    "rule failed: is_running? is true if and only if the latest run has not been stopped (#{step_label}: phase=#{snapshot.phase})"

  snapshot.runs.any? { |run| run.stopped_before_polling? && run.polling? }.should be_false,
    "rule failed: a run stopped before its first poll never polls (#{step_label})"

  expected_phase = if snapshot.runs.empty?
                     Amber::Jobs::Worker::RunPhase::Stopped
                   elsif snapshot.runs.size == 1
                     snapshot.runs.last.stopped? ? Amber::Jobs::Worker::RunPhase::Leaving : Amber::Jobs::Worker::RunPhase::Running
                   else
                     snapshot.runs.last.stopped? ? Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan : Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving
                   end
  snapshot.phase.should eq(expected_phase),
    "rule failed: the phase matches the five documented states of the worker (#{step_label}: got #{snapshot.phase}, expected #{expected_phase})"
end

private def proof_apply_start(snapshot : ProofSnapshot) : ProofSnapshot
  was_running = Amber::Jobs::Worker.lifecycle_running?(snapshot.phase)
  transition = Amber::Jobs::Worker.lifecycle_step(snapshot.phase, Amber::Jobs::Worker::RunEvent::Start)

  if was_running
    transition.action.should eq(Amber::Jobs::Worker::RunAction::NoOp),
      "rule failed: a start on a running worker starts no second run (in #{snapshot.phase})"
    transition.next_phase.should eq(snapshot.phase),
      "rule failed: a start on a running worker starts no second run (phase #{snapshot.phase} -> #{transition.next_phase})"
  else
    transition.action.should eq(Amber::Jobs::Worker::RunAction::StartRun),
      "rule failed: a start on a stopped worker begins a run and waits whenever an earlier run is still leaving (in #{snapshot.phase})"
    transition.waits_for_previous?.should eq(!snapshot.runs.empty?),
      "rule failed: a start on a stopped worker begins a run and waits whenever an earlier run is still leaving (in #{snapshot.phase}, live runs=#{snapshot.runs.size})"
  end

  next_runs = snapshot.runs.dup
  if transition.action.start_run?
    waits = transition.waits_for_previous? && !next_runs.empty?
    next_runs << ProofRun.new(stopped: false, polling: !waits, stopped_before_polling: false)
  end

  next_snapshot = ProofSnapshot.new(phase: transition.next_phase, runs: next_runs, stray_stops: snapshot.stray_stops)
  check_proof_invariants(next_snapshot, "Start from #{snapshot.phase} (runs=#{snapshot.runs.size})")
  next_snapshot
end

private def proof_apply_stop(snapshot : ProofSnapshot) : ProofSnapshot
  was_running = Amber::Jobs::Worker.lifecycle_running?(snapshot.phase)
  transition = Amber::Jobs::Worker.lifecycle_step(snapshot.phase, Amber::Jobs::Worker::RunEvent::Stop)

  if was_running
    transition.action.should eq(Amber::Jobs::Worker::RunAction::StopLatestRun),
      "rule failed: a stop on a running worker marks it not running and stops the latest run (in #{snapshot.phase})"
    Amber::Jobs::Worker.lifecycle_running?(transition.next_phase).should be_false,
      "rule failed: a stop on a running worker marks it not running and stops the latest run (in #{snapshot.phase})"
  else
    transition.action.should eq(Amber::Jobs::Worker::RunAction::NoOp),
      "rule failed: a stop when not running leaves no stray signal behind (in #{snapshot.phase})"
    transition.next_phase.should eq(snapshot.phase),
      "rule failed: a stop when not running leaves no stray signal behind (phase #{snapshot.phase} -> #{transition.next_phase})"
  end

  next_runs = snapshot.runs.dup
  next_stray = snapshot.stray_stops
  if transition.action.stop_latest_run?
    if next_runs.empty?
      next_stray &+= 1_u8
    else
      last = next_runs.last
      next_runs[-1] = ProofRun.new(stopped: true, polling: last.polling?, stopped_before_polling: !last.polling?)
    end
  end

  next_snapshot = ProofSnapshot.new(phase: transition.next_phase, runs: next_runs, stray_stops: next_stray)
  check_proof_invariants(next_snapshot, "Stop from #{snapshot.phase} (runs=#{snapshot.runs.size})")
  next_snapshot
end

private def proof_apply_finish_front_run(snapshot : ProofSnapshot) : ProofSnapshot
  has_more_waiting = snapshot.runs.size >= 3
  event = has_more_waiting ? Amber::Jobs::Worker::RunEvent::EarlierRunEnded : Amber::Jobs::Worker::RunEvent::RunEnded
  transition = Amber::Jobs::Worker.lifecycle_step(snapshot.phase, event)

  transition.action.should eq(Amber::Jobs::Worker::RunAction::FinishRun),
    "rule failed: finishing a leaving run advances the lifecycle (in #{snapshot.phase}, event=#{event})"

  next_runs = snapshot.runs[1..]
  if !next_runs.empty?
    front = next_runs.first
    unless front.stopped?
      next_runs[0] = ProofRun.new(stopped: false, polling: true, stopped_before_polling: false)
    end
  end

  next_snapshot = ProofSnapshot.new(phase: transition.next_phase, runs: next_runs, stray_stops: snapshot.stray_stops)
  check_proof_invariants(next_snapshot, "#{event} from #{snapshot.phase} (runs=#{snapshot.runs.size})")
  next_snapshot
end

describe "Amber::Jobs::Worker lifecycle proof (#2249)" do
  describe ".lifecycle_running?" do
    it "returns literal running facts for all five worker lifecycle phases" do
      Amber::Jobs::Worker.lifecycle_running?(Amber::Jobs::Worker::RunPhase::Stopped).should be_false
      Amber::Jobs::Worker.lifecycle_running?(Amber::Jobs::Worker::RunPhase::Running).should be_true
      Amber::Jobs::Worker.lifecycle_running?(Amber::Jobs::Worker::RunPhase::Leaving).should be_false
      Amber::Jobs::Worker.lifecycle_running?(Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving).should be_true
      Amber::Jobs::Worker.lifecycle_running?(Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan).should be_false
    end

    context "at the boundary: restarted while leaving is running" do
      it "reports true while the previous run is still leaving" do
        Amber::Jobs::Worker.lifecycle_running?(Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving).should be_true
      end
    end

    context "just past the boundary: stopped again before the next run began" do
      it "reports false once the queued restart is stopped" do
        Amber::Jobs::Worker.lifecycle_running?(Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan).should be_false
      end
    end
  end

  describe ".lifecycle_step" do
    it "matches the literal issue #2249 transition table for every (phase, event) pair" do
      expected_table = {
        {Amber::Jobs::Worker::RunPhase::Stopped, Amber::Jobs::Worker::RunEvent::Start}                             => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Running, Amber::Jobs::Worker::RunAction::StartRun, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::Stopped, Amber::Jobs::Worker::RunEvent::Stop}                              => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Stopped, Amber::Jobs::Worker::RunAction::NoOp, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::Stopped, Amber::Jobs::Worker::RunEvent::RunEnded}                          => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Stopped, Amber::Jobs::Worker::RunAction::NoOp, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::Stopped, Amber::Jobs::Worker::RunEvent::EarlierRunEnded}                   => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Stopped, Amber::Jobs::Worker::RunAction::NoOp, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::Running, Amber::Jobs::Worker::RunEvent::Start}                             => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Running, Amber::Jobs::Worker::RunAction::NoOp, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::Running, Amber::Jobs::Worker::RunEvent::Stop}                              => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Leaving, Amber::Jobs::Worker::RunAction::StopLatestRun, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::Running, Amber::Jobs::Worker::RunEvent::RunEnded}                          => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Stopped, Amber::Jobs::Worker::RunAction::FinishRun, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::Running, Amber::Jobs::Worker::RunEvent::EarlierRunEnded}                   => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Running, Amber::Jobs::Worker::RunAction::NoOp, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::Leaving, Amber::Jobs::Worker::RunEvent::Start}                             => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunAction::StartRun, waits_for_previous: true),
        {Amber::Jobs::Worker::RunPhase::Leaving, Amber::Jobs::Worker::RunEvent::Stop}                              => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Leaving, Amber::Jobs::Worker::RunAction::NoOp, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::Leaving, Amber::Jobs::Worker::RunEvent::RunEnded}                          => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Stopped, Amber::Jobs::Worker::RunAction::FinishRun, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::Leaving, Amber::Jobs::Worker::RunEvent::EarlierRunEnded}                   => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Leaving, Amber::Jobs::Worker::RunAction::NoOp, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunEvent::Start}               => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunAction::NoOp, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunEvent::Stop}                => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan, Amber::Jobs::Worker::RunAction::StopLatestRun, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunEvent::RunEnded}            => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Running, Amber::Jobs::Worker::RunAction::FinishRun, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunEvent::EarlierRunEnded}     => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunAction::FinishRun, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan, Amber::Jobs::Worker::RunEvent::Start}           => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunAction::StartRun, waits_for_previous: true),
        {Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan, Amber::Jobs::Worker::RunEvent::Stop}            => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan, Amber::Jobs::Worker::RunAction::NoOp, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan, Amber::Jobs::Worker::RunEvent::RunEnded}        => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Leaving, Amber::Jobs::Worker::RunAction::FinishRun, waits_for_previous: false),
        {Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan, Amber::Jobs::Worker::RunEvent::EarlierRunEnded} => Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan, Amber::Jobs::Worker::RunAction::FinishRun, waits_for_previous: false),
      }

      checked_pairs = 0_u8
      Amber::Jobs::Worker::RunPhase.each do |phase|
        Amber::Jobs::Worker::RunEvent.each do |event|
          expected = expected_table[{phase, event}]
          actual = Amber::Jobs::Worker.lifecycle_step(phase, event)
          actual.should eq(expected),
            "rule failed: literal transition for (#{phase}, #{event}) expected #{expected}, got #{actual}"
          checked_pairs += 1_u8
        end
      end
      checked_pairs.should eq 20_u8
    end

    context "at the boundary: restarting while leaving waits for the previous run" do
      it "chains a restart behind the leaving run and behind a stopped queued run" do
        from_leaving = Amber::Jobs::Worker.lifecycle_step(Amber::Jobs::Worker::RunPhase::Leaving, Amber::Jobs::Worker::RunEvent::Start)
        from_leaving.should eq Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunAction::StartRun, waits_for_previous: true)

        from_stopped_queued = Amber::Jobs::Worker.lifecycle_step(Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan, Amber::Jobs::Worker::RunEvent::Start)
        from_stopped_queued.should eq Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunAction::StartRun, waits_for_previous: true)
      end
    end

    context "just past the boundary: redundant start or stop does nothing" do
      it "keeps the phase unchanged with NoOp on repeated start or stop" do
        stop_when_stopped = Amber::Jobs::Worker.lifecycle_step(Amber::Jobs::Worker::RunPhase::Stopped, Amber::Jobs::Worker::RunEvent::Stop)
        stop_when_stopped.should eq Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Stopped, Amber::Jobs::Worker::RunAction::NoOp)
        stop_when_stopped.action.stop_latest_run?.should be_false

        start_when_running = Amber::Jobs::Worker.lifecycle_step(Amber::Jobs::Worker::RunPhase::Running, Amber::Jobs::Worker::RunEvent::Start)
        start_when_running.should eq Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::Running, Amber::Jobs::Worker::RunAction::NoOp)
        start_when_running.action.start_run?.should be_false

        start_when_restarted = Amber::Jobs::Worker.lifecycle_step(Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunEvent::Start)
        start_when_restarted.should eq Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::RestartedWhileLeaving, Amber::Jobs::Worker::RunAction::NoOp)
        start_when_restarted.action.start_run?.should be_false

        stop_when_stopped_before_begin = Amber::Jobs::Worker.lifecycle_step(Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan, Amber::Jobs::Worker::RunEvent::Stop)
        stop_when_stopped_before_begin.should eq Amber::Jobs::Worker::RunTransition.new(Amber::Jobs::Worker::RunPhase::StoppedBeforeNextRunBegan, Amber::Jobs::Worker::RunAction::NoOp)
        stop_when_stopped_before_begin.action.stop_latest_run?.should be_false
      end
    end

    it "walks the entire reachable start/stop/restart space in memory and preserves every rule" do
      max_chain_depth = 4_u8
      initial = ProofSnapshot.new(phase: Amber::Jobs::Worker::RunPhase::Stopped, runs: Array(ProofRun).new)
      check_proof_invariants(initial, "initial state")

      visited = Set(ProofSnapshot).new
      visited << initial
      queue = Deque(ProofSnapshot).new
      queue << initial
      phases_reached = Set(Amber::Jobs::Worker::RunPhase).new
      phases_reached << initial.phase
      transitions_checked = 0_u16

      while current = queue.shift?
        # Move 1: Start (skip growing beyond max_chain_depth when it would add a new run)
        if Amber::Jobs::Worker.lifecycle_running?(current.phase) || current.runs.size < max_chain_depth
          after_start = proof_apply_start(current)
          transitions_checked += 1_u16
          phases_reached << after_start.phase
          if visited.add?(after_start)
            queue << after_start
          end
        end

        # Move 2: Stop
        after_stop = proof_apply_stop(current)
        transitions_checked += 1_u16
        phases_reached << after_stop.phase
        if visited.add?(after_stop)
          queue << after_stop
        end

        # Move 3: Front leaving run finishes
        if !current.runs.empty? && current.runs.first.stopped?
          after_finish = proof_apply_finish_front_run(current)
          transitions_checked += 1_u16
          phases_reached << after_finish.phase
          if visited.add?(after_finish)
            queue << after_finish
          end
        end
      end

      # All five documented phases are reachable from Stopped.
      phases_reached.size.should eq 5
      Amber::Jobs::Worker::RunPhase.each do |phase|
        phases_reached.should contain(phase), "rule failed: phase #{phase} was not reached from Stopped"
      end

      # Every reachable state drains cleanly once all leaving runs finish.
      drains_checked = 0_u16
      visited.each do |snapshot|
        next if snapshot.runs.empty? || !snapshot.runs.first.stopped?

        drained = snapshot
        while !drained.runs.empty? && drained.runs.first.stopped?
          drained = proof_apply_finish_front_run(drained)
        end

        if Amber::Jobs::Worker.lifecycle_running?(snapshot.phase)
          drained.phase.should eq(Amber::Jobs::Worker::RunPhase::Running),
            "rule failed: every restarted state drains to Running (started at #{snapshot.phase}, ended at #{drained.phase})"
          drained.runs.size.should eq 1
          drained.runs.first.polling?.should be_true
        else
          drained.phase.should eq(Amber::Jobs::Worker::RunPhase::Stopped),
            "rule failed: every stopped or leaving state drains to Stopped (started at #{snapshot.phase}, ended at #{drained.phase})"
          drained.runs.should be_empty
        end
        drains_checked += 1_u16
      end

      visited.size.should eq 16
      transitions_checked.should eq 44_u16
      drains_checked.should eq 14_u16
    end
  end
end
