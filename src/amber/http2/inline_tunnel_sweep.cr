module Amber::HTTP2
  # :nodoc:
  #
  # Holds the inline serve limit (`ServeConnection::INLINE_SERVE_LIMIT`) of
  # every tunnel the reader serves itself (a WebSocket alone on its
  # connection), with one look at all of them every `INTERVAL` instead of a
  # watchdog check per connection per read.
  #
  # The handler of such a tunnel reads the socket itself and goes back to
  # its own work after almost every read: one inbound WebSocket message, one
  # read. Timing each of those with its own watchdog check cost a queue
  # push, a watchdog wakeup and a timer syscall per inbound message, for a
  # check that almost never found the handler still at work. Instead, the
  # read only stamps when the handler went back to its work
  # (`ServeConnection#start_inline_tunnel_clock`), and this sweep, queued on
  # `DeadlineWatchdog` like a connection, looks at every watched tunnel and
  # hands reading off for those whose handler has worked past its limit. A
  # handler that works too long is therefore handed off at most `INTERVAL`
  # after its limit, however many tunnels are open; the sweep costs one
  # wakeup per `INTERVAL` while any tunnel's handler is at work, and none
  # once every handler waits on its socket.
  #
  # A tunnel is watched from the moment its stream is served inline
  # (`#watch`) until it ends or its connection does (`#forget`).
  #
  # Lock order: a connection's lock, then the sweep's, then the watchdog's.
  # The sweep never holds its own lock while it looks at a connection.
  class InlineTunnelSweep
    include DeadlineWatchdog::WatchedConnection

    # How often the sweep looks while any watched tunnel's handler is at
    # work: half the shortest watchdog pause, so a handler is handed off
    # between its limit and its limit plus this interval.
    INTERVAL = ServeConnection::SHORTEST_WATCHDOG_PAUSE / 2

    # The one sweep of the process.
    INSTANCE = new

    @lock = Mutex.new
    @set_of_connections = Set(ServeConnection).new
    # The connections of the current look, reused between looks.
    @list_of_connections_to_check = [] of ServeConnection
    # Whether the sweep is queued on the watchdog or running.
    @is_queued = Atomic(Bool).new(false)

    def initialize(@watchdog : DeadlineWatchdog = DeadlineWatchdog::INSTANCE)
    end

    # Watches the inline tunnel of *connection* until `#forget`.
    def watch(connection : ServeConnection) : Nil
      @lock.synchronize { @set_of_connections << connection }
    end

    # Stops watching *connection*.
    def forget(connection : ServeConnection) : Nil
      @lock.synchronize { @set_of_connections.delete(connection) }
    end

    # Makes sure a look is queued, now that a watched tunnel's handler went
    # back to its work. Costs one atomic read while the sweep is queued
    # already, which it is whenever a handler is at work.
    def keep_sweeping : Nil
      return if @is_queued.get
      return unless @is_queued.compare_and_set(false, true)[1]
      @watchdog.check_at(self, Time.instant + INTERVAL)
    end

    # Returns `true` while *connection* is watched (for specs).
    def watches?(connection : ServeConnection) : Bool
      @lock.synchronize { @set_of_connections.includes?(connection) }
    end

    # Returns `true` while a look is queued (for specs).
    def queued? : Bool
      @is_queued.get
    end

    # Called by `DeadlineWatchdog`: looks at every watched tunnel and
    # returns `INTERVAL` while any handler is still at work, or nil once
    # none is, which ends the sweep until the next `#keep_sweeping`.
    def check_deadlines_for_watchdog : Time::Span?
      return INTERVAL if check_watched_tunnels
      @is_queued.set(false)
      # A handler that went back to its work after its connection was
      # looked at saw the sweep still queued: look once more, now that a
      # later one would queue the sweep itself.
      return nil unless check_watched_tunnels
      @is_queued.compare_and_set(false, true)
      INTERVAL
    end

    # Ends nothing: a failed look aborts only the connection that failed
    # (see `#check_watched_tunnels`).
    def abort : Nil
    end

    # Looks at every watched tunnel; returns whether any handler is still at
    # work within its limit.
    private def check_watched_tunnels : Bool
      list_of_connections = @list_of_connections_to_check
      @lock.synchronize do
        list_of_connections.clear
        @set_of_connections.each { |connection| list_of_connections << connection }
      end
      is_any_at_work = false
      list_of_connections.each do |connection|
        is_any_at_work = true if check_tunnel_of(connection)
      end
      list_of_connections.clear
      is_any_at_work
    end

    private def check_tunnel_of(connection : ServeConnection) : Bool
      connection.check_inline_tunnel_clock
    rescue error
      Log.error(exception: error) { "HTTP/2 inline tunnel check failed: aborting the connection" }
      abort_after_failed_check(connection)
      false
    end

    private def abort_after_failed_check(connection : ServeConnection) : Nil
      connection.abort
    rescue error
      Log.error(exception: error) { "HTTP/2 connection abort after a failed inline tunnel check failed" }
    end
  end
end
