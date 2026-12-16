require "./request_slot_lease"

module Amber
  class Server
    # The response buffers of one server process, mapped once when the
    # server starts and recycled for every response (design AC12, section
    # 3.1).
    #
    # The region is one anonymous mapping outside the collector's heap, with
    # a `PROT_NONE` guard page at each end. Built with `-Damber_slot_guards`
    # (the specs pass it), a guard page also follows every slot and `count`
    # is capped at `GUARDED_MAX_COUNT`. Free slots form a last-in-first-out
    # stack, so the slots in steady use stay warm; `#trim` hands the pages of
    # slots no request took since the previous trim back to the kernel. On a
    # platform without `mmap` each slot is one `GC.malloc_atomic` block, with
    # no guard pages or trimming.
    #
    # The pool never makes a response wait: `RequestSlotSource` falls back to
    # a `HeapRequestSlotLease` when the pool is empty and counts a slot miss.
    #
    # ```
    # pool = Amber::Server::RequestSlotPool.new(count: 1_024, buffer_bytesize: 32_768)
    # pool.start_trimming(10.seconds)
    # ```
    class RequestSlotPool
      # The most slots one pool holds.
      MAX_COUNT = 16_384_u16
      # The most slots with a guard page after every slot (`-Damber_slot_guards`).
      GUARDED_MAX_COUNT = 1_024_u16
      # The response buffer size when none is given: `IO::DEFAULT_BUFFER_SIZE`
      # (32 KiB). See decision 0057.
      DEFAULT_BUFFER_BYTESIZE = IO::DEFAULT_BUFFER_SIZE.to_u32
      # The smallest slot buffer, before rounding to pages
      # (`server.request_slots.buffer_bytesize`).
      MIN_BUFFER_BYTESIZE = 4_096_u32
      # The largest slot buffer, before rounding to pages
      # (`server.request_slots.buffer_bytesize`).
      MAX_BUFFER_BYTESIZE = 1_048_576_u32
      # Whether this build puts a guard page after every slot.
      GUARDS_EVERY_SLOT = {{ flag?(:amber_slot_guards) }}
      # Whether the region is mapped with `mmap` (any Unix).
      MAPPED = {{ flag?(:unix) }}

      # The region could not be mapped or protected.
      class RegionError < Exception
      end

      # How many slots the pool holds.
      getter count : UInt16
      # Each slot's buffer size, a whole number of pages.
      getter buffer_bytesize : UInt32
      # Whether a slot is filled with a marker each time it returns
      # (design S7).
      getter? poison_on_release : Bool
      # Every slot, in region order.
      getter list_of_slots : Array(RequestSlot)
      # The address space the region reserves, guard pages included.
      getter region_bytesize : UInt64 = 0_u64

      @list_of_free_slots : Array(RequestSlot) = [] of RequestSlot
      @lock = Mutex.new
      @slot_miss_count = Atomic(Int64).new(0_i64)
      @reuse_advice_count = Atomic(Int64).new(0_i64)
      @region = Pointer(UInt8).null
      @trimming = Atomic(Bool).new(false)

      # Returns the operating system's page size.
      def self.page_size : UInt32
        {% if flag?(:unix) %}
          LibC.sysconf(LibC::SC_PAGESIZE).to_u32
        {% else %}
          4_096_u32
        {% end %}
      end

      # Returns *bytesize* rounded up to a whole number of pages. Raises
      # `ArgumentError` when that is past `UInt32::MAX` (a size within one
      # page of it).
      def self.round_to_pages(bytesize : UInt32) : UInt32
        page = page_size.to_u64
        rounded = ((bytesize.to_u64 + page - 1) // page) * page
        if rounded > UInt32::MAX
          raise ArgumentError.new("#{bytesize} bytes rounded up to whole pages of #{page} bytes is past #{UInt32::MAX}")
        end
        rounded.to_u32
      end

      # Returns *value* as a response buffer size, or raises `ArgumentError`
      # when it is outside `MIN_BUFFER_BYTESIZE` to `MAX_BUFFER_BYTESIZE`.
      # Every constructor that takes a buffer size checks it here before it
      # allocates, so the size `IO::Buffered` gets as an `Int32` is in range
      # (decision 0057).
      def self.buffer_bytesize_within_range(value : UInt32) : UInt32
        unless value.in?(MIN_BUFFER_BYTESIZE..MAX_BUFFER_BYTESIZE)
          raise ArgumentError.new("Response buffer size must be between #{MIN_BUFFER_BYTESIZE} and #{MAX_BUFFER_BYTESIZE}, got #{value}")
        end
        value
      end

      # The number of slots `server.request_slots.count` unset gives: one
      # per HTTP/1.1 connection the server holds plus 1,024 for HTTP/2
      # streams writing at once, at most `MAX_COUNT`; 2,048 when
      # *max_connections* is 0 (no limit).
      def self.count_for(max_connections : UInt32) : UInt16
        return 2_048_u16 if max_connections == 0
        {max_connections.to_i64 + 1_024, MAX_COUNT.to_i64}.min.to_u16
      end

      # *count* runs from 1 to `MAX_COUNT` (`GUARDED_MAX_COUNT` is used past
      # it under `-Damber_slot_guards`); anything else raises `ArgumentError`.
      # *buffer_bytesize* runs from `MIN_BUFFER_BYTESIZE` to
      # `MAX_BUFFER_BYTESIZE` and is rounded up to whole pages; anything else
      # raises `ArgumentError`.
      def initialize(count : UInt16, buffer_bytesize : UInt32, @poison_on_release : Bool = false)
        raise ArgumentError.new("Request slot count must be between 1 and #{MAX_COUNT}, got #{count}") unless count.in?(1_u16..MAX_COUNT)
        self.class.buffer_bytesize_within_range(buffer_bytesize)
        if GUARDS_EVERY_SLOT && count > GUARDED_MAX_COUNT
          count = GUARDED_MAX_COUNT
        end
        @count = count
        @buffer_bytesize = self.class.round_to_pages(buffer_bytesize)
        @list_of_slots = Array(RequestSlot).new(count)
        {% if flag?(:unix) %}
          map_region
        {% else %}
          count.times do |index|
            @list_of_slots << RequestSlot.new(self, index, GC.malloc_atomic(@buffer_bytesize).as(UInt8*), @buffer_bytesize)
          end
        {% end %}
        # The top of the stack is the end of the array; slot 0 is taken first.
        @list_of_free_slots = @list_of_slots.reverse
      end

      # Takes the slot on top of the free stack, or returns `nil` when every
      # slot is in use. The caller binds it (`RequestSlotLease#bind?`).
      def try_take : RequestSlot?
        was_trimmed = false
        slot = @lock.synchronize do
          taken = @list_of_free_slots.pop?
          if taken
            taken.taken_since_trim = true
            was_trimmed = taken.trimmed?
            taken.trimmed = false
          end
          taken
        end
        advise_reuse(slot) if slot && was_trimmed
        slot
      end

      # How many times a trimmed slot, taken again, was advised back into
      # use (`MADV_FREE_REUSE`, macOS only; 0 elsewhere).
      def reuse_advice_count : Int64
        @reuse_advice_count.get
      end

      # On macOS, pages advised `MADV_FREE_REUSABLE` are advised
      # `MADV_FREE_REUSE` before they are used again, or the task's
      # footprint accounting stays off. Linux needs nothing: a touch after
      # `MADV_DONTNEED` faults in fresh pages.
      private def advise_reuse(slot : RequestSlot) : Nil
        {% if flag?(:darwin) %}
          if LibC.madvise(slot.buffer.as(Void*), @buffer_bytesize, LibAmberRequestSlots::MADV_REUSE) == 0
            @reuse_advice_count.add(1_i64)
          end
        {% end %}
      end

      # Returns a fresh heap-backed lease for a response that found the pool
      # empty, and counts the miss.
      def fallback_lease : HeapRequestSlotLease
        @slot_miss_count.add(1_i64)
        HeapRequestSlotLease.new(@buffer_bytesize, @poison_on_release)
      end

      # Responses that found the pool empty since it was built.
      def slot_miss_count : Int64
        @slot_miss_count.get
      end

      # Free slots now (slots out for a trim count as taken).
      def free_count : Int32
        @lock.synchronize { @list_of_free_slots.size }
      end

      # Whether every slot is back on the free stack and none is quarantined.
      def all_slots_free? : Bool
        free_count == @count && @list_of_slots.all?(&.free?)
      end

      # Puts a returned slot back on top of the free stack. Called by the
      # slot when the last party lets it go.
      protected def give_back(slot : RequestSlot) : Nil
        @lock.synchronize { @list_of_free_slots.push(slot) }
      end

      # Hands the pages of every free slot that no request took since the
      # previous trim back to the kernel, and returns how many slots it
      # trimmed. Cold slots leave the stack under the lock, are advised
      # outside it, and go back at the bottom, so takes never wait on a
      # trim. A no-op where the region is not mapped.
      def trim : Int32
        {% if flag?(:unix) %}
          list_of_cold_slots = @lock.synchronize do
            list_of_cold, list_of_warm = @list_of_free_slots.partition { |slot| !slot.taken_since_trim? && !slot.trimmed? }
            list_of_warm.each { |slot| slot.taken_since_trim = false }
            @list_of_free_slots = list_of_warm
            list_of_cold
          end
          return 0 if list_of_cold_slots.empty?

          list_of_cold_slots.each do |slot|
            if LibC.madvise(slot.buffer.as(Void*), @buffer_bytesize, LibAmberRequestSlots::MADV_TRIM) == 0
              slot.trimmed = true
            end
          end
          @lock.synchronize { @list_of_free_slots[0, 0] = list_of_cold_slots }
          list_of_cold_slots.size
        {% else %}
          0
        {% end %}
      end

      # Starts a fiber that trims every *interval* until `#stop_trimming`.
      # Trimming stays off while the pool poisons returned slots, since it
      # would wipe the markers.
      def start_trimming(interval : Time::Span) : Nil
        return if @poison_on_release || !MAPPED
        return unless @trimming.swap(true) == false

        spawn(name: "amber-request-slot-trim") do
          while @trimming.get
            sleep interval
            trim if @trimming.get
          end
        end
      end

      # Stops the trim fiber after its current sleep.
      def stop_trimming : Nil
        @trimming.set(false)
      end

      # Returns how many of *slot*'s pages are resident, through `mincore`
      # (Linux and macOS); `nil` where it is not available.
      def resident_pages(slot : RequestSlot) : Int32?
        {% if flag?(:unix) %}
          pages = @buffer_bytesize // self.class.page_size
          list_of_flags = Bytes.new(pages)
          return nil unless LibAmberRequestSlots.mincore(slot.buffer.as(Void*), @buffer_bytesize, list_of_flags.to_unsafe) == 0
          list_of_flags.count { |flag| flag & 1 != 0 }
        {% else %}
          nil
        {% end %}
      end

      {% if flag?(:unix) %}
        # Maps the region: a guard page, then each slot (followed by its own
        # guard page under `-Damber_slot_guards`), then a guard page when
        # slots carry none.
        private def map_region : Nil
          page = self.class.page_size
          stride = @buffer_bytesize.to_u64 + (GUARDS_EVERY_SLOT ? page.to_u64 : 0_u64)
          @region_bytesize = page.to_u64 + @count.to_u64 * stride + (GUARDS_EVERY_SLOT ? 0_u64 : page.to_u64)
          address = LibC.mmap(nil, @region_bytesize, LibC::PROT_READ | LibC::PROT_WRITE,
            LibC::MAP_PRIVATE | LibC::MAP_ANON | LibAmberRequestSlots::MAP_NORESERVE, -1, 0)
          raise RegionError.new("Could not map #{@region_bytesize} bytes for request slots: #{Errno.value.message}") if address == LibC::MAP_FAILED

          @region = address.as(UInt8*)
          guard(@region)
          @count.times do |index|
            buffer = @region + page + index.to_u64 * stride
            @list_of_slots << RequestSlot.new(self, index, buffer, @buffer_bytesize)
            guard(buffer + @buffer_bytesize) if GUARDS_EVERY_SLOT
          end
          guard(@region + (@region_bytesize - page)) unless GUARDS_EVERY_SLOT
        end

        private def guard(page_address : UInt8*) : Nil
          if LibC.mprotect(page_address.as(Void*), self.class.page_size, LibC::PROT_NONE) != 0
            raise RegionError.new("Could not protect a request slot guard page: #{Errno.value.message}")
          end
        end
      {% end %}
    end
  end
end
