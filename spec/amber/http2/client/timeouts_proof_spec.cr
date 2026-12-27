require "../../../spec_helper"

# Proof of `Amber::HTTP2::Client::TimeLimits` (issue #2451).
#
# Expected results are written as literal facts from issue #2451 so that a
# fault in `TimeLimits`, `Client`, or `Connection` fails the proof and names
# the broken plain-word rule.

private LITERAL_SMALLEST_TIMEOUT = 1.nanosecond
private LITERAL_LARGEST_TIMEOUT  = 2_147_483_647.milliseconds
private LITERAL_WATCHDOG_FLOOR   = 50.milliseconds

private record LiteralSettingFact,
  name : String,
  default : Time::Span?,
  allows_nil : Bool,
  in_constructor : Bool

private LITERAL_SETTING_FACTS = {
  LiteralSettingFact.new("connect_timeout", 10.seconds, false, true),
  LiteralSettingFact.new("read_timeout", 60.seconds, false, true),
  LiteralSettingFact.new("response_head_timeout", nil, true, true),
  LiteralSettingFact.new("body_read_timeout", nil, true, true),
  LiteralSettingFact.new("request_timeout", nil, true, true),
  LiteralSettingFact.new("idle_timeout", 90.seconds, false, true),
  LiteralSettingFact.new("ping_timeout", 20.seconds, false, true),
  LiteralSettingFact.new("http1_idle_timeout", 30.seconds, false, false),
}

private enum IdleProofMove : UInt8
  RequestStarts
  RequestEnds
  TimePassesShort
  TimePassesFull
  ConnectionCloses
end

private record IdleProfile,
  name : String,
  idle_timeout : Time::Span,
  ping_timeout : Time::Span,
  short_step : Time::Span,
  full_step : Time::Span

private IDLE_PROOF_PROFILES = {
  IdleProfile.new("issue #2451 (300 ms idle, 20 s ping)", 300.milliseconds, 20.seconds, 100.milliseconds, 300.milliseconds),
  IdleProfile.new("smallest valid (1 ns idle, 20 s ping)", 1.nanosecond, 20.seconds, 1.nanosecond, 50.milliseconds),
  IdleProfile.new("watchdog floor (50 ms idle, 20 s ping)", 50.milliseconds, 20.seconds, 25.milliseconds, 50.milliseconds),
  IdleProfile.new("equal timeouts (20 s idle, 20 s ping)", 20.seconds, 20.seconds, 10.seconds, 20.seconds),
  IdleProfile.new("largest valid (2147483647 ms idle, 20 s ping)", 2_147_483_647.milliseconds, 20.seconds, 1_000_000_000.milliseconds, 2_147_483_647.milliseconds),
}

# Mirrors `Connection#run_watchdog` in memory with time given as a value.
private struct SimulatedWatchdog
  getter watch : Amber::HTTP2::Client::TimeLimits::IdleWatch
  getter now : Time::Span
  getter next_wakeup : Time::Span?
  getter? running : Bool
  getter goaway_count : UInt32
  getter closed_at : Time::Span?

  def initialize(idle_timeout : Time::Span, @ping_timeout : Time::Span)
    @watch = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(idle_timeout)
    @now = Time::Span.zero
    @running = true
    @goaway_count = 0_u32
    @closed_at = nil
    @next_wakeup = nil
    run_check_at(Time::Span.zero)
  end

  def apply_request_starts : Bool
    move = @watch.request_starts(@now)
    @watch = move.watch
    run_check_at(@now) if move.should_wake_watchdog? && @running
    move.should_wake_watchdog?
  end

  def apply_request_ends : Bool
    move = @watch.request_ends(@now)
    @watch = move.watch
    run_check_at(@now) if move.should_wake_watchdog? && @running
    move.should_wake_watchdog?
  end

  def apply_connection_closes : Bool
    move = @watch.connection_closes
    @watch = move.watch
    run_check_at(@now) if move.should_wake_watchdog? && @running
    move.should_wake_watchdog?
  end

  def apply_time_passes(delta : Time::Span) : Nil
    target = @now + delta
    while @running
      wakeup = @next_wakeup
      break unless wakeup && wakeup <= target
      @now = wakeup
      run_check_at(wakeup)
    end
    @now = target
  end

  private def run_check_at(instant : Time::Span) : Nil
    @watch, decision = @watch.check_at(instant)
    case decision.action
    in .stop?
      @running = false
      @next_wakeup = nil
    in .close_idle?
      @goaway_count += 1_u32
      @closed_at = instant
      @running = false
      @next_wakeup = nil
    in .wait_idle?
      pause = decision.pause
      raise "WaitIdle decision returned nil pause" unless pause
      @next_wakeup = instant + pause
    in .wait_for_requests?
      @next_wakeup = instant + @ping_timeout
    end
  end
end

