require "../../spec_helper"

# The order in which the watchdog checked a set of connections. The watchdog
# fiber may run on another thread, so every access takes the lock.
private class CheckOrder
  @lock = Mutex.new
  @list_of_labels = [] of String

  def record(label : String) : Nil
    @lock.synchronize { @list_of_labels << label }
  end

  def list_of_labels : Array(String)
    @lock.synchronize { @list_of_labels.dup }
  end
end

# A connection stand-in that records when the watchdog checked it and
# answers each check as the spec sets it up. The watchdog fiber may run on
# another thread, so every access takes the lock.
private class RecordingConnection
  include Amber::HTTP2::DeadlineWatchdog::WatchedConnection

  @lock = Mutex.new
  @list_of_checked_at = [] of Time::Instant
  @abort_count = 0
  # The pause each check returns (nil: the connection is over).
  @next_pause : Time::Span? = nil
  @raises_on_next_check = false
  @raises_on_every_check = false
  # Runs inside each check, before it returns.
  @on_check : Proc(Nil)? = nil
  # The watchdog `#abort` asks for a check now, as `ServeConnection#abort`
  # does (closing wakes the watchdog).
  @watchdog_woken_by_abort : Amber::HTTP2::DeadlineWatchdog? = nil

  def initialize(@label : String, @check_order : CheckOrder = CheckOrder.new)
  end

  def next_pause=(pause : Time::Span?) : Nil
    @lock.synchronize { @next_pause = pause }
  end

  def raises_on_next_check=(is_raising : Bool) : Nil
    @lock.synchronize { @raises_on_next_check = is_raising }
  end

  def raises_on_every_check=(is_raising : Bool) : Nil
    @lock.synchronize { @raises_on_every_check = is_raising }
  end

  def watchdog_woken_by_abort=(watchdog : Amber::HTTP2::DeadlineWatchdog) : Nil
    @lock.synchronize { @watchdog_woken_by_abort = watchdog }
  end

  def on_check=(hook : Proc(Nil)) : Nil
    @lock.synchronize { @on_check = hook }
  end

  def check_deadlines_for_watchdog : Time::Span?
    @check_order.record(@label)
    hook, is_raising, pause = @lock.synchronize do
      @list_of_checked_at << Time.instant
      is_raising = @raises_on_next_check || @raises_on_every_check
      @raises_on_next_check = false
      {@on_check, is_raising, @next_pause}
    end
    if hook
      hook.call
    end
    raise "check failed" if is_raising
    pause
  end

  def abort : Nil
    watchdog = @lock.synchronize do
      @abort_count += 1
      @watchdog_woken_by_abort
    end
    if watchdog
      watchdog.check_at(self, Time.instant)
    end
  end

  def abort_count : Int32
    @lock.synchronize { @abort_count }
  end

  def list_of_checked_at : Array(Time::Instant)
    @lock.synchronize { @list_of_checked_at.dup }
  end

  def check_count : Int32
    @lock.synchronize { @list_of_checked_at.size }
  end
end

private def watchdog_eventually(timeout : Time::Span = 2.seconds, &) : Bool
  deadline = Time.instant + timeout
  until yield
    return false if Time.instant > deadline
    sleep 5.milliseconds
  end
  true
end

private def live_watchdog_fiber_count : Int32
  count = 0
  Fiber.unsafe_each { |fiber| count += 1 if fiber.name == "amber.http2.watchdog" && !fiber.dead? }
  count
end

