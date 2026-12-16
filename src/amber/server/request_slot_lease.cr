{% if flag?(:unix) %}
  # Memory-mapping constants that stdlib's `LibC` does not declare, for
  # `Amber::Server::RequestSlotPool`'s region.
  lib LibAmberRequestSlots
    {% if flag?(:linux) %}
      # Reserve no swap for the region: untouched slots cost address space only.
      MAP_NORESERVE = 0x4000
      # Hands a cold slot's pages back to the kernel; on Linux the next
      # touch reads zeros.
      MADV_TRIM = 4 # MADV_DONTNEED
    {% elsif flag?(:darwin) %}
      MAP_NORESERVE = 0
      # macOS's reusable-pages advice; best effort, not measured. The pages
      # may keep their old bytes, which is safe: only `[0, @out_count)` is
      # ever sent.
      MADV_TRIM = 7 # MADV_FREE_REUSABLE
      # Tells macOS a trimmed slot's pages are in use again, so the task's
      # footprint counts them (pairs with `MADV_TRIM`).
      MADV_REUSE = 8 # MADV_FREE_REUSE
    {% else %}
      MAP_NORESERVE = 0
      MADV_TRIM     = LibC::MADV_DONTNEED
    {% end %}

    fun mincore(addr : Void*, length : LibC::SizeT, vec : UInt8*) : LibC::Int
  end
{% end %}