# Independent literal-rule oracle checked after every single move.
private struct LiteralIdleOracle
  getter open_streams : UInt32 = 0_u32
  getter last_active_at : Time::Span = Time::Span.zero
  getter? closed : Bool = false
  getter goaway_count : UInt32 = 0_u32
  getter closed_at : Time::Span? = nil
  getter now : Time::Span = Time::Span.zero

  def initialize(@idle_timeout : Time::Span)
  end

  def watchdog_deadline : Time::Span
    @idle_timeout >= LITERAL_WATCHDOG_FLOOR ? @idle_timeout : LITERAL_WATCHDOG_FLOOR
  end

  def step(move : IdleProofMove, sim : SimulatedWatchdog, profile : IdleProfile, trace : String) : Tuple(LiteralIdleOracle, SimulatedWatchdog)
    oracle = self
    case move
    in .request_starts?
      expected_wake = !oracle.closed? && oracle.open_streams == 0_u32
      woke = sim.apply_request_starts
      woke.should eq(expected_wake),
        "Rule 9 failed (watchdog wakes only on idle-to-active transition) on #{profile.name} after #{trace}: expected wake=#{expected_wake}, got #{woke}"
      unless oracle.closed?
        oracle = LiteralIdleOracle.new(@idle_timeout, oracle.open_streams + 1_u32, oracle.now, false, oracle.goaway_count, oracle.closed_at, oracle.now)
      end
    in .request_ends?
      expected_wake = !oracle.closed? && oracle.open_streams == 1_u32
      woke = sim.apply_request_ends
      woke.should eq(expected_wake),
        "Rule 9 failed (watchdog wakes only when the last open request ends on an open connection) on #{profile.name} after #{trace}: expected wake=#{expected_wake}, got #{woke}"
      if oracle.open_streams > 0_u32
        oracle = LiteralIdleOracle.new(@idle_timeout, oracle.open_streams - 1_u32, oracle.now, oracle.closed?, oracle.goaway_count, oracle.closed_at, oracle.now)
      end
    in .connection_closes?
      expected_wake = !oracle.closed?
      woke = sim.apply_connection_closes
      woke.should eq(expected_wake),
        "Rule 9 failed (watchdog wakes only on open-to-closed transition) on #{profile.name} after #{trace}: expected wake=#{expected_wake}, got #{woke}"
      oracle = LiteralIdleOracle.new(@idle_timeout, oracle.open_streams, oracle.last_active_at, true, oracle.goaway_count, oracle.closed_at, oracle.now)
    in .time_passes_short?, .time_passes_full?
      delta = move.time_passes_short? ? profile.short_step : profile.full_step
      sim.apply_time_passes(delta)
      next_now = oracle.now + delta
      if !oracle.closed? && oracle.open_streams == 0_u32
        elapsed = next_now - oracle.last_active_at
        deadline = oracle.watchdog_deadline
        if elapsed >= deadline
          oracle = LiteralIdleOracle.new(@idle_timeout, 0_u32, oracle.last_active_at, true, oracle.goaway_count + 1_u32, oracle.last_active_at + deadline, next_now)
        else
          oracle = LiteralIdleOracle.new(@idle_timeout, 0_u32, oracle.last_active_at, false, oracle.goaway_count, oracle.closed_at, next_now)
        end
      else
        oracle = LiteralIdleOracle.new(@idle_timeout, oracle.open_streams, oracle.last_active_at, oracle.closed?, oracle.goaway_count, oracle.closed_at, next_now)
      end
    end

    oracle.verify_rules!(sim, profile, trace)
    {oracle, sim}
  end

  protected def initialize(@idle_timeout : Time::Span, @open_streams : UInt32, @last_active_at : Time::Span,
                           @closed : Bool, @goaway_count : UInt32, @closed_at : Time::Span?, @now : Time::Span)
  end

  def verify_rules!(sim : SimulatedWatchdog, profile : IdleProfile, trace : String) : Nil
    watch = sim.watch
    watch.open_stream_count.should eq(@open_streams),
      "Rule 5/6 failed (open stream count mismatch) on #{profile.name} after #{trace}"

    if @closed
      watch.closed?.should be_true,
        "Rule 7/10 failed (connection must be closed) on #{profile.name} after #{trace}"
      sim.running?.should be_false,
        "Rule 10 failed (watchdog must stop once connection is closed) on #{profile.name} after #{trace}"
      sim.goaway_count.should eq(@goaway_count),
        "Rule 7/10 failed (idle GOAWAY count mismatch: expected #{@goaway_count}, got #{sim.goaway_count}) on #{profile.name} after #{trace}"
      sim.closed_at.should eq(@closed_at),
        "Rule 7 failed (idle close instant mismatch: expected #{@closed_at}, got #{sim.closed_at}) on #{profile.name} after #{trace}"
      watch.decide_at(@now).action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::Stop),
        "Rule 10 failed (closed connection must return Stop) on #{profile.name} after #{trace}"
      return
    end

    watch.closed?.should be_false,
      "Rule 5/8 failed (open connection closed early) on #{profile.name} after #{trace}"
    sim.goaway_count.should eq(0_u32),
      "Rule 5/8 failed (unexpected idle GOAWAY while connection must stay open) on #{profile.name} after #{trace}"

    if @open_streams > 0_u32
      watch.decide_at(@now).action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::WaitForRequests),
        "Rule 5 failed (open request must keep connection alive) on #{profile.name} after #{trace}"
      watch.decide_at(@now + @idle_timeout + 1.nanosecond).action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::WaitForRequests),
        "Rule 5 failed (open request must keep connection alive past idle_timeout) on #{profile.name} after #{trace}"
    else
      before_deadline = @last_active_at + @idle_timeout - 1.nanosecond
      at_deadline = @last_active_at + @idle_timeout
      watch.decide_at(before_deadline).action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::WaitIdle),
        "Rule 8 failed (idle connection must stay open 1 ns before idle_timeout) on #{profile.name} after #{trace}"
      watch.decide_at(at_deadline).action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::CloseIdle),
        "Rule 7 failed (idle connection must close at exact idle_timeout) on #{profile.name} after #{trace}"
    end
  end
