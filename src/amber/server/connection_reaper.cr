require "./connection_deadline"

module Amber
  class Server
    # One fiber per server that wakes every *interval* (250 ms by default)
    # and shuts down every connection past its deadline (`ConnectionDeadline#expire`,
    # each in a fiber of its own, so no connection can hold the scan up).
    # A connection is registered when it is accepted and removed when its
    # fiber ends, so the lock is taken twice per connection, never per
    # request.
    class ConnectionReaper
      DEFAULT_INTERVAL = 250.milliseconds

      getter interval : Time::Span
      getter epoch : Time::Instant = Time.instant

      @lock = Mutex.new
      @deadline_by_connection = {} of UInt64 => ConnectionDeadline
      @running = Atomic(Bool).new(false)

      def initialize(@timeouts : ConnectionTimeouts, @interval : Time::Span = DEFAULT_INTERVAL)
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
        list_of_deadlines.each do |deadline|
          deadline.expire if deadline.past_deadline?(now)
        end
      end
    end
  end
end
