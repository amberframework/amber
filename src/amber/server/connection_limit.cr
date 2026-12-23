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
    #
    # A `ListenerWithConnectionLimit` takes its slot before it accepts, so
    # each bound listener holds one slot while it waits for a client. The
    # slot a listener holds becomes its next connection's, but every other
    # idle listener keeps one parked: with several listeners on one limit, a
    # busy listener can serve `max_connections` minus the number of other
    # listeners at once. `Amber::HTTP2::DualProtocolServer#bind` refuses more
    # limited listeners than `max_connections`, which would park every slot.
    class ConnectionLimit
      getter max_connections : UInt32

      # One buffered value per open connection: sending blocks while the
      # channel holds `max_connections` values.
      @list_of_slots : Channel(Nil)
      @stopped = Channel(Nil).new
      @taken_slot_count = Atomic(Int32).new(0)
      @waiting_listener_count = Atomic(Int32).new(0)
      @accepted_connection_count = Atomic(UInt64).new(0_u64)
      @given_back_slot_count = Atomic(UInt64).new(0_u64)
      @waiting_take_slot_count = Atomic(UInt32).new(0_u32)

      # *max_connections* runs from 1 to `Int32::MAX`, the largest capacity a
      # `Channel` takes; anything else raises `ArgumentError`.
      def initialize(@max_connections : UInt32)
        unless @max_connections.in?(1_u32..Int32::MAX.to_u32)
          raise ArgumentError.new("max_connections must be between 1 and #{Int32::MAX}, got #{@max_connections}")
        end
        @list_of_slots = Channel(Nil).new(@max_connections.to_i32)
      end

      # Takes a slot for a new connection, waiting while every slot is taken.
      # Returns `false`, without a slot, once `stop` has been called: at once
      # when `stop` came first, even with a slot free, and as soon as `stop`
      # is called for a call already waiting.
      #
      # The `select` alone decides between `stop` and a free slot: it locks
      # both channels, then tries its branches in written order, so a `stop`
      # that returned before the call reached the `select` (from any thread)
      # wins over a free slot. A separate `closed?` check ahead of it would
      # leave a window in which another thread's `stop` lands unseen.
      # collar: none, called by each ListenerWithConnectionLimit before it accepts; connection_limit_spec.cr "#take_slot" contexts drive it on both sides of stop, with a slot free and with every slot taken
      def take_slot : Bool
        @waiting_take_slot_count.add(1_u32)
        begin
          select
          when @stopped.receive?
            false
          when @list_of_slots.send(nil)
            @taken_slot_count.add(1)
            true
          end
        ensure
          @waiting_take_slot_count.sub(1_u32)
        end
      end

      # Gives back the slot of a connection that has closed.
      def give_back_slot : Nil
        @list_of_slots.receive
        @taken_slot_count.sub(1)
        @given_back_slot_count.add(1_u64)
        nil
      end

      # Releases every caller waiting in `take_slot`, now and later, so a
      # closing server's listeners can finish.
      def stop : Nil
        @stopped.close
      end

      # Counts the slot a listener took as held by a waiting listener, not by
      # a connection, while the block waits to accept.
      def hold_slot_while_waiting_to_accept(&)
        @waiting_listener_count.add(1)
        begin
          yield
        ensure
          @waiting_listener_count.sub(1)
        end
      end

      # How many connections hold a slot now. Slots held by listeners waiting
      # to accept are not counted, so the pressure figure
      # (`ConnectionReaper#under_pressure?`) counts connections only.
      def open_connection_count : Int32
        Math.max(@taken_slot_count.get - @waiting_listener_count.get, 0)
      end

      # How many listeners hold a slot while they wait to accept.
      def waiting_listener_count : Int32
        @waiting_listener_count.get
      end

      # :nodoc:
      #
      # Internal, for Amber's own specs; not for applications. Counts a
      # connection a `ListenerWithConnectionLimit` has accepted under this
      # limit, after its slot stopped counting as a waiting listener's.
      def count_accepted_connection : Nil
        @accepted_connection_count.add(1_u64)
        nil
      end

      # :nodoc:
      #
      # Internal, for Amber's own specs; not for applications. How many
      # connections listeners have accepted under this limit since it was
      # made. It only grows, so a spec can wait until a connection has taken
      # its slot even when the connection has closed and given the slot back
      # since. Once it counts a connection, `open_connection_count` counts it
      # too, until its slot is given back.
      def accepted_connection_count : UInt64
        @accepted_connection_count.get
      end

      # :nodoc:
      #
      # Internal, for Amber's own specs; not for applications. How many
      # slots `give_back_slot` has returned since this limit was made. It
      # only grows. Read after `accepted_connection_count`, the difference
      # between the two never exceeds the number of connections that held a
      # slot at the moment of the first read.
      def given_back_slot_count : UInt64
        @given_back_slot_count.get
      end

      # :nodoc:
      #
      # Internal, for Amber's own specs; not for applications. How many
      # callers are inside `take_slot` now, waiting for a slot or about to
      # get one.
      def waiting_take_slot_count : UInt32
        @waiting_take_slot_count.get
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
          io = @connection_limit.hold_slot_while_waiting_to_accept { @wrapped.accept? }
        rescue error
          @connection_limit.give_back_slot
          raise error
        end
        if io
          @connection_limit.count_accepted_connection
        else
          @connection_limit.give_back_slot
        end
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