describe Amber::HTTP2::DeadlineWatchdog do
  describe "#check_at" do
    it "checks connections in the order they fall due" do
      watchdog = Amber::HTTP2::DeadlineWatchdog.new
      check_order = CheckOrder.new
      late = RecordingConnection.new("late", check_order)
      first = RecordingConnection.new("first", check_order)
      middle = RecordingConnection.new("middle", check_order)
      now = Time.instant
      watchdog.check_at(late, now + 150.milliseconds)
      watchdog.check_at(first, now + 30.milliseconds)
      watchdog.check_at(middle, now + 90.milliseconds)
      watchdog_eventually { check_order.list_of_labels.size == 3 }.should be_true
      check_order.list_of_labels.should eq ["first", "middle", "late"]
      first.list_of_checked_at.first.should be >= now + 30.milliseconds
      late.list_of_checked_at.first.should be >= now + 150.milliseconds
      watchdog.watched_count.should eq 0
    end

    it "checks a connection at once when its due time moves earlier, while the fiber sleeps toward a later one" do
      watchdog = Amber::HTTP2::DeadlineWatchdog.new
      far = RecordingConnection.new("far")
      connection = RecordingConnection.new("moved")
      watchdog.check_at(far, Time.instant + 1.hour)
      watchdog.check_at(connection, Time.instant + 1.hour)
      # The fiber now sleeps toward the far due times.
      sleep 20.milliseconds
      moved_at = Time.instant
      watchdog.check_at(connection, moved_at)
      watchdog_eventually { connection.check_count == 1 }.should be_true
      (connection.list_of_checked_at.first - moved_at).should be < 200.milliseconds
      watchdog.watches?(connection).should be_false
      watchdog.forget(far)
    end

    it "keeps the earlier due time when asked for a later one" do
      watchdog = Amber::HTTP2::DeadlineWatchdog.new
      connection = RecordingConnection.new("connection")
      now = Time.instant
      watchdog.check_at(connection, now + 50.milliseconds)
      watchdog.check_at(connection, now + 1.hour)
      watchdog_eventually { connection.check_count == 1 }.should be_true
      (connection.list_of_checked_at.first - now).should be < 500.milliseconds
    end

    it "queues the next check at the pause a check returns" do
      watchdog = Amber::HTTP2::DeadlineWatchdog.new
      connection = RecordingConnection.new("connection")
      connection.next_pause = 40.milliseconds
      watchdog.check_at(connection, Time.instant)
      watchdog_eventually { connection.check_count >= 3 }.should be_true
      connection.next_pause = nil
      watchdog_eventually { !watchdog.watches?(connection) }.should be_true
      list_of_checked_at = connection.list_of_checked_at
      (list_of_checked_at[1] - list_of_checked_at[0]).should be >= 40.milliseconds
    end
  end

  describe "#forget" do
    it "ends its fiber once the last connection is forgotten, not at the due time it sleeps toward" do
      count_before = live_watchdog_fiber_count
      watchdog = Amber::HTTP2::DeadlineWatchdog.new
      connection = RecordingConnection.new("connection")
      watchdog.check_at(connection, Time.instant + 1.hour)
      live_watchdog_fiber_count.should eq count_before + 1
      # The fiber now sleeps toward the due time an hour away.
      sleep 20.milliseconds
      watchdog.forget(connection)
      watchdog_eventually { live_watchdog_fiber_count == count_before }.should be_true
      connection.check_count.should eq 0
    end

    it "checks a forgotten connection no more" do
      watchdog = Amber::HTTP2::DeadlineWatchdog.new
      connection = RecordingConnection.new("connection")
      watchdog.check_at(connection, Time.instant + 50.milliseconds)
      watchdog.forget(connection)
      watchdog.watched_count.should eq 0
      sleep 200.milliseconds
      connection.check_count.should eq 0
    end

    it "queues no next check for a connection forgotten while its check runs" do
      watchdog = Amber::HTTP2::DeadlineWatchdog.new
      connection = RecordingConnection.new("connection")
      connection.next_pause = 30.milliseconds
      # The connection's teardown and `forget` run while the check finishes.
      connection.on_check = -> { watchdog.forget(connection) }
      watchdog.check_at(connection, Time.instant)
      watchdog_eventually { connection.check_count == 1 }.should be_true
      sleep 150.milliseconds
      connection.check_count.should eq 1
      watchdog.watches?(connection).should be_false
      watchdog.queued_entry_count.should eq 0
    end
  end

  describe "a check that raises" do
    it "aborts a connection whose check raises, and keeps checking it" do
      watchdog = Amber::HTTP2::DeadlineWatchdog.new(retry_after_failed_check: 60.milliseconds)
      connection = RecordingConnection.new("connection")
      connection.watchdog_woken_by_abort = watchdog
      connection.raises_on_next_check = true
      connection.next_pause = nil
      raised_at = Time.instant
      watchdog.check_at(connection, raised_at)
      watchdog_eventually { connection.check_count == 2 }.should be_true
      connection.abort_count.should eq 1
      (connection.list_of_checked_at[1] - connection.list_of_checked_at[0]).should be >= 60.milliseconds
      # The check after the abort found the connection over.
      watchdog_eventually { !watchdog.watches?(connection) }.should be_true
    end

    it "checks a connection whose check keeps raising only at the retry delay, and lets other fibers run" do
      watchdog = Amber::HTTP2::DeadlineWatchdog.new(retry_after_failed_check: 50.milliseconds)
      connection = RecordingConnection.new("connection")
      connection.watchdog_woken_by_abort = watchdog
      connection.raises_on_every_check = true
      watchdog.check_at(connection, Time.instant)
      begin
        # Before the retry delay won over the check for now that the abort
        # queues, the watchdog fiber re-checked in a loop and this fiber
        # never ran again (the spec hung). Slow CI runners oversleep, so the
        # bound on the elapsed time is loose; the spacing of the checks is
        # what holds the rule.
        started_at = Time.instant
        10.times { sleep 20.milliseconds }
        elapsed = Time.instant - started_at
        elapsed.should be < 5.seconds
        list_of_checked_at = connection.list_of_checked_at
        list_of_checked_at.size.should be >= 2
        list_of_checked_at.size.should be <= (elapsed / 50.milliseconds).to_i + 2
        list_of_checked_at.each_cons_pair { |earlier, later| (later - earlier).should be >= 50.milliseconds }
      ensure
        watchdog.forget(connection)
      end
    end
  end

  describe "queue compaction" do
    it "rebuilds its queue once stale entries outnumber the allowance, with few connections" do
      watchdog = Amber::HTTP2::DeadlineWatchdog.new
      allowance = Amber::HTTP2::DeadlineWatchdog::STALE_ENTRY_ALLOWANCE
      list_of_connections = Array.new(10) { |index| RecordingConnection.new("c#{index}") }
      due_at = Time.instant + 1.hour
      1_000.times do |step|
        # Each move earlier leaves the old entry stale.
        watchdog.check_at(list_of_connections[step % 10], due_at - step.milliseconds)
        watchdog.queued_entry_count.should be <= 10 + allowance + 1
      end
      list_of_connections.each { |connection| watchdog.forget(connection) }
      watchdog.queued_entry_count.should be <= allowance + 1
      list_of_connections.sum(&.check_count).should eq 0
    end

    it "lets stale entries grow with the connections watched, so a rebuild comes once per that many" do
      watchdog = Amber::HTTP2::DeadlineWatchdog.new
      live_count = 2_000
      list_of_connections = Array.new(live_count) { |index| RecordingConnection.new("c#{index}") }
      due_at = Time.instant + 1.hour
      list_of_connections.each { |connection| watchdog.check_at(connection, due_at) }
      rebuild_count = 0
      last_size = watchdog.queued_entry_count
      (live_count * 3).times do |step|
        watchdog.check_at(list_of_connections[step % live_count], due_at - (step + 1).milliseconds)
        size = watchdog.queued_entry_count
        rebuild_count += 1 if size < last_size
        last_size = size
        size.should be <= 2 * live_count + 1
      end
      # Each rebuild costs one push per connection; it comes at most once per
      # `live_count` stale entries.
      rebuild_count.should be <= 3
      rebuild_count.should be >= 1
      list_of_connections.each { |connection| watchdog.forget(connection) }
    end
  end
end
