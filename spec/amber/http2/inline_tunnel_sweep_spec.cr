require "../../spec_helper"

# A tunnel connection stand-in whose handler is at work or back at its
# socket, as the spec sets it, and which lists itself with the sweep the
# way `ServeConnection#start_inline_tunnel_clock` does. The watchdog fiber
# may run on another thread, so every access takes the lock.
private class SweptTunnel
  include Amber::HTTP2::InlineTunnelSweep::SweptConnection

  @lock = Mutex.new
  @is_at_work = false
  @is_listed = false
  @check_count = 0
  @abort_count = 0
  # Whether the next check raises.
  property? raises_on_next_check = false

  def initialize(@sweep : Amber::HTTP2::InlineTunnelSweep)
  end

  # The handler goes back to its work after a read of its own.
  def go_back_to_work : Nil
    @lock.synchronize do
      @is_at_work = true
      unless @is_listed
        @is_listed = true
        @sweep.list_at_work(self)
      end
    end
  end

  # The handler is back in its own socket read.
  def wait_on_socket : Nil
    @lock.synchronize { @is_at_work = false }
  end

  def check_inline_tunnel_clock : Bool
    @lock.synchronize do
      @check_count += 1
      if @raises_on_next_check
        @raises_on_next_check = false
        @is_listed = false
        raise "check failed (spec)"
      end
      @is_listed = false unless @is_at_work
      @is_at_work
    end
  end

  def abort : Nil
    @lock.synchronize { @abort_count += 1 }
  end

  def abort_count : Int32
    @lock.synchronize { @abort_count }
  end

  def check_count : Int32
    @lock.synchronize { @check_count }
  end
end

private def eventually(timeout : Time::Span = 5.seconds, &) : Bool
  deadline = Time.instant + timeout
  until yield
    return false if Time.instant >= deadline
    sleep 5.milliseconds
  end
  true
end

module Amber::HTTP2
  describe InlineTunnelSweep do
    describe "#check_deadlines_for_watchdog" do
      it "checks only the handlers at work: with 800 idle tunnels and one busy handler, a look checks one connection" do
        watchdog = DeadlineWatchdog.new
        sweep = InlineTunnelSweep.new(watchdog)
        list_of_idle_tunnels = Array.new(800) { SweptTunnel.new(sweep) }
        busy_tunnel = SweptTunnel.new(sweep)
        # Every handler went back to work once; then all but one wait on
        # their socket.
        list_of_idle_tunnels.each(&.go_back_to_work)
        busy_tunnel.go_back_to_work
        list_of_idle_tunnels.each(&.wait_on_socket)
        sweep.queued?.should be_true

        # The first look drops the 800 idle tunnels; every later look checks
        # the busy one alone.
        eventually { busy_tunnel.check_count >= 4 }.should be_true
        sweep.last_look_check_count.should eq 1
        list_of_idle_tunnels.all? { |tunnel| tunnel.check_count == 1 }.should be_true
        list_of_idle_tunnels.none? { |tunnel| sweep.lists_at_work?(tunnel) }.should be_true
        sweep.lists_at_work?(busy_tunnel).should be_true

        # Once the busy handler waits on its socket, the sweep stops and the
        # watchdog lets go of it.
        busy_tunnel.wait_on_socket
        eventually { !sweep.queued? }.should be_true
        eventually { watchdog.watched_count == 0 }.should be_true
        sweep.lists_at_work?(busy_tunnel).should be_false
      end

      it "checks no idle tunnel at all: tunnels whose handler never went back to work are never listed" do
        watchdog = DeadlineWatchdog.new
        sweep = InlineTunnelSweep.new(watchdog)
        list_of_idle_tunnels = Array.new(800) { SweptTunnel.new(sweep) }
        busy_tunnel = SweptTunnel.new(sweep)
        busy_tunnel.go_back_to_work

        eventually { busy_tunnel.check_count >= 3 }.should be_true
        sweep.last_look_check_count.should eq 1
        list_of_idle_tunnels.sum(&.check_count).should eq 0
        busy_tunnel.wait_on_socket
        eventually { !sweep.queued? }.should be_true
      end

      it "lists a connection once however often its handler goes back to work, and queues the watchdog once" do
        watchdog = DeadlineWatchdog.new
        sweep = InlineTunnelSweep.new(watchdog)
        tunnel = SweptTunnel.new(sweep)
        100.times { tunnel.go_back_to_work }
        watchdog.watched_count.should eq 1
        watchdog.queued_entry_count.should eq 1
        tunnel.wait_on_socket
        eventually { !sweep.queued? }.should be_true
        tunnel.check_count.should eq 1
      end

      it "queues itself again when a handler goes back to work after the sweep stopped" do
        watchdog = DeadlineWatchdog.new
        sweep = InlineTunnelSweep.new(watchdog)
        tunnel = SweptTunnel.new(sweep)
        tunnel.go_back_to_work
        tunnel.wait_on_socket
        eventually { !sweep.queued? }.should be_true
        eventually { watchdog.watched_count == 0 }.should be_true

        tunnel.go_back_to_work
        sweep.queued?.should be_true
        eventually { tunnel.check_count >= 3 }.should be_true
        tunnel.wait_on_socket
        eventually { !sweep.queued? }.should be_true
      end

      it "aborts a connection whose check raised, drops it, and goes on looking at the others" do
        watchdog = DeadlineWatchdog.new
        sweep = InlineTunnelSweep.new(watchdog)
        failing_tunnel = SweptTunnel.new(sweep)
        busy_tunnel = SweptTunnel.new(sweep)
        failing_tunnel.raises_on_next_check = true
        failing_tunnel.go_back_to_work
        busy_tunnel.go_back_to_work

        eventually { busy_tunnel.check_count >= 3 }.should be_true
        failing_tunnel.abort_count.should eq 1
        failing_tunnel.check_count.should eq 1
        sweep.lists_at_work?(failing_tunnel).should be_false
        busy_tunnel.abort_count.should eq 0
        busy_tunnel.wait_on_socket
        eventually { !sweep.queued? }.should be_true
      end
    end
  end
end
