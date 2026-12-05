require "../../spec_helper"

# A connection stand-in that records when the watchdog checked it and
# answers each check as the spec sets it up.
private class RecordingConnection
  include Amber::HTTP2::DeadlineWatchdog::WatchedConnection

  getter label : String
  getter list_of_checked_at = [] of Time::Instant
  getter abort_count = 0
  # The pause each check returns (nil: the connection is over).
  property next_pause : Time::Span? = nil
  property? raises_on_next_check = false
  # Runs inside each check, before it returns.
  property on_check : Proc(Nil)? = nil

  def initialize(@label : String, @list_of_check_labels : Array(String) = [] of String)
  end

  def check_deadlines_for_watchdog : Time::Span?
    @list_of_checked_at << Time.instant
    @list_of_check_labels << @label
    if hook = @on_check
      hook.call
    end
    if raises_on_next_check?
      @raises_on_next_check = false
      raise "check failed"
    end
    @next_pause
  end

  def abort : Nil
    @abort_count += 1
  end

  def check_count : Int32
    @list_of_checked_at.size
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
      list_of_check_labels = [] of String
      late = RecordingConnection.new("late", list_of_check_labels)
      first = RecordingConnection.new("first", list_of_check_labels)
      middle = RecordingConnection.new("middle", list_of_check_labels)
      now = Time.instant
      watchdog.check_at(late, now + 150.milliseconds)
      watchdog.check_at(first, now + 30.milliseconds)
      watchdog.check_at(middle, now + 90.milliseconds)
      watchdog_eventually { list_of_check_labels.size == 3 }.should be_true
      list_of_check_labels.should eq ["first", "middle", "late"]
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
