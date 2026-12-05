require "http/server"
require "./request_slot_pool"

module Amber
  class Server
    # Where one HTTP/1.1 connection's responses get their buffers: a slot of
    # the server's `RequestSlotPool` (a fresh heap lease, counted as a slot
    # miss, when the pool is empty), or, with request slots off, the one
    # heap lease the connection rebinds for each request (a fresh one in the
    # rare case it is still bound).
    # :nodoc:
    class RequestSlotSource
      getter buffer_bytesize : Int32
      # With request slots off, the connection's own buffer, made at its
      # first response.
      getter connection_lease : HeapRequestSlotLease?

      # collar: none, internal (:nodoc:) source used only by SlotOutput; covered through SlotOutput and the leak fuzz
      def initialize(@pool : RequestSlotPool?, buffer_bytesize : Int32)
        @buffer_bytesize = (pool = @pool) ? pool.buffer_bytesize : buffer_bytesize
      end

      # Binds a lease for *owner*, which is counted on it as its first
      # writer. Returns the lease and the generation it was bound under.
      # collar: none, internal (:nodoc:) source used only by SlotOutput; covered through SlotOutput and the leak fuzz
      def bind(owner : RequestSlotOwner) : {RequestSlotLease, UInt64}
        if pool = @pool
          if slot = pool.try_take
            generation = slot.bind?(owner)
            raise RequestSlotLease::StateError.new("Request slot #{slot.index} was on the free stack while bound") unless generation
            return {slot, generation}
          end
          lease = pool.fallback_lease
        else
          connection_lease = @connection_lease ||= HeapRequestSlotLease.new(@buffer_bytesize)
          if generation = connection_lease.bind?(owner)
            return {connection_lease, generation}
          end
          lease = HeapRequestSlotLease.new(@buffer_bytesize)
        end
        generation = lease.bind?(owner)
        raise RequestSlotLease::StateError.new("A fresh heap lease was not free") unless generation
        {lease, generation}
      end
    end

    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      # The output of one HTTP/1.1 response (`SlotResponse`), whose buffer is
      # a lease bound only while bytes are being written (design AC12,
      # sections 3.1 and 3.3).
      #
      # Every `#write`, `#write_byte`, `#flush` and `#close` is counted on
      # the lease for the whole call; the first counted call binds one.
      # `#retire` (at `#close`, and by `RequestLoop` at the end of every
      # request) releases the lease and closes the output for good: later
      # writes raise `IO::Error`, and a release while writes are in flight
      # leaves the lease quarantined until the last of them leaves.
      # :nodoc:
      class SlotOutput < HTTP::Server::Response::Output
        include RequestSlotOwner

        RETIRED = RetiredRequestSlotLease::INSTANCE

        # The output's retirement, in the top two bits of its binding word:
        # open, retiring (the retired flag every entry checks first), released
        # cleanly, or released with writes in flight (quarantined).
        OPEN                = 0_u64
        RETIRING            = 1_u64
        RELEASED_CLEANLY    = 2_u64
        RELEASED_QUARANTINE = 3_u64
        STATE_SHIFT         =    62
        GENERATION_BITS     = (1_u64 << 48) - 1

        # none (`nil`), the installed lease, or `RETIRED`. A lease, once
        # installed, stays: after retirement it is kept, released, so
        # `#writer_count` still sees writes in flight on it.
        @lease = Atomic(RequestSlotLease?).new(nil)
        # The retirement state and the generation the installed lease was
        # bound under. The generation is claimed (0 to non-zero) before the
        # lease is installed, so a call that sees the lease sees its generation.
        @binding = Atomic(UInt64).new(0_u64)

        # The output takes its leases from its `SlotResponse`'s source; it
        # keeps no reference of its own, so it stays within ten 16-byte
        # granules of the collector's heap.
        def initialize(io : IO, source : RequestSlotSource)
          super(io)
          check_stdlib_internals
          @buffer_size = source.buffer_bytesize
        end

        # Whether the output is closed for good.
        def retired? : Bool
          @binding.get >> STATE_SHIFT != OPEN
        end

        # The writes in flight on the lease this output bound, 0 when it has
        # none.
        def writer_count : Int32
          lease = @lease.get
          return 0 if lease.nil? || lease.same?(RETIRED)
          generation = @binding.get & GENERATION_BITS
          lease.writers_in_flight?(generation) ? lease.writer_count : 0
        end

        def write(slice : Bytes) : Nil
          if slice.empty?
            raise IO::Error.new("Closed stream") if closed?
            return
          end
          counted { super }
        end

        def write_byte(byte : UInt8) : Nil
          counted { super }
        end

        # A no-op once the output is closed.
        def flush : self
          return self if closed?
          counted { super }
          self
        end

        # Flushes and closes the output, then retires it, which releases its
        # lease.
        def close : Nil
          return if closed?
          begin
            counted { super }
          ensure
            retire
          end
        end

        # A retired output cannot be reopened.
        def reset : Nil
          raise IO::Error.new("Closed stream") if retired?
          super
        end

        # The buffer size is fixed by the lease.
        def buffer_size=(value) : NoReturn
          raise ArgumentError.new("A request slot output's buffer size is fixed")
        end

        # Retires the output for good: drops its unflushed bytes, releases
        # its lease and points it at `RetiredIO`. Returns `true` when the
        # lease had no write in flight, `false` when it is quarantined until
        # the last one leaves. Safe to call again and from any fiber.
        def retire : Bool
          word = @binding.get
          loop do
            break if word >> STATE_SHIFT == OPEN
            # Another call is retiring it; its verdict follows without a wait
            # on anything but that call.
            return word >> STATE_SHIFT == RELEASED_CLEANLY unless word >> STATE_SHIFT == RETIRING
            Fiber.yield
            word = @binding.get
          end
          until (swapped = @binding.compare_and_set(word, word | (RETIRING << STATE_SHIFT)))[1]
            word = swapped[0]
            return retire unless word >> STATE_SHIFT == OPEN
          end

          # No lease can be installed from here on: an install is a
          # compare-and-set from none, and none becomes `RETIRED`.
          lease, marked = @lease.compare_and_set(nil, RETIRED)
          @out_count = 0
          @closed = true
          @io = RetiredIO::INSTANCE
          released_cleanly = true
          if !marked && lease
            released_cleanly = lease.release(self, @binding.get & GENERATION_BITS)
          end
          verdict = released_cleanly ? RELEASED_CLEANLY : RELEASED_QUARANTINE
          word = @binding.get
          until (swapped = @binding.compare_and_set(word, (word & GENERATION_BITS) | (verdict << STATE_SHIFT)))[1]
            word = swapped[0]
          end
          released_cleanly
        end

        # `IO::Buffered` reaches its write buffer only here: the bound
        # lease's, and never one made on the side.
        private def out_buffer : UInt8*
          raise IO::Error.new("Closed stream") if retired? || closed?
          lease = @lease.get
          raise IO::Error.new("Closed stream") if lease.nil? || lease.same?(RETIRED)
          lease.buffer
        end

        # Runs the block counted on the lease, binding one first if there is
        # none, and leaves exactly the lease and generation it entered.
        private def counted(&)
          lease, generation = enter
          begin
            yield
          ensure
            lease.leave(generation)
          end
        end

        private def enter : {RequestSlotLease, UInt64}
          loop do
            # The lease first: its generation was claimed before it was
            # installed, so the word read next carries it.
            lease = @lease.get
            word = @binding.get
            raise IO::Error.new("Closed stream") unless word >> STATE_SHIFT == OPEN
            if lease.nil?
              raise IO::Error.new("Closed stream") if closed?
              if word & GENERATION_BITS != 0
                # Another call claimed the binding and installs it next.
                Fiber.yield
                next
              end
              return bind_and_install
            end
            raise IO::Error.new("Closed stream") if lease.same?(RETIRED)

            generation = word & GENERATION_BITS
            lease.enter(generation)
            return {lease, generation}
          end
        end

        # Binds a fresh lease (its binder counted from the first instant),
        # claims the output's generation and installs the lease by
        # compare-and-set from none. A call that loses either race returns
        # its fresh lease at once.
        private def bind_and_install : {RequestSlotLease, UInt64}
          owner_response = response
          unless owner_response.is_a?(SlotResponse)
            raise RequestSlotLease::StateError.new("A SlotOutput writes only for a SlotResponse")
          end
          lease, generation = owner_response.source.bind(self)
          unless @out_count == 0
            abandon(lease, generation)
            raise RequestSlotLease::StateError.new("A response output bound a lease with #{@out_count} bytes already buffered")
          end
          _, claimed = @binding.compare_and_set(0_u64, generation)
          unless claimed
            abandon(lease, generation)
            return enter
          end
          _, installed = @lease.compare_and_set(nil, lease)
          unless installed
            abandon(lease, generation)
            raise IO::Error.new("Closed stream")
          end
          {lease, generation}
        end

        private def abandon(lease : RequestSlotLease, generation : UInt64) : Nil
          lease.release(self, generation)
          lease.leave(generation)
        end

        # Fails the build, naming what changed, when this Crystal's
        # `IO::Buffered` or `HTTP::Server::Response::Output` no longer has the
        # internals this output builds on (design section 3.2).
        private def check_stdlib_internals : Nil
          \{% begin %}
            \{% list_of_ivars = @type.instance_vars %}
            \{% for expected in [{"out_buffer", "Pointer(UInt8)"}, {"buffer_size", "Int32"}, {"out_count", "Int32"}, {"io", "IO"}, {"closed", "Bool"}] %}
              \{% ivar = list_of_ivars.find { |var| var.name.stringify == expected[0] } %}
              \{% unless ivar && ivar.type.stringify == expected[1] %}
                \{% raise "Amber::Server::SlotOutput needs @#{expected[0].id} : #{expected[1].id} from IO::Buffered / HTTP::Server::Response::Output, which Crystal #{Crystal::VERSION} changed; request slots cannot be built on it" %}
              \{% end %}
            \{% end %}
            \{% for name in ["out_buffer", "unbuffered_write", "flush", "close"] %}
              \{% unless IO::Buffered.methods.any? { |method| method.name.stringify == name } %}
                \{% raise "Amber::Server::SlotOutput needs IO::Buffered##{name.id}, which Crystal #{Crystal::VERSION} no longer has" %}
              \{% end %}
            \{% end %}
          \{% end %}
        end
      end
    {% end %}

    # The IO a retired response and its output point at: every write raises
    # `IO::Error`, so nothing a kept response does reaches the connection
    # (design S4a).
    class RetiredIO < IO
      INSTANCE = new

      def read(slice : Bytes) : NoReturn
        raise IO::Error.new("Closed stream: the request this response belonged to has finished")
      end

      def write(slice : Bytes) : NoReturn
        raise IO::Error.new("Closed stream: the request this response belonged to has finished")
      end

      def closed? : Bool
        true
      end
    end
  end
end
