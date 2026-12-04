require "http/server"
require "../http2"

module Amber
  class Server
    # Counts the connections a server holds open and makes the accept loop
    # wait while `max_connections` are open (`server.max_connections`).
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
      # closing server's accept loop can finish.
      def stop : Nil
        @stopped.close
      end

      # How many connections hold a slot now.
      def open_connection_count : Int32
        @open_connection_count.get
      end
    end

    # The server Amber runs (an `Amber::HTTP2::DualProtocolServer`) when `server.max_connections` is above 0:
    # it accepts a connection only once a `ConnectionLimit` slot is free, and
    # gives the slot back when the connection closes. While every slot is
    # taken, its accept loop waits, so new clients queue in the listen
    # backlog (`server.listen_backlog`) until an open connection closes.
    #
    # ```
    # limit = Amber::Server::ConnectionLimit.new(max_connections: 3_000)
    # server = Amber::Server::HTTPServerWithConnectionLimit.new(handler, Amber.settings.server.http2, limit)
    # ```
    class HTTPServerWithConnectionLimit < Amber::HTTP2::DualProtocolServer
      getter connection_limit : ConnectionLimit

      def initialize(handler : HTTP::Handler, http2_settings : Amber::Configuration::HTTP2Config, @connection_limit : ConnectionLimit)
        super(handler, http2_settings)
      end

      # Stops accepting and releases an accept loop that is waiting for a
      # slot, then closes as `HTTP::Server#close` does.
      def close : Nil
        @connection_limit.stop
        super
      end

      # Runs in the accept loop's fiber, so waiting here for a slot pauses
      # accepting. A connection accepted while the server closes is closed.
      protected def dispatch(io)
        unless @connection_limit.take_slot
          close_quietly(io)
          return
        end

        spawn do
          handle_client(io)
        ensure
          @connection_limit.give_back_slot
        end
      end

      private def close_quietly(io : IO) : Nil
        io.close
      rescue IO::Error
      end
    end
  end
end
