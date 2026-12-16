require "./connection_deadline"

module Amber
  class Server
    # One fiber per server that wakes every *interval* (250 ms by default)
    # and shuts down every connection past its deadline (`ConnectionDeadline#expire`,
    # each in a fiber of its own, so no connection can hold the scan up).
    # A connection is registered when it is accepted and removed when its
    # fiber ends, so the lock is taken twice per connection, never per
    # request.
    #
    # With a *connection_limit* and `ConnectionTimeouts#keep_alive_under_pressure`,
    # each scan that finds at least `PRESSURE_PERCENT` of `max_connections`
    # open also shuts down every keep-alive connection that has waited longer
    # than that for its next request, so idle clients cannot hold every slot
    # while new ones wait in the listen backlog.
    class ConnectionReaper
      DEFAULT_INTERVAL = 250.milliseconds

      # The share of `max_connections`, in percent, at which the server is
      # under pressure.
      PRESSURE_PERCENT = 90

      getter interval : Time::Span
      getter epoch : Time::Instant = Time.instant

      @lock = Mutex.new
      @deadline_by_connection = {} of UInt64 => ConnectionDeadline
      @running = Atomic(Bool).new(false)

      def initialize(@timeouts : ConnectionTimeouts, @interval : Time::Span = DEFAULT_INTERVAL,
                     @connection_limit : ConnectionLimit? = nil)
      end

      # Starts the reaper's fiber, once.
      def start : Nil
        return if @running.swap(true)

        spawn(name: "amber connection reaper") do
          while @running.get
            sleep @interval
            close_connections_past_deadline
          end
        end
      end

      def stop : Nil
        @running.set(false)
      end

      # Tracks the connection on *io* (as accepted), closing *socket_to_close*
      # when its deadline passes.
      def register(io : IO, socket_to_close : IO) : ConnectionDeadline
        deadline = ConnectionDeadline.new(socket_to_close, @timeouts, @epoch)
        @lock.synchronize { @deadline_by_connection[io.object_id] = deadline }
        deadline
      end

      def unregister(io : IO) : Nil
        @lock.synchronize { @deadline_by_connection.delete(io.object_id) }
      end

      # The deadline of the connection accepted as *io*, if it is tracked.
      def deadline_for(io : IO) : ConnectionDeadline?
        @lock.synchronize { @deadline_by_connection[io.object_id]? }
      end

      # How many connections are tracked.
      def connection_count : Int32
        @lock.synchronize { @deadline_by_connection.size }
      end

      def close_connections_past_deadline(now : Time::Instant = Time.instant) : Nil
        list_of_deadlines = @lock.synchronize { @deadline_by_connection.values }
        idle_timeout_under_pressure = under_pressure? ? @timeouts.keep_alive_under_pressure : nil
        list_of_deadlines.each do |deadline|
          if deadline.past_deadline?(now)
            deadline.expire
          elsif idle_timeout_under_pressure && deadline.idle_longer_than?(idle_timeout_under_pressure, now)
            deadline.expire
          end
        end
      end

      # Whether the open connections have reached `PRESSURE_PERCENT` of the
      # connection limit. Always false without a limit. Counted in `Int64`,
      # so a limit up to `Int32::MAX` cannot overflow the product.
      def under_pressure? : Bool
        limit = @connection_limit
        return false unless limit

        limit.open_connection_count.to_i64 * 100 >= limit.max_connections.to_i64 * PRESSURE_PERCENT
      end
    end
  end
end
