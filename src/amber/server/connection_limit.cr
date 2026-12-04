require "http/server"
require "../http2"

module Amber
  class Server
    # Counts the connections a server holds open and makes its listeners wait
    # while `max_connections` are open (`server.max_connections`).
    #
    # A connection the server is not ready for stays in the kernel's listen
    # backlog, where it costs a few hundred bytes of kernel memory, instead
    # of becoming a connection with its own fiber, buffers and TLS state in
    # the process. Memory then stays bounded under any number of clients.
    #
    # ```
    # limit = Amber::Server::ConnectionLimit.new(max_connections: 2)
    # limit.take_slot             # => true
    # limit.open_connection_count # => 1
    # limit.give_back_slot
    # ```
    class ConnectionLimit
      getter max_connections : Int32

      # One buffered value per open connection: sending blocks while the
      # channel holds `max_connections` values.
      @list_of_slots : Channel(Nil)
      @stopped = Channel(Nil).new
      @open_connection_count = Atomic(Int32).new(0)

      def initialize(@max_connections : Int32)
        raise ArgumentError.new("max_connections must be at least 1, got #{@max_connections}") unless @max_connections >= 1
        @list_of_slots = Channel(Nil).new(@max_connections)
      end

      # Takes a slot for a new connection, waiting while every slot is taken.
      # Returns `false`, without a slot, once `stop` has been called.
      def take_slot : Bool
        select
        when @list_of_slots.send(nil)
          @open_connection_count.add(1)
          true
        when @stopped.receive?
          false
        end
      end

      # Gives back the slot of a connection that has closed.
      def give_back_slot : Nil
        @list_of_slots.receive
        @open_connection_count.sub(1)
        nil
      end

      # Releases every caller waiting in `take_slot`, now and later, so a
      # closing server's listeners can finish.
      def stop : Nil
        @stopped.close
      end

      # How many slots are taken now: one per open connection, plus one for
      # a listener that holds a slot while it waits to accept.
      def open_connection_count : Int32
        @open_connection_count.get
      end
    end

    # How long a connection may wait on its client, as `IO#read_timeout` on
    # the connection's socket: each read must return within it, or the
    # connection is closed.
    #
    # - *request_head* (`server.request_head_timeout_seconds`) applies from
    #   accept until the first request arrives and while a request is being
    #   handled, so a client that connects and sends nothing gives its slot
    #   back. TLS handshakes are bounded separately (Beryl, 10 seconds).
    # - *keep_alive* (`server.keep_alive_timeout_seconds`) applies between
    #   requests on a keep-alive connection. Without it, the wait between
    #   requests uses *request_head*.
    #
    # An upgraded connection (a WebSocket) has no read timeout from here on;
    # its own ping and close rules apply.
    record ConnectionTimeouts, keep_alive : Time::Span? = nil, request_head : Time::Span? = nil do
      # Builds the timeouts from settings in whole seconds, where 0 means none.
      def self.from_seconds(keep_alive_seconds : Int32, request_head_seconds : Int32) : self
        new(
          keep_alive: keep_alive_seconds > 0 ? keep_alive_seconds.seconds : nil,
          request_head: request_head_seconds > 0 ? request_head_seconds.seconds : nil
        )
      end

      def any? : Bool
        !keep_alive.nil? || !request_head.nil?
      end

      # The read timeout while the connection waits between requests.
      def between_requests : Time::Span?
        keep_alive || request_head
      end
    end

    # A listener that takes a `ConnectionLimit` slot before it accepts, so no
    # connection is accepted that the server is not ready to serve. While
    # every slot is taken, new clients wait in the kernel's listen backlog.
    # The server gives the slot back when the connection closes.
    class ListenerWithConnectionLimit
      include ::Socket::Server

      getter wrapped : ::Socket::Server
      getter connection_limit : ConnectionLimit

      def initialize(@wrapped : ::Socket::Server, @connection_limit : ConnectionLimit)
      end

      def accept : IO
        accept? || raise IO::Error.new("Closed listener")
      end

      # Returns `nil`, holding no slot, once the limit is stopped or the
      # listener is closed.
      def accept? : IO?
        return nil unless @connection_limit.take_slot

        begin
          io = @wrapped.accept?
        rescue error
          @connection_limit.give_back_slot
          raise error
        end
        @connection_limit.give_back_slot unless io
        io
      end

      def close : Nil
        wrapped = @wrapped
        wrapped.close if wrapped.responds_to?(:close)
      end

      def local_address : ::Socket::Address
        @wrapped.local_address
      end
    end

    # The server Amber runs (an `Amber::HTTP2::DualProtocolServer`) when
    # `server.max_connections`, `server.keep_alive_timeout_seconds` or
    # `server.request_head_timeout_seconds` is above 0.
    #
    # With a *connection_limit*, every listener bound to it takes a slot
    # before it accepts (`ListenerWithConnectionLimit`), and the slot comes
    # back when the connection's fiber ends: after a normal close, a handler
    # that raised, or a failed TLS handshake. With *timeouts*, each
    # HTTP/1.1 connection's socket gets the read timeouts of
    # `ConnectionTimeouts`. The request head timeout also bounds the wait for
    # a connection's first bytes; once a connection turns out to be HTTP/2,
    # it drops these timeouts and `server.http2`'s own idle and header
    # timeouts apply.
    #
    # ```
    # server = Amber::Server::HTTPServerWithConnectionLimits.new(handler, Amber.settings.server.http2,
    #   Amber::Server::ConnectionLimit.new(3_000),
    #   Amber::Server::ConnectionTimeouts.new(keep_alive: 60.seconds, request_head: 10.seconds))
    # ```
    class HTTPServerWithConnectionLimits < Amber::HTTP2::DualProtocolServer
      getter connection_limit : ConnectionLimit?
      getter timeouts : ConnectionTimeouts

      # The socket each connection fiber serves, so `ApplyReadTimeouts` can
      # reach it from the request's handler, which runs in that fiber.
      @socket_by_fiber = {} of Fiber => IO
      @socket_by_fiber_lock = Mutex.new

      def initialize(handler : HTTP::Handler, http2_settings : Amber::Configuration::HTTP2Config,
                     @connection_limit : ConnectionLimit?, @timeouts : ConnectionTimeouts = ConnectionTimeouts.new)
        if @timeouts.any?
          read_timeouts_handler = ApplyReadTimeouts.new(handler)
          super(read_timeouts_handler, http2_settings)
          read_timeouts_handler.server = self
        else
          super(handler, http2_settings)
        end
      end

      # Binds *socket*, through `ListenerWithConnectionLimit` when there is a
      # connection limit.
      def bind(socket : ::Socket::Server) : Nil
        if limit = @connection_limit
          super(ListenerWithConnectionLimit.new(socket, limit))
        else
          super(socket)
        end
      end

      # Stops accepting and releases a listener waiting for a slot, then
      # closes as `HTTP::Server#close` does.
      def close : Nil
        if limit = @connection_limit
          limit.stop
        end
        super
      end

      protected def dispatch(io)
        limit = @connection_limit
        spawn do
          serve_connection(io)
        ensure
          limit.give_back_slot if limit
        end
      end

      private def serve_connection(io : IO) : Nil
        unless @timeouts.any?
          handle_client(io)
          return
        end

        set_read_timeout(io, @timeouts.request_head)
        @socket_by_fiber_lock.synchronize { @socket_by_fiber[Fiber.current] = io }
        begin
          handle_client(io)
        ensure
          @socket_by_fiber_lock.synchronize { @socket_by_fiber.delete(Fiber.current) }
        end
      end

      # An HTTP/2 connection runs under `server.http2`'s own idle and header
      # timeouts, and its requests run in stream fibers, so the HTTP/1.1 read
      # timeouts come off its socket.
      private def serve_http2(io : IO, list_of_early_bytes : Bytes) : Nil
        set_read_timeout(io, nil) if @timeouts.any?
        super
      end

      # :nodoc:
      # Sets the read timeout of the connection the current fiber serves.
      def set_read_timeout_of_current_connection(timeout : Time::Span?) : Nil
        io = @socket_by_fiber_lock.synchronize { @socket_by_fiber[Fiber.current]? }
        set_read_timeout(io, timeout) if io
      end

      private def set_read_timeout(io : IO, timeout : Time::Span?) : Nil
        io.read_timeout = timeout if io.responds_to?(:read_timeout=)
      rescue ::Socket::Error
        # A connection the peer has already reset can refuse the option; its
        # next read reports that.
      end
    end

    # Wraps the app's handler for `HTTPServerWithConnectionLimits`: while a
    # request is handled the connection reads with the request head timeout,
    # and once it is answered, the connection waits for the next request
    # with the keep-alive timeout, or with none when it was upgraded.
    class ApplyReadTimeouts
      include HTTP::Handler

      # The server whose connections it times; set once, by that server.
      property server : HTTPServerWithConnectionLimits?

      def initialize(@app_handler : HTTP::Handler)
      end

      def call(context : HTTP::Server::Context) : Nil
        server = @server
        unless server
          @app_handler.call(context)
          return
        end

        timeouts = server.timeouts
        server.set_read_timeout_of_current_connection(timeouts.request_head)
        begin
          @app_handler.call(context)
        ensure
          next_timeout = context.response.upgrade_handler ? nil : timeouts.between_requests
          server.set_read_timeout_of_current_connection(next_timeout)
        end
      end
    end
  end
end