module Amber
  class Server
    # What a lease is bound to: an output object (`SlotOutput`, and on HTTP/2
    # `StreamOutput`), never a fiber (design S6).
    module RequestSlotOwner
    end

    # The lease state of one response buffer (a pooled `RequestSlot` or a
    # `HeapRequestSlotLease`), held in one `Atomic(UInt64)` word changed only
    # by compare-and-set: a 48-bit generation, one released bit and a 15-bit
    # count of writes in flight (design section 3.1).
    #
    # | Event | From | To |
    # |---|---|---|
    # | free | | `(g, 1, 0)` |
    # | `#bind?` (the binder is counted) | `(g, 1, 0)` | `(g+1, 0, 1)` |
    # | `#enter` | `(h, 0, n)` | `(h, 0, n+1)` |
    # | `#leave` | `(h, r, n)` | `(h, r, n-1)`; returns the buffer when r = 1 and n-1 = 0 |
    # | `#release` | `(h, 0, n)` | `(h, 1, n)`; returns the buffer when n = 0 |
    #
    # Exactly one party sees the move to "released with no writers", so the
    # buffer is returned exactly once and never while a write can still read
    # it.
    abstract class RequestSlotLease
      # A return presented by an output that does not own the lease, or with
      # a generation it was not bound under (design S6).
      class WrongOwnerError < Exception
      end

      # A second return of the same binding (design S6).
      class AlreadyReturnedError < Exception
      end

      # The lease word is in a state its transition table does not allow.
      class StateError < Exception
      end

      GENERATION_SHIFT = 16
      GENERATION_MASK  = (1_u64 << 48) - 1
      RELEASED_BIT     = 1_u64 << 15
      WRITER_MASK      = RELEASED_BIT - 1
      # Writes in flight one lease admits; an entry past it raises `IO::Error`.
      MAX_WRITERS = WRITER_MASK

      # The buffer's first byte. Read it only inside a counted call (after
      # `#enter` or `#bind?` succeeded and before the matching `#leave`): a
      # `HeapRequestSlotLease` handed to an upgrade handler frees its buffer
      # (`HeapRequestSlotLease#free_the_buffer_unless_bound`), and its pointer
      # is null from then on.
      getter buffer : UInt8*
      # The buffer's size in bytes.
      getter bytesize : UInt32

      @word : Atomic(UInt64) = Atomic(UInt64).new(RELEASED_BIT)
      @owner : RequestSlotOwner? = nil

      def initialize(@buffer : UInt8*, @bytesize : UInt32)
      end

      # Binds this free lease for *owner*, counting the binder as its first
      # writer. Returns the new generation, or `nil` when the lease is not
      # free.
      def bind?(owner : RequestSlotOwner) : UInt64?
        current = @word.get
        loop do
          return nil unless current & (RELEASED_BIT | WRITER_MASK) == RELEASED_BIT

          generation = (self.class.generation_of(current) + 1) & GENERATION_MASK
          # Generation 0 means "never bound" to an output.
          generation = 1_u64 if generation == 0
          current, swapped = @word.compare_and_set(current, (generation << GENERATION_SHIFT) | 1_u64)
          if swapped
            @owner = owner
            return generation
          end
        end
      end

      # Counts one more write in flight under *generation*. Raises
      # `IO::Error` (closed) when the lease was released or rebound, or
      # when the count would pass `MAX_WRITERS`.
      def enter(generation : UInt64) : Nil
        current = @word.get
        loop do
          unless self.class.generation_of(current) == generation && current & RELEASED_BIT == 0
            raise IO::Error.new("Closed stream")
          end
          if current & WRITER_MASK == MAX_WRITERS
            raise IO::Error.new("Too many writes in flight on one response")
          end
          current, swapped = @word.compare_and_set(current, current + 1)
          return if swapped
        end
      end

      # Ends one write in flight under *generation*; the last writer to
      # leave a released lease returns its buffer.
      def leave(generation : UInt64) : Nil
        current = @word.get
        loop do
          # Checked before the word changes, so a leave with no write in
          # flight, or under a stale generation, raises and leaves the word
          # as it was.
          unless self.class.generation_of(current) == generation && current & WRITER_MASK > 0
            raise StateError.new("Request slot left under generation #{generation} in state #{self.class.describe(current)}")
          end
          current, swapped = @word.compare_and_set(current, current - 1_u64)
          next unless swapped
          returned if current & (RELEASED_BIT | WRITER_MASK) == RELEASED_BIT | 1_u64
          return
        end
      end

      # Releases the binding *owner* made under *generation*. Returns `true`
      # when the buffer went back at once, `false` when writes are still in
      # flight (quarantined: the last of them returns it).
      def release(owner : RequestSlotOwner, generation : UInt64) : Bool
        unless owner.same?(@owner)
          raise WrongOwnerError.new("Request slot released by an output that does not own it")
        end
        current = @word.get
        loop do
          unless self.class.generation_of(current) == generation
            raise WrongOwnerError.new("Request slot released under generation #{generation}, bound under #{self.class.generation_of(current)}")
          end
          raise AlreadyReturnedError.new("Request slot already released") if current & RELEASED_BIT != 0

          current, swapped = @word.compare_and_set(current, current | RELEASED_BIT)
          if swapped
            return false unless current & WRITER_MASK == 0
            returned
            return true
          end
        end
      end

      # Whether the binding made under *generation* still has writes in
      # flight.
      def writers_in_flight?(generation : UInt64) : Bool
        current = @word.get
        self.class.generation_of(current) == generation && current & WRITER_MASK > 0
      end

      # Whether the lease's current binding was released (free, or
      # quarantined until its last writer leaves).
      def released? : Bool
        @word.get & RELEASED_BIT != 0
      end

      # Whether the lease is free: released, with no writer.
      def free? : Bool
        @word.get & (RELEASED_BIT | WRITER_MASK) == RELEASED_BIT
      end

      # Whether the lease is released while writes are still in flight.
      def quarantined? : Bool
        current = @word.get
        current & RELEASED_BIT != 0 && current & WRITER_MASK > 0
      end

      # The writes in flight now.
      def writer_count : Int32
        (@word.get & WRITER_MASK).to_i32
      end

      # The generation of the current or last binding.
      def generation : UInt64
        self.class.generation_of(@word.get)
      end

      # Called once, by whichever party saw the move to "released with no
      # writers".
      protected abstract def returned : Nil

      protected def self.generation_of(word : UInt64) : UInt64
        word >> GENERATION_SHIFT
      end

      protected def self.describe(word : UInt64) : String
        "(generation #{generation_of(word)}, released #{word & RELEASED_BIT != 0}, writers #{word & WRITER_MASK})"
      end

      # Fills *bytesize* bytes at *buffer* with a marker naming the slot
      # *index* (`heap` for a heap lease, which has none) and *generation*, so a stale-tail bug shows up as a recognizable marker
      # in another request's bytes (design S7).
      # collar: none, called only by RequestSlotLease#leave and #release, whose collared specs drive it (request_slot_lease_spec.cr)
      protected def self.poison(buffer : UInt8*, bytesize : UInt32, index : UInt16?, generation : UInt64) : Nil
        marker = "<#{POISON_MARKER}:#{index || "heap"}:#{generation}>".to_slice
        offset = 0_u32
        while offset < bytesize
          count = {marker.size.to_u32, bytesize - offset}.min
          marker.to_unsafe.copy_to(buffer + offset, count)
          offset += count
        end
      end
    end

    # The text every poisoned buffer repeats.
    POISON_MARKER = "AMBER-SLOT-POISON"

    # A response buffer from the collector's heap with the same lease word as
    # a `RequestSlot`: the fallback when the pool is empty (one per request,
    # left to the collector), and with request slots off the one buffer each
    # HTTP/1.1 connection rebinds for every request.
    class HeapRequestSlotLease < RequestSlotLease
      getter? poison_on_release : Bool

      # *bytesize* runs from `RequestSlotPool::MIN_BUFFER_BYTESIZE` to
      # `MAX_BUFFER_BYTESIZE`; anything else raises `ArgumentError` before
      # the buffer is allocated.
      def initialize(bytesize : UInt32, @poison_on_release : Bool = false)
        RequestSlotPool.buffer_bytesize_within_range(bytesize)
        super(GC.malloc_atomic(bytesize).as(UInt8*), bytesize)
      end

      # collar: none, called only by RequestSlotLease#leave and #release, whose collared specs drive it (request_slot_lease_spec.cr)
      protected def returned : Nil
        RequestSlotLease.poison(buffer, bytesize, nil, generation) if @poison_on_release
      end

      # Frees the buffer at once when the lease is free, and leaves the lease
      # unbindable (generation 0, not released) with a null buffer pointer, so
      # no write can reach the buffer afterward: `#bind?` needs the released
      # bit and `#enter` needs a bound generation. Returns whether it freed the
      # buffer; a bound or quarantined lease keeps it for its writer.
      #
      # Dropping the references is not enough for a connection handed to an
      # upgrade handler, and neither is nulling the lease's pointer: stale
      # words on that connection's fiber stack can point at the lease or at
      # the buffer itself, and keep the buffer from ever being collected while
      # the WebSocket runs. At 1,000 idle WebSockets, leaving the buffer to the
      # collector kept about 31 KiB more per connection than freeing it.
      #
      # Only `RequestSlotSource#stop_holding_the_connection_lease` and
      # `SlotOutput#free_its_heap_buffer` call it, once the response that
      # wrote on the lease is retired. Every read of `#buffer` happens inside
      # a counted call, which the compare-and-set to generation 0 shuts out.
      # :nodoc:
      # collar: none, a :nodoc: method whose only change is its zero size's type; request_slot_lease_spec.cr "#free_the_buffer_unless_bound" drives it at both edges
      def free_the_buffer_unless_bound : Bool
        current = @word.get
        return false unless current & (RELEASED_BIT | WRITER_MASK) == RELEASED_BIT
        _, swapped = @word.compare_and_set(current, 0_u64)
        return false unless swapped

        freed_buffer = @buffer
        @buffer = Pointer(UInt8).null
        @bytesize = 0_u32
        GC.free(freed_buffer.as(Void*))
        true
      end
    end

    # The marker an output's lease reference holds once it is retired.
    # :nodoc:
    class RetiredRequestSlotLease < RequestSlotLease
      INSTANCE = new

      def initialize
        super(Pointer(UInt8).null, 0)
        @word = Atomic(UInt64).new(0_u64)
      end

      # collar: none, called only by RequestSlotLease#leave and #release, whose collared specs drive it (request_slot_lease_spec.cr)
      protected def returned : Nil
        raise StateError.new("The retired marker is never bound")
      end
    end

    # One buffer of a `RequestSlotPool`'s region, allocated once when the
    # pool is built. The region is outside the collector's heap and lives as
    # long as the process, so the raw pointer is sound.
    class RequestSlot < RequestSlotLease
      # The slot's position in its pool.
      getter index : UInt16
      # Set when the slot is taken, cleared by each trim; a free slot found
      # clear at a trim is cold. Changed only under the pool's lock.
      property? taken_since_trim : Bool = false
      # Whether the slot's pages were handed back since it was last taken.
      # Changed only under the pool's lock or while the trim holds the slot.
      property? trimmed : Bool = false

      def initialize(@pool : RequestSlotPool, @index : UInt16, buffer : UInt8*, bytesize : UInt32)
        super(buffer, bytesize)
      end

      # collar: none, called only by RequestSlotLease#leave and #release, whose collared specs drive it (request_slot_lease_spec.cr)
      protected def returned : Nil
        RequestSlotLease.poison(buffer, bytesize, @index, generation) if @pool.poison_on_release?
        @pool.give_back(self)
      end
    end
  end
end
