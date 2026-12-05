require "./request_slot_lease"
require "./output_call_lock"

module Amber
  class Server
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      # The behavior a response output gains when its buffer is a lease bound
      # only while bytes are being written (design AC12, sections 3.1 and
      # 3.3): HTTP/1.1's `SlotOutput` and HTTP/2's
      # `Amber::HTTP2::StreamResponse::SlotStreamOutput` include it.
      #
      # Every `#write`, `#write_byte`, `#flush` and `#close` holds the
      # output's call lock (an `OutputCallLock`, which the including output
      # supplies as `#call_lock`) and is counted on the lease for the whole
      # call, so
      # one output runs one call at a time; the first counted call binds a
      # lease (`#bind_lease`, which the including output supplies). `#retire`
      # releases the lease and closes the output for good: later writes
      # raise `IO::Error`, and a release while writes are in flight leaves
      # the lease quarantined until the last of them leaves.
      #
      # The including type is an `HTTP::Server::Response::Output` (it relies
      # on `IO::Buffered`'s `@out_count`, `@closed` and `out_buffer`).
      # :nodoc:
      module RequestSlotCountedOutput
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
        # installed, stays until retirement; a retirement that quarantines it
        # keeps it, so `#writer_count` still sees writes in flight on it, and
        # a clean one replaces it with `RETIRED`.
        @lease = Atomic(RequestSlotLease?).new(nil)
        # The retirement state and the generation the installed lease was
        # bound under. The generation is claimed (0 to non-zero) before the
        # lease is installed, so a call that sees the lease sees its generation.
        @binding = Atomic(UInt64).new(0_u64)

        # Binds a fresh lease for this output, counting the caller as its
        # first writer. Returns the lease and its generation.
        private abstract def bind_lease : {RequestSlotLease, UInt64}

        # The lock this output's calls hold.
        private abstract def call_lock : OutputCallLock

        # Runs the block holding the output's call lock (see
        # `OutputCallLock#synchronize`).
        def synchronize_calls(&)
          call_lock.synchronize { yield }
        end

        # Runs the block holding the output's call lock unless another fiber
        # holds it (see `OutputCallLock#try_synchronize`).
        def try_synchronize_calls(&) : Bool
          call_lock.try_synchronize { yield }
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
          synchronize_calls do
            # Another call may have closed it while this one waited.
            counted { super } unless closed?
          end
          self
        end

        # Flushes and closes the output, then retires it, which releases its
        # lease. A close that waited for another call that closed the output
        # does nothing more.
        def close : Nil
          return if closed?
          begin
            synchronize_calls do
              counted { super } unless closed?
            end
          ensure
            retire
          end
        end

        # A retired output cannot be reopened.
        def reset : Nil
          synchronize_calls do
            raise IO::Error.new("Closed stream") if retired?
            super
          end
        end

        # :nodoc:
        #
        # Runs the block as one counted call on the output: holding its call
        # lock and counted on its lease, so a `#retire` meanwhile quarantines
        # the lease. Raises `IO::Error` once the output is retired. The
        # response's `upgrade` writes its headers this way.
        def counted_call(&)
          counted { yield }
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
          unbuffered_close
          @io = RetiredIO::INSTANCE
          released_cleanly = true
          if !marked && lease
            released_cleanly = lease.release(self, @binding.get & GENERATION_BITS)
          end
          # Released with no write in flight, the lease has nothing left to
          # count: the output lets go of it, so a retired response that is
          # kept (an upgrade handler keeps its context for the connection's
          # life) keeps no buffer reachable.
          @lease.set(RETIRED) if released_cleanly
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

        # Runs the block holding the call lock and counted on the lease,
        # binding one first if there is none, and leaves exactly the lease
        # and generation it entered. The lock comes first: a call still
        # waiting for it is not counted, so a `#retire` meanwhile releases
        # cleanly and the waiting call then fails at its entry.
        private def counted(&)
          synchronize_calls do
            lease, generation = enter
            begin
              yield
            ensure
              lease.leave(generation)
            end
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
          lease, generation = bind_lease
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
      end
    {% end %}
  end
end