end

private def walk_idle_sequences(profile : IdleProfile, max_depth : UInt8) : UInt32
  moves = {
    IdleProofMove::RequestStarts,
    IdleProofMove::RequestEnds,
    IdleProofMove::TimePassesShort,
    IdleProofMove::TimePassesFull,
    IdleProofMove::ConnectionCloses,
  }
  checked_steps = 0_u32
  # Iterative DFS over every move sequence of length 1..max_depth.
  stack = [{LiteralIdleOracle.new(profile.idle_timeout), SimulatedWatchdog.new(profile.idle_timeout, profile.ping_timeout), 0_u8, ""}]
  until stack.empty?
    oracle, sim, depth, trace = stack.pop
    next if depth >= max_depth
    next_depth = depth + 1_u8
    moves.each do |move|
      next_trace = trace.empty? ? move.to_s : "#{trace} -> #{move}"
      next_oracle, next_sim = oracle.step(move, sim, profile, next_trace)
      checked_steps += 1_u32
      stack.push({next_oracle, next_sim, next_depth, next_trace}) if next_depth < max_depth
    end
  end
  checked_steps
end

describe Amber::HTTP2::Client::TimeLimits do
  describe ".check" do
    it "matches the literal settings, defaults, optionality, and valid range from issue #2451" do
      Amber::HTTP2::Client::TimeLimits::SMALLEST.should eq(LITERAL_SMALLEST_TIMEOUT)
      Amber::HTTP2::Client::TimeLimits::LARGEST.should eq(LITERAL_LARGEST_TIMEOUT)
      Amber::HTTP2::Client::MAX_READ_TIMEOUT.should eq(LITERAL_LARGEST_TIMEOUT)
      Amber::HTTP2::Client::TimeLimits::SETTINGS.size.should eq(LITERAL_SETTING_FACTS.size)

      Amber::HTTP2::Client::TimeLimits::SETTINGS.each_with_index do |rule, index|
        fact = LITERAL_SETTING_FACTS[index]
        rule.label.should eq(fact.name)
        rule.default.should eq(fact.default)
        rule.allows_nil?.should eq(fact.allows_nil)
        rule.in_constructor?.should eq(fact.in_constructor)
      end
    end

    context "at the boundary: smallest (1 ns) and largest (2,147,483,647 ms) for every setting" do
      it "accepts both endpoints for all eight client timeouts" do
        accepted_edges = {LITERAL_SMALLEST_TIMEOUT, LITERAL_LARGEST_TIMEOUT}
        Amber::HTTP2::Client::TimeLimits::SETTINGS.each_with_index do |rule, index|
          fact = LITERAL_SETTING_FACTS[index]
          accepted_edges.each do |good_value|
            Amber::HTTP2::Client::TimeLimits.check(rule.setting, good_value).should eq(good_value),
              "Rule 3 failed (valid edge accepted) for #{fact.name} with #{good_value}"
          end
        end
      end
    end

    context "just past the boundary: zero, negative, one nanosecond past max, and extremes" do
      it "refuses every out-of-range span with ArgumentError naming the setting" do
        refused_low = {Time::Span::MIN, -1.nanosecond, Time::Span.zero}
        refused_high = {LITERAL_LARGEST_TIMEOUT + 1.nanosecond, Time::Span::MAX}

        Amber::HTTP2::Client::TimeLimits::SETTINGS.each_with_index do |rule, index|
          fact = LITERAL_SETTING_FACTS[index]
          low_message = "#{fact.name} must be positive"
          high_message = "#{fact.name} must be at most 2147483647 milliseconds"

          refused_low.each do |bad_value|
            error = expect_raises(ArgumentError, low_message) do
              Amber::HTTP2::Client::TimeLimits.check(rule.setting, bad_value)
            end
            error.message.should eq(low_message),
              "Rule 1 failed (positive bound) for #{fact.name} with #{bad_value}"
          end

          refused_high.each do |bad_value|
            error = expect_raises(ArgumentError, high_message) do
              Amber::HTTP2::Client::TimeLimits.check(rule.setting, bad_value)
            end
            error.message.should eq(high_message),
              "Rule 2 failed (upper bound) for #{fact.name} with #{bad_value}"
          end
        end
      end
    end
  end

  describe ".check_optional" do
    it "accepts nil for the three optional timeouts and returns valid spans unchanged" do
      Amber::HTTP2::Client::TimeLimits::SETTINGS.each_with_index do |rule, index|
        fact = LITERAL_SETTING_FACTS[index]
        Amber::HTTP2::Client::TimeLimits.check_optional(rule.setting, 5.seconds).should eq(5.seconds)
        if fact.allows_nil
          Amber::HTTP2::Client::TimeLimits.check_optional(rule.setting, nil).should be_nil,
            "Rule 4 failed (optional setting must accept nil) for #{fact.name}"
        end
      end
    end

    context "at the boundary: 1 ns, 2,147,483,647 ms, and nil where allowed" do
      it "accepts both span endpoints for every setting" do
        {LITERAL_SMALLEST_TIMEOUT, LITERAL_LARGEST_TIMEOUT}.each do |good_value|
          Amber::HTTP2::Client::TimeLimits::SETTINGS.each do |rule|
            Amber::HTTP2::Client::TimeLimits.check_optional(rule.setting, good_value).should eq(good_value)
          end
        end
      end
    end

    context "just past the boundary: nil on required timeouts and out-of-range spans" do
      it "raises ArgumentError naming the setting" do
        refused_low = {Time::Span::MIN, -1.nanosecond, Time::Span.zero}
        refused_high = {LITERAL_LARGEST_TIMEOUT + 1.nanosecond, Time::Span::MAX}

        Amber::HTTP2::Client::TimeLimits::SETTINGS.each_with_index do |rule, index|
          fact = LITERAL_SETTING_FACTS[index]
          low_message = "#{fact.name} must be positive"
          high_message = "#{fact.name} must be at most 2147483647 milliseconds"

          unless fact.allows_nil
            expect_raises(ArgumentError, low_message) do
              Amber::HTTP2::Client::TimeLimits.check_optional(rule.setting, nil)
            end
          end

          refused_low.each do |bad_value|
            expect_raises(ArgumentError, low_message) do
              Amber::HTTP2::Client::TimeLimits.check_optional(rule.setting, bad_value)
            end
          end

          refused_high.each do |bad_value|
            expect_raises(ArgumentError, high_message) do
              Amber::HTTP2::Client::TimeLimits.check_optional(rule.setting, bad_value)
            end
          end
        end
      end
    end
  end

  describe Amber::HTTP2::Client::TimeLimits::IdleWatch do
    describe "#request_starts" do
      it "increments open streams and wakes the watchdog on idle-to-active transition" do
        watch = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds)
        first = watch.request_starts(100.milliseconds)
        first.should_wake_watchdog?.should be_true
        first.watch.open_stream_count.should eq(1_u32)
        first.watch.last_active_at.should eq(100.milliseconds)
      end

      context "at the boundary: second concurrent request while already active" do
        it "does not wake the watchdog again" do
          watch = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds)
          first = watch.request_starts(100.milliseconds).watch
          second = first.request_starts(150.milliseconds)
          second.should_wake_watchdog?.should be_false
          second.watch.open_stream_count.should eq(2_u32)
        end
      end

      context "just past the boundary: closed watch and invalid idle_timeout" do
        it "refuses invalid idle_timeout on construction and keeps a closed watch closed" do
          expect_raises(ArgumentError, "idle_timeout must be positive") do
            Amber::HTTP2::Client::TimeLimits::IdleWatch.new(Time::Span.zero)
          end
          expect_raises(ArgumentError, "idle_timeout must be at most 2147483647 milliseconds") do
            Amber::HTTP2::Client::TimeLimits::IdleWatch.new(LITERAL_LARGEST_TIMEOUT + 1.nanosecond)
          end
          closed = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds).connection_closes.watch
          move = closed.request_starts(10.milliseconds)
          move.should_wake_watchdog?.should be_false
          move.watch.closed?.should be_true
          move.watch.open_stream_count.should eq(0_u32)
        end
      end
    end

    describe "#request_ends" do
      it "wakes the watchdog when the last open request ends on an open connection" do
        active = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds).request_starts(10.milliseconds).watch
        ended = active.request_ends(50.milliseconds)
        ended.should_wake_watchdog?.should be_true
        ended.watch.open_stream_count.should eq(0_u32)
        ended.watch.last_active_at.should eq(50.milliseconds)
      end

      context "at the boundary: one request ends while another remains open" do
        it "leaves the watchdog asleep" do
          two = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds)
            .request_starts(10.milliseconds).watch
            .request_starts(20.milliseconds).watch
          one = two.request_ends(30.milliseconds)
          one.should_wake_watchdog?.should be_false
          one.watch.open_stream_count.should eq(1_u32)
        end
      end

      context "just past the boundary: request_ends when no stream is open" do
        it "is a no-op and does not underflow or wake" do
          idle = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds)
          move = idle.request_ends(10.milliseconds)
          move.should_wake_watchdog?.should be_false
          move.watch.open_stream_count.should eq(0_u32)
          expect_raises(ArgumentError, "idle_timeout must be positive") do
            Amber::HTTP2::Client::TimeLimits::IdleWatch.new(-1.nanosecond)
          end
        end
      end
    end

    describe "#connection_closes" do
      it "marks an open watch closed and wakes the watchdog once" do
        open_watch = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds)
        first = open_watch.connection_closes
        first.should_wake_watchdog?.should be_true
        first.watch.closed?.should be_true
      end

      context "at the boundary: closing while requests are open" do
        it "marks closed and wakes the watchdog" do
          active = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds).request_starts(5.milliseconds).watch
          closed = active.connection_closes
          closed.should_wake_watchdog?.should be_true
          closed.watch.closed?.should be_true
        end
      end

      context "just past the boundary: closing an already-closed watch" do
        it "does not wake the watchdog a second time" do
          closed = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds).connection_closes.watch
          again = closed.connection_closes
          again.should_wake_watchdog?.should be_false
          again.watch.closed?.should be_true
          expect_raises(ArgumentError, "idle_timeout must be at most 2147483647 milliseconds") do
            Amber::HTTP2::Client::TimeLimits::IdleWatch.new(Time::Span::MAX)
          end
        end
      end
    end

    describe "#decide_at" do
      it "returns CloseIdle at idle_timeout when idle and WaitForRequests while a request is open" do
        idle = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds)
        idle.decide_at(300.milliseconds).action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::CloseIdle)
        active = idle.request_starts(10.milliseconds).watch
        active.decide_at(500.milliseconds).action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::WaitForRequests)
      end

      context "at the boundary: 1 nanosecond before idle_timeout vs exact idle_timeout" do
        it "stays open 1 ns before and closes at exact idle_timeout" do
          idle = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds)
          before = idle.decide_at(299_999_999.nanoseconds)
          before.action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::WaitIdle)
          before.pause.should eq(LITERAL_WATCHDOG_FLOOR)
          idle.decide_at(300.milliseconds).action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::CloseIdle)
        end
      end

      context "just past the boundary: past idle_timeout and after close" do
        it "closes past idle_timeout and returns Stop once closed" do
          idle = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds)
          idle.decide_at(300.milliseconds + 1.nanosecond).action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::CloseIdle)
          closed = idle.connection_closes.watch
          closed.decide_at(300.milliseconds + 1.nanosecond).action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::Stop)
          expect_raises(ArgumentError, "idle_timeout must be positive") do
            Amber::HTTP2::Client::TimeLimits::IdleWatch.new(Time::Span::MIN)
          end
        end
      end
    end

    describe "#check_at" do
      it "walks every move order of request starts, request ends, time passes, and connection closes in memory" do
        total_steps = 0_u32
        IDLE_PROOF_PROFILES.each do |profile|
          total_steps += walk_idle_sequences(profile, 5_u8)
        end
        # 5 profiles * (5 + 25 + 125 + 625 + 3125) = 19,525 step transitions checked.
        total_steps.should eq(19_525_u32)
      end

      context "at the boundary: issue #2451 idle scenario (300 ms idle, 20 s ping)" do
        it "closes at exact 300 ms after the last request ends, not 20 s" do
          sim = SimulatedWatchdog.new(300.milliseconds, 20.seconds)
          sim.apply_request_starts.should be_true
          sim.next_wakeup.should eq(20.seconds)
          sim.apply_request_ends.should be_true
          sim.next_wakeup.should eq(300.milliseconds)
          sim.apply_time_passes(299_999_999.nanoseconds)
          sim.watch.closed?.should be_false
          sim.goaway_count.should eq(0_u32)
          sim.apply_time_passes(1.nanosecond)
          sim.watch.closed?.should be_true
          sim.goaway_count.should eq(1_u32)
          sim.closed_at.should eq(300.milliseconds)
        end
      end

      context "just past the boundary: check_at after CloseIdle does not close a second time" do
        it "returns Stop on every later check" do
          idle = Amber::HTTP2::Client::TimeLimits::IdleWatch.new(300.milliseconds)
          closed_watch, first_decision = idle.check_at(300.milliseconds)
          first_decision.action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::CloseIdle)
          closed_watch.closed?.should be_true
          same_watch, second_decision = closed_watch.check_at(600.milliseconds)
          second_decision.action.should eq(Amber::HTTP2::Client::TimeLimits::IdleAction::Stop)
          same_watch.closed?.should be_true
          expect_raises(ArgumentError, "idle_timeout must be at most 2147483647 milliseconds") do
            Amber::HTTP2::Client::TimeLimits::IdleWatch.new(LITERAL_LARGEST_TIMEOUT + 1.nanosecond)
          end
        end
      end
    end
  end
