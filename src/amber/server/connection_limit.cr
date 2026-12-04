require "http/server"
require "../http2"
require "./request_processor_with_deadlines"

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
    # `server.max_connections`, `server.keep_alive_timeout_seconds`,
    # `server.request_head_timeout_seconds` or `server.write_timeout_seconds`
    # is above 0.
    #
    # With a *connection_limit*, every listener bound to it takes a slot
    # before it accepts (`ListenerWithConnectionLimit`), and the slot comes
    # back when the connection's fiber ends: after a normal close, a handler
    # that raised, a failed TLS handshake, or a timeout. With read
    # *timeouts*, HTTP/1.1 connections are read through
    # `RequestProcessorWithDeadlines` (a deadline for each request head, the
    # keep-alive wait, body reads); until the protocol is known, each read
    # waits at most the request head timeout. With a write timeout, every
    # write on the socket must finish within it. Once a connection turns out
    # to be HTTP/2, it drops these timeouts and `server.http2`'s own apply.
    #
    # ```
    # server = Amber::Server::HTTPServerWithConnectionLimits.new(handler, Amber.settings.server.http2,
    #   Amber::Server::ConnectionLimit.new(3_000),
    #   Amber::Server::ConnectionTimeouts.new(keep_alive: 60.seconds, request_head: 10.seconds, write: 30.seconds))
    # ```
    class HTTPServerWithConnectionLimits < Amber::HTTP2::DualProtocolServer
      getter connection_limit : ConnectionLimit?
      getter timeouts : ConnectionTimeouts

      def initialize(handler : HTTP::Handler, http2_settings : Amber::Configuration::HTTP2Config,
                     @connection_limit : ConnectionLimit?, @timeouts : ConnectionTimeouts = ConnectionTimeouts.new)
        super(handler, http2_settings)
        @processor = RequestProcessorWithDeadlines.new(handler, @timeouts) if @timeouts.any?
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
        apply_socket_timeouts(io, @timeouts.request_head, @timeouts.write) if @timeouts.any?
        handle_client(io)
      end

      # An HTTP/2 connection runs under `server.http2`'s own idle, header and
      # write timeouts, and its requests run in stream fibers, so the
      # HTTP/1.1 timeouts come off its socket.
      private def serve_http2(io : IO, list_of_early_bytes : Bytes) : Nil
        apply_socket_timeouts(io, nil, nil) if @timeouts.any?
        super
      end

      private def apply_socket_timeouts(io : IO, read_timeout : Time::Span?, write_timeout : Time::Span?) : Nil
        io.read_timeout = read_timeout if io.responds_to?(:read_timeout=)
        io.write_timeout = write_timeout if io.responds_to?(:write_timeout=)
      rescue ::Socket::Error
        # A connection the peer has already reset can refuse the option; its
        # next read reports that.
      end
    end
  end
end
