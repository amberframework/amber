require "socket"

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
  end
end
