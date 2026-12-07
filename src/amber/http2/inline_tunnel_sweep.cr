module Amber::HTTP2
  # :nodoc:
  #
  # Holds the inline serve limit (`ServeConnection::INLINE_SERVE_LIMIT`) of
  # every tunnel the reader serves itself (a WebSocket alone on its
  # connection) with one look every `INTERVAL` at the handlers at work,
  # instead of a watchdog check per connection per read.
  #
  # The handler of such a tunnel reads the socket itself and goes back to
  # its own work after almost every read: one inbound WebSocket message, one
  # read. Timing each of those with its own watchdog check cost a queue
  # push, a watchdog wakeup and a timer syscall per inbound message, for a
  # check that almost never found the handler still at work. Instead, the
  # read only stamps when the handler went back to its work
  # (`ServeConnection#start_inline_tunnel_clock`), and a connection that is
  # not listed yet lists itself here (`#list_at_work`). This sweep, queued
  # on `DeadlineWatchdog` like a connection, looks at the listed
  # connections only: it hands reading off for a handler that has worked
  # past its limit, and drops every connection whose handler is back at its
  # socket. A look therefore costs work in proportion to the handlers that
  # went back to work since the last look, never to the tunnels open, and
  # the sweep stops once the list is empty.
  #
  # While any handler is at work, as on a busy server, the sweep stays
  # queued and an inbound message costs at most one push onto the list. On
  # an otherwise quiet server, a message that arrives after the sweep
  # stopped queues it again: one watchdog check per such message, as
  # before this sweep, never more.
  #
  # A handler that works too long is handed off at most `INTERVAL` after
  # its limit. A connection that is over is dropped at the next look, since
  # its check finds no tunnel at work.
  #
  # Lock order: a connection's lock, then the sweep's, then the watchdog's.
  # The sweep never holds its own lock while it looks at a connection, and
  # takes a connection's lock only when the connection's handler is not back
  # in its socket read (`ServeConnection#check_inline_tunnel_clock`).
  class InlineTunnelSweep
    include DeadlineWatchdog::WatchedConnection

    # :nodoc:
    #
    # What the sweep looks at: an HTTP/2 connection (`ServeConnection`), or
    # a stand-in in specs.
    module SweptConnection
      # Hands reading off when the tunnel's handler has worked past the
      # inline serve limit. Returns `true` while the handler is at work
      # within the limit, so the connection stays listed; when it returns
      # `false` the connection has marked itself unlisted, and lists itself
      # again the next time its handler goes back to work.
      abstract def check_inline_tunnel_clock : Bool

      # Ends the connection by force; called after its check raised.
      abstract def abort : Nil
    end

    # How often the sweep looks while any listed handler is at work: half
    # the shortest watchdog pause, so a handler is handed off between its
    # limit and its limit plus this interval.
    INTERVAL = ServeConnection::SHORTEST_WATCHDOG_PAUSE / 2

    # The one sweep of the process.
    INSTANCE = new

    # Checked in every build but a `--release` one (`BUSY_LOCK_PROTECTION`).
    @lock = Mutex.new(protection: BUSY_LOCK_PROTECTION)
    # The connections whose handler went back to work since they were last
    # dropped. A connection appears at most once: it lists itself only
    # while its own flag says it is unlisted.
    @list_of_connections_at_work = [] of SweptConnection
    # The list the next look fills, swapped with the one above, so a look
    # allocates nothing after warm-up.
    @list_of_spare_connections = [] of SweptConnection
    # Whether the sweep is queued on the watchdog or running.
    @is_queued = false
    # How many connections the last look checked (for specs).
    @last_look_check_count = 0

    def initialize(@watchdog : DeadlineWatchdog = DeadlineWatchdog::INSTANCE)
    end

    # Lists *connection*, whose tunnel handler just went back to its work
    # and which was not listed, and queues a look unless one is queued.
    # Called under the connection's lock, at most once per look per
    # connection.
    def list_at_work(connection : SweptConnection) : Nil
      @lock.synchronize do
        @list_of_connections_at_work << connection
        unless @is_queued
          @is_queued = true
          @watchdog.check_at(self, Time.instant + INTERVAL)
        end
      end
    end

    # Returns `true` while *connection* is listed (for specs).
    def lists_at_work?(connection : SweptConnection) : Bool
      @lock.synchronize { @list_of_connections_at_work.any?(&.same?(connection)) }
    end

    # Returns `true` while a look is queued or running (for specs).
    def queued? : Bool
      @lock.synchronize { @is_queued }
    end

    # Returns how many connections the last look checked (for specs).
    def last_look_check_count : Int32
      @lock.synchronize { @last_look_check_count }
    end

    # Called by `DeadlineWatchdog`: looks at the listed connections, keeps
    # those whose handler is still at work, and returns `INTERVAL` while any
    # is listed, or nil once none is, which ends the sweep until the next
    # `#list_at_work`.
    def check_deadlines_for_watchdog : Time::Span?
      list_of_connections_to_check = @lock.synchronize do
        list_of_connections = @list_of_connections_at_work
        # A connection that lists itself during the look goes to the spare
        # (empty) list, which the survivors of this look then join.
        @list_of_connections_at_work = @list_of_spare_connections
        list_of_connections
      end
      check_count = list_of_connections_to_check.size
      list_of_connections_to_check.select! { |connection| check_tunnel_of(connection) }
      @lock.synchronize do
        @last_look_check_count = check_count
        @list_of_connections_at_work.concat(list_of_connections_to_check)
        list_of_connections_to_check.clear
        @list_of_spare_connections = list_of_connections_to_check
        # Under the lock, so a connection that lists itself from now on
        # queues the sweep again.
        @is_queued = false if @list_of_connections_at_work.empty?
        @is_queued ? INTERVAL : nil
      end
    end

    # Ends nothing: a failed look aborts only the connection that failed
    # (see `#check_tunnel_of`).
    def abort : Nil
    end

    # Checks *connection*; returns whether its handler is still at work.
    private def check_tunnel_of(connection : SweptConnection) : Bool
      connection.check_inline_tunnel_clock
    rescue error
      Log.error(exception: error) { "HTTP/2 inline tunnel check failed: aborting the connection" }
      abort_after_failed_check(connection)
      false
    end

    private def abort_after_failed_check(connection : SweptConnection) : Nil
      connection.abort
    rescue error
      Log.error(exception: error) { "HTTP/2 connection abort after a failed inline tunnel check failed" }
    end
  end
end
