module Amber::HTTP2
  class Client
    # A connection being opened, in a fiber of its own. It belongs to the
    # client, not to the request that started it: each request that needs it
    # is one of its callers and waits for it with its own request timeout and
    # its own `abandon:` signal. While the protocol is unknown or HTTP/2,
    # requests that need a connection join the dial in progress instead of
    # opening their own, so concurrent first requests share one connection.
    # A caller may leave at any time; the dial goes on for the others, and
    # the last one to leave ends it.
    #
    # The caller count and the state change under the client's connection
    # lock, which is never held while the connection opens. The socket has a
    # lock of its own, so the dial's fiber can hand it over at any time.
    class PendingDial
      # Where the dial stands. It leaves `Opening` once, and `Opened` once.
      enum State
        # The connection is being opened.
        Opening
        # The connection is open and no caller has taken it yet.
        Opened
        # A caller took the connection.
        Taken
        # The connection could not be opened, or a `Client#close` overtook
        # it: `#failure` says why.
        Failed
        # Every caller left before one took the connection.
        Ended
      end

      # The `Client#close` count when the dial started; a dial that a
      # `close` overtook is closed instead of kept.
      getter generation : Int32

      # Whether the dial counts toward `Client#max_http1_connections`: set
      # when the dial is created, under the client's connection lock, so
      # the dial is taken off the count only if it was put on it.
      getter? is_counted_toward_http1_cap : Bool

      getter state : State = State::Opening
      # Why the dial failed, once it has.
      getter failure : Exception? = nil
      # How many requests wait for the dial. It starts at the one that
      # created it.
      getter count_of_callers : UInt32 = 1_u32
      # Closed once the connection is open or has failed.
      getter finished_signal = Channel(Nil).new

      @transport : Connection | HTTP1Session | Nil = nil
      @socket_lock = Mutex.new
      @socket : UpstreamSocket? = nil
      @is_socket_unwanted = false

      def initialize(@generation : Int32, *, @is_counted_toward_http1_cap : Bool)
      end

      # Counts one more request that waits for the dial.
      def add_caller : Nil
        @count_of_callers += 1_u32
      end

      # Counts one request less, once its wait is over, whatever ended it.
      def remove_caller : Nil
        @count_of_callers -= 1_u32
      end

      # Records *transport* as the open connection and wakes the callers.
      # Returns false, and records nothing, when they have all left: the
      # connection is then the dial's fiber's to close.
      def open(transport : Connection | HTTP1Session) : Bool
        return false unless @state.opening?
        @transport = transport
        @state = State::Opened
        @finished_signal.close
        true
      end

      # Returns the open connection to the first caller that asks, nil to
      # every other one and when there is none.
      def take : Connection | HTTP1Session | Nil
        return nil unless @state.opened?
        @state = State::Taken
        transport = @transport
        @transport = nil
        transport
      end

      # Marks the dial failed with *failure* and wakes the callers.
      def fail(failure : Exception) : Nil
        @failure = failure
        @state = State::Failed
        @finished_signal.close
      end

      # Marks the dial ended, as its last caller leaves, and returns the
      # connection it had opened meanwhile, if any, for that caller to close.
      def end_without_callers : Connection | HTTP1Session | Nil
        transport = take
        @state = State::Ended
        transport
      end

      # Records *socket* as the one the dial opens its connection on, before
      # it connects, so `#close_socket` can reach it. When that was called
      # already, closes *socket* and raises `ConnectionLostError`, which
      # stops the dial before it tries this address or another.
      def hold(socket : UpstreamSocket) : Nil
        is_unwanted = @socket_lock.synchronize do
          @socket = socket
          @is_socket_unwanted
        end
        return unless is_unwanted
        socket.close
        raise ConnectionLostError.new("Every request that waited for the connection has left")
      end

      # Closes the socket the dial runs on, which wakes a TCP connect or a
      # TLS handshake in progress, and any socket it still comes to open.
      def close_socket : Nil
        socket = @socket_lock.synchronize do
          @is_socket_unwanted = true
          @socket
        end
        socket.close if socket
      rescue error : IO::Error
        Log.debug { "HTTP/2 client dial: #{error.message}" }
      end
    end
  end
end