end

describe Amber::HTTP2::Client do
  describe "#connect_timeout=" do
    it "stores a valid connect_timeout via setter, constructor, and URI constructor" do
      uri = URI.parse("http://localhost")
      client = Amber::HTTP2::Client.new("localhost")
      client.connect_timeout = 5.seconds
      client.connect_timeout.should eq(5.seconds)
      Amber::HTTP2::Client.new(uri, connect_timeout: 5.seconds).connect_timeout.should eq(5.seconds)
    end

    context "at the boundary: 1 ns and 2,147,483,647 ms" do
      it "accepts both endpoints via setter and URI constructor" do
        uri = URI.parse("http://localhost")
        {LITERAL_SMALLEST_TIMEOUT, LITERAL_LARGEST_TIMEOUT}.each do |good_value|
          client = Amber::HTTP2::Client.new("localhost")
          client.connect_timeout = good_value
          client.connect_timeout.should eq(good_value)
          Amber::HTTP2::Client.new(uri, connect_timeout: good_value).connect_timeout.should eq(good_value)
        end
      end
    end

    context "just past the boundary: zero, negative, and past 2,147,483,647 ms" do
      it "raises ArgumentError and preserves the last valid value" do
        uri = URI.parse("http://localhost")
        client = Amber::HTTP2::Client.new("localhost", connect_timeout: 2.seconds)
        {Time::Span::MIN, -1.nanosecond, Time::Span.zero}.each do |bad_value|
          expect_raises(ArgumentError, "connect_timeout must be positive") { client.connect_timeout = bad_value }
          expect_raises(ArgumentError, "connect_timeout must be positive") { Amber::HTTP2::Client.new(uri, connect_timeout: bad_value) }
        end
        {LITERAL_LARGEST_TIMEOUT + 1.nanosecond, Time::Span::MAX}.each do |bad_value|
          expect_raises(ArgumentError, "connect_timeout must be at most 2147483647 milliseconds") { client.connect_timeout = bad_value }
          expect_raises(ArgumentError, "connect_timeout must be at most 2147483647 milliseconds") { Amber::HTTP2::Client.new(uri, connect_timeout: bad_value) }
        end
        client.connect_timeout.should eq(2.seconds)
      end
    end
  end

  describe "#response_head_timeout=" do
    it "stores a valid response_head_timeout or nil via setter and URI constructor" do
      uri = URI.parse("http://localhost")
      client = Amber::HTTP2::Client.new("localhost")
      client.response_head_timeout = 5.seconds
      client.response_head_timeout.should eq(5.seconds)
      client.response_head_timeout = nil
      client.response_head_timeout.should be_nil
      Amber::HTTP2::Client.new(uri, response_head_timeout: 5.seconds).response_head_timeout.should eq(5.seconds)
    end

    context "at the boundary: 1 ns, 2,147,483,647 ms, and nil" do
      it "accepts both endpoints and nil" do
        uri = URI.parse("http://localhost")
        {LITERAL_SMALLEST_TIMEOUT, LITERAL_LARGEST_TIMEOUT}.each do |good_value|
          client = Amber::HTTP2::Client.new("localhost")
          client.response_head_timeout = good_value
          client.response_head_timeout.should eq(good_value)
          Amber::HTTP2::Client.new(uri, response_head_timeout: good_value).response_head_timeout.should eq(good_value)
        end
        Amber::HTTP2::Client.new(uri, response_head_timeout: nil).response_head_timeout.should be_nil
      end
    end

    context "just past the boundary: zero, negative, and past 2,147,483,647 ms" do
      it "raises ArgumentError and preserves the last valid value" do
        uri = URI.parse("http://localhost")
        client = Amber::HTTP2::Client.new("localhost", response_head_timeout: 2.seconds)
        {Time::Span::MIN, -1.nanosecond, Time::Span.zero}.each do |bad_value|
          expect_raises(ArgumentError, "response_head_timeout must be positive") { client.response_head_timeout = bad_value }
          expect_raises(ArgumentError, "response_head_timeout must be positive") { Amber::HTTP2::Client.new(uri, response_head_timeout: bad_value) }
        end
        {LITERAL_LARGEST_TIMEOUT + 1.nanosecond, Time::Span::MAX}.each do |bad_value|
          expect_raises(ArgumentError, "response_head_timeout must be at most 2147483647 milliseconds") { client.response_head_timeout = bad_value }
          expect_raises(ArgumentError, "response_head_timeout must be at most 2147483647 milliseconds") { Amber::HTTP2::Client.new(uri, response_head_timeout: bad_value) }
        end
        client.response_head_timeout.should eq(2.seconds)
      end
    end
  end

  describe "#body_read_timeout=" do
    it "stores a valid body_read_timeout or nil via setter and URI constructor" do
      uri = URI.parse("http://localhost")
      client = Amber::HTTP2::Client.new("localhost")
      client.body_read_timeout = 5.seconds
      client.body_read_timeout.should eq(5.seconds)
      client.body_read_timeout = nil
      client.body_read_timeout.should be_nil
      Amber::HTTP2::Client.new(uri, body_read_timeout: 5.seconds).body_read_timeout.should eq(5.seconds)
    end

    context "at the boundary: 1 ns, 2,147,483,647 ms, and nil" do
      it "accepts both endpoints and nil" do
        uri = URI.parse("http://localhost")
        {LITERAL_SMALLEST_TIMEOUT, LITERAL_LARGEST_TIMEOUT}.each do |good_value|
          client = Amber::HTTP2::Client.new("localhost")
          client.body_read_timeout = good_value
          client.body_read_timeout.should eq(good_value)
          Amber::HTTP2::Client.new(uri, body_read_timeout: good_value).body_read_timeout.should eq(good_value)
        end
        Amber::HTTP2::Client.new(uri, body_read_timeout: nil).body_read_timeout.should be_nil
      end
    end

    context "just past the boundary: zero, negative, and past 2,147,483,647 ms" do
      it "raises ArgumentError and preserves the last valid value" do
        uri = URI.parse("http://localhost")
        client = Amber::HTTP2::Client.new("localhost", body_read_timeout: 2.seconds)
        {Time::Span::MIN, -1.nanosecond, Time::Span.zero}.each do |bad_value|
          expect_raises(ArgumentError, "body_read_timeout must be positive") { client.body_read_timeout = bad_value }
          expect_raises(ArgumentError, "body_read_timeout must be positive") { Amber::HTTP2::Client.new(uri, body_read_timeout: bad_value) }
        end
        {LITERAL_LARGEST_TIMEOUT + 1.nanosecond, Time::Span::MAX}.each do |bad_value|
          expect_raises(ArgumentError, "body_read_timeout must be at most 2147483647 milliseconds") { client.body_read_timeout = bad_value }
          expect_raises(ArgumentError, "body_read_timeout must be at most 2147483647 milliseconds") { Amber::HTTP2::Client.new(uri, body_read_timeout: bad_value) }
        end
        client.body_read_timeout.should eq(2.seconds)
      end
    end
  end

  describe "#request_timeout=" do
    it "stores a valid request_timeout or nil via setter and URI constructor" do
      uri = URI.parse("http://localhost")
      client = Amber::HTTP2::Client.new("localhost")
      client.request_timeout = 5.seconds
      client.request_timeout.should eq(5.seconds)
      client.request_timeout = nil
      client.request_timeout.should be_nil
      Amber::HTTP2::Client.new(uri, request_timeout: 5.seconds).request_timeout.should eq(5.seconds)
    end

    context "at the boundary: 1 ns, 2,147,483,647 ms, and nil" do
      it "accepts both endpoints and nil" do
        uri = URI.parse("http://localhost")
        {LITERAL_SMALLEST_TIMEOUT, LITERAL_LARGEST_TIMEOUT}.each do |good_value|
          client = Amber::HTTP2::Client.new("localhost")
          client.request_timeout = good_value
          client.request_timeout.should eq(good_value)
          Amber::HTTP2::Client.new(uri, request_timeout: good_value).request_timeout.should eq(good_value)
        end
        Amber::HTTP2::Client.new(uri, request_timeout: nil).request_timeout.should be_nil
      end
    end

    context "just past the boundary: zero, negative, and past 2,147,483,647 ms" do
      it "raises ArgumentError and preserves the last valid value" do
        uri = URI.parse("http://localhost")
        client = Amber::HTTP2::Client.new("localhost", request_timeout: 2.seconds)
        {Time::Span::MIN, -1.nanosecond, Time::Span.zero}.each do |bad_value|
          expect_raises(ArgumentError, "request_timeout must be positive") { client.request_timeout = bad_value }
          expect_raises(ArgumentError, "request_timeout must be positive") { Amber::HTTP2::Client.new(uri, request_timeout: bad_value) }
        end
        {LITERAL_LARGEST_TIMEOUT + 1.nanosecond, Time::Span::MAX}.each do |bad_value|
          expect_raises(ArgumentError, "request_timeout must be at most 2147483647 milliseconds") { client.request_timeout = bad_value }
          expect_raises(ArgumentError, "request_timeout must be at most 2147483647 milliseconds") { Amber::HTTP2::Client.new(uri, request_timeout: bad_value) }
        end
        client.request_timeout.should eq(2.seconds)
      end
    end
  end

  describe "#idle_timeout=" do
    it "stores a valid idle_timeout via setter, constructor, and URI constructor" do
      uri = URI.parse("http://localhost")
      client = Amber::HTTP2::Client.new("localhost")
      client.idle_timeout = 5.seconds
      client.idle_timeout.should eq(5.seconds)
      Amber::HTTP2::Client.new(uri, idle_timeout: 5.seconds).idle_timeout.should eq(5.seconds)
    end

    context "at the boundary: 1 ns and 2,147,483,647 ms" do
      it "accepts both endpoints via setter and URI constructor" do
        uri = URI.parse("http://localhost")
        {LITERAL_SMALLEST_TIMEOUT, LITERAL_LARGEST_TIMEOUT}.each do |good_value|
          client = Amber::HTTP2::Client.new("localhost")
          client.idle_timeout = good_value
          client.idle_timeout.should eq(good_value)
          Amber::HTTP2::Client.new(uri, idle_timeout: good_value).idle_timeout.should eq(good_value)
        end
      end
    end

    context "just past the boundary: zero, negative, and past 2,147,483,647 ms" do
      it "raises ArgumentError and preserves the last valid value" do
        uri = URI.parse("http://localhost")
        client = Amber::HTTP2::Client.new("localhost", idle_timeout: 2.seconds)
        {Time::Span::MIN, -1.nanosecond, Time::Span.zero}.each do |bad_value|
          expect_raises(ArgumentError, "idle_timeout must be positive") { client.idle_timeout = bad_value }
          expect_raises(ArgumentError, "idle_timeout must be positive") { Amber::HTTP2::Client.new(uri, idle_timeout: bad_value) }
        end
        {LITERAL_LARGEST_TIMEOUT + 1.nanosecond, Time::Span::MAX}.each do |bad_value|
          expect_raises(ArgumentError, "idle_timeout must be at most 2147483647 milliseconds") { client.idle_timeout = bad_value }
          expect_raises(ArgumentError, "idle_timeout must be at most 2147483647 milliseconds") { Amber::HTTP2::Client.new(uri, idle_timeout: bad_value) }
        end
        client.idle_timeout.should eq(2.seconds)
      end
    end
  end

  describe "#ping_timeout=" do
    it "stores a valid ping_timeout via setter, constructor, and URI constructor" do
      uri = URI.parse("http://localhost")
      client = Amber::HTTP2::Client.new("localhost")
      client.ping_timeout = 5.seconds
      client.ping_timeout.should eq(5.seconds)
      Amber::HTTP2::Client.new(uri, ping_timeout: 5.seconds).ping_timeout.should eq(5.seconds)
    end

    context "at the boundary: 1 ns and 2,147,483,647 ms" do
      it "accepts both endpoints via setter and URI constructor" do
        uri = URI.parse("http://localhost")
        {LITERAL_SMALLEST_TIMEOUT, LITERAL_LARGEST_TIMEOUT}.each do |good_value|
          client = Amber::HTTP2::Client.new("localhost")
          client.ping_timeout = good_value
          client.ping_timeout.should eq(good_value)
          Amber::HTTP2::Client.new(uri, ping_timeout: good_value).ping_timeout.should eq(good_value)
        end
      end
    end

    context "just past the boundary: zero, negative, and past 2,147,483,647 ms" do
      it "raises ArgumentError and preserves the last valid value" do
        uri = URI.parse("http://localhost")
        client = Amber::HTTP2::Client.new("localhost", ping_timeout: 2.seconds)
        {Time::Span::MIN, -1.nanosecond, Time::Span.zero}.each do |bad_value|
          expect_raises(ArgumentError, "ping_timeout must be positive") { client.ping_timeout = bad_value }
          expect_raises(ArgumentError, "ping_timeout must be positive") { Amber::HTTP2::Client.new(uri, ping_timeout: bad_value) }
        end
        {LITERAL_LARGEST_TIMEOUT + 1.nanosecond, Time::Span::MAX}.each do |bad_value|
          expect_raises(ArgumentError, "ping_timeout must be at most 2147483647 milliseconds") { client.ping_timeout = bad_value }
          expect_raises(ArgumentError, "ping_timeout must be at most 2147483647 milliseconds") { Amber::HTTP2::Client.new(uri, ping_timeout: bad_value) }
        end
        client.ping_timeout.should eq(2.seconds)
      end
    end
  end

  describe "#http1_idle_timeout=" do
    it "stores a valid http1_idle_timeout" do
      client = Amber::HTTP2::Client.new("localhost")
      client.http1_idle_timeout = 5.seconds
      client.http1_idle_timeout.should eq(5.seconds)
    end

    context "at the boundary: 1 ns and 2,147,483,647 ms" do
      it "accepts both endpoints" do
        client = Amber::HTTP2::Client.new("localhost")
        {LITERAL_SMALLEST_TIMEOUT, LITERAL_LARGEST_TIMEOUT}.each do |good_value|
          client.http1_idle_timeout = good_value
          client.http1_idle_timeout.should eq(good_value)
        end
      end
    end

    context "just past the boundary: zero, negative, and past 2,147,483,647 ms" do
      it "raises ArgumentError and preserves the last valid value" do
        client = Amber::HTTP2::Client.new("localhost")
        client.http1_idle_timeout = 2.seconds
        {Time::Span::MIN, -1.nanosecond, Time::Span.zero}.each do |bad_value|
          expect_raises(ArgumentError, "http1_idle_timeout must be positive") do
            client.http1_idle_timeout = bad_value
          end
        end
        {LITERAL_LARGEST_TIMEOUT + 1.nanosecond, Time::Span::MAX}.each do |bad_value|
          expect_raises(ArgumentError, "http1_idle_timeout must be at most 2147483647 milliseconds") do
            client.http1_idle_timeout = bad_value
          end
        end
        client.http1_idle_timeout.should eq(2.seconds)
      end
    end
  end
end
