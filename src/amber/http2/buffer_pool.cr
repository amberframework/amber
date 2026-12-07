module Amber::HTTP2
  # Byte buffers that HTTP/2 connections borrow for one socket read, one
  # outbound write or one tunnel message, and give back as soon as it is
  # done. A connection at rest (a WebSocket waiting for its next message)
  # then holds none of them: the buffers are shared by the connections that
  # are busy at the moment, as nginx's per-worker receive buffer and h2o's
  # per-thread recycle bins are. Taking and giving back take no lock
  # (`IdleBuffers`), so a WebSocket message read into a borrowed buffer
  # costs the connection no lock take here.
  #
  # Two sizes are kept, each a byte under what Boehm GC hands out (see
  # `ReadBuffer`): `SMALL_BYTESIZE` (one collector page) for what a client
  # or a tunnel sends at rest, and `LARGE_BYTESIZE` for a whole TLS
  # record's plaintext or a whole full-size frame. A larger request gets a
  # buffer of its own that is not kept.
  #
  # How many idle buffers are kept. A buffer is in flight from `#take` to
  # `#give_back`, and a connection has at most three in flight at once:
  #
  # * one read buffer, from its socket read until the handler has read the
  #   DATA payloads Mica lent from it (`ServeConnection#read_socket`): for a
  #   WebSocket, while its handler works on one message;
  # * the writer's copy of what the core queued, while its socket write
  #   waits (`ServeConnection#take_queued_bytes`); and
  # * a tunnel's write buffer, from a handler's first write of a message to
  #   its flush (`StreamTunnel#hold`).
  #
  # A relay moving small messages takes small buffers only. The most in
  # flight at once is about one per connection whose handler is working
  # on a message or whose socket write is waiting, which in a relay burst
  # (one message fanned out to every player of a game, every game ticking
  # together) can be every connection. Keeping up to
  # `MAX_IDLE_SMALL_BUFFERS` (1,024) lets a relay of up to about a
  # thousand busy connections reuse every buffer of one burst in the next,
  # instead of dropping what is past the cap and making it again (E2 kept
  # 64 and collected 50% more often). The idle cost is bounded: 1,024 x
  # 4 KiB = 4 MiB of small buffers, kept only after a burst had that many
  # in flight, against the 4 KiB read buffer each of those connections
  # held for its whole life before the pool. Large buffers carry uploads
  # and full-size records, which few connections send at once:
  # `MAX_IDLE_LARGE_BUFFERS` (128) x 24 KiB = 3 MiB. At most 7 MiB idle in
  # all.
  #
  # A borrower owns a buffer until it gives it back, and gives it back once:
  # nothing may keep a view of it afterward.
  class BufferPool
    # The size of a buffer for small reads and writes: 4 KiB on the heap.
    SMALL_BYTESIZE = 4_095

    # The size of a buffer for a TLS record's plaintext or a full-size
    # frame: 24 KiB on the heap.
    LARGE_BYTESIZE = 24_575

    # Idle small buffers kept: 4 MiB at most (see the class comment).
    MAX_IDLE_SMALL_BUFFERS = 1_024

    # Idle large buffers kept: 3 MiB at most (see the class comment).
    MAX_IDLE_LARGE_BUFFERS = 128

    # The pool every HTTP/2 server connection borrows from.
    INSTANCE = new

    @idle_small_buffers = IdleBuffers.new(SMALL_BYTESIZE, MAX_IDLE_SMALL_BUFFERS)
    @idle_large_buffers = IdleBuffers.new(LARGE_BYTESIZE, MAX_IDLE_LARGE_BUFFERS)
    @count_of_buffers_made = Atomic(Int64).new(0)

    # :nodoc:
    #
    # For specs: fills every buffer given back with `POISON_BYTE`, so a
    # borrower that gives back a buffer something still views (a request
    # body reading lent DATA) reads the marker, not its bytes. Off by
    # default; specs and spec fixtures turn it on.
    property? poisons_returned_buffers : Bool = false

    # :nodoc:
    #
    # The byte `#poisons_returned_buffers?` fills returned buffers with.
    POISON_BYTE = 'X'.ord.to_u8

    # Returns a buffer of at least *bytesize* bytes: a pooled one up to
    # `LARGE_BYTESIZE`, a new one of exactly *bytesize* beyond it. Takes no
    # lock (see `IdleBuffers`).
    def take(bytesize : Int32) : Bytes
      if bytesize <= SMALL_BYTESIZE
        @idle_small_buffers.take? || make_buffer(SMALL_BYTESIZE)
      elsif bytesize <= LARGE_BYTESIZE
        @idle_large_buffers.take? || make_buffer(LARGE_BYTESIZE)
      else
        Bytes.new(bytesize)
      end
    end

    # Takes back a buffer `#take` returned. One of another size is left to
    # the collector, and so is one past the idle limit. Takes no lock.
    def give_back(bytes : Bytes) : Nil
      bytes.fill(POISON_BYTE) if poisons_returned_buffers?
      if bytes.size == SMALL_BYTESIZE
        @idle_small_buffers.keep(bytes)
      elsif bytes.size == LARGE_BYTESIZE
        @idle_large_buffers.keep(bytes)
      end
    end

    # Returns how many idle buffers of each size the pool holds (for specs).
    def count_of_idle_buffers : {Int32, Int32}
      {@idle_small_buffers.count, @idle_large_buffers.count}
    end

    # Returns how many pooled-size buffers `#take` had to make because none
    # was idle: in a steady load it stops growing once the pool holds
    # enough (for specs and benchmarks).
    def count_of_buffers_made : Int64
      @count_of_buffers_made.get(:relaxed)
    end

    private def make_buffer(bytesize : Int32) : Bytes
      @count_of_buffers_made.add(1, :relaxed)
      Bytes.new(bytesize)
    end

    # The idle buffers of one size, each in a slot of its own, so taking
    # and giving back take no lock: a take empties a slot with one atomic
    # swap and a give-back fills an empty one with one compare-and-set.
    # Neither depends on anything read before it but the slot's own
    # value, so a buffer can never be handed out twice (the ABA problem of
    # a lock-free linked list cannot arise), whichever threads take and
    # give back at once (`-Dpreview_mt`, execution contexts). The slot
    # count is the idle cap.
    #
    # A hint marks where the filled slots end: takes look below it first
    # and give-backs at and above it, so in a steady load each finds its
    # slot in a step or two. The hint is only a starting point; a full
    # scan finds any idle buffer, or any empty slot, it missed.
    #
    # An idle count, changed after each slot a take empties or a give-back
    # fills, lets a take from an empty pool and a give-back to a full one
    # return at once, without a scan of every slot: at startup and in a
    # burst past the largest one so far, when latency matters most. It is
    # a hint too: a stale count only makes a new buffer, or leaves one to
    # the collector, a slot could have served.
    private class IdleBuffers
      def initialize(@bytesize : Int32, count : Int32)
        @list_of_slots = Array(Slot).new(count) { Slot.new }
        @filled_below = Atomic(Int32).new(0)
        @idle_count = Atomic(Int32).new(0)
      end

      # Returns an idle buffer, or nil when none is idle.
      def take? : Bytes?
        return nil if @idle_count.get(:relaxed) <= 0
        hint = @filled_below.get(:relaxed)
        (hint - 1).downto(0) do |index|
          bytes = take_from?(index, hint)
          return bytes if bytes
        end
        (hint...@list_of_slots.size).each do |index|
          bytes = take_from?(index, hint)
          return bytes if bytes
        end
        nil
      end

      # Keeps *bytes* idle when a slot is empty; otherwise leaves it to the
      # collector.
      def keep(bytes : Bytes) : Nil
        return if @idle_count.get(:relaxed) >= @list_of_slots.size
        hint = @filled_below.get(:relaxed)
        (hint...@list_of_slots.size).each { |index| return if keep_in?(index, hint, bytes) }
        (hint - 1).downto(0) { |index| return if keep_in?(index, hint, bytes) }
      end

      # Returns how many slots hold a buffer (for specs).
      def count : Int32
        @list_of_slots.count(&.filled?)
      end

      private def take_from?(index : Int32, hint : Int32) : Bytes?
        pointer = @list_of_slots.unsafe_fetch(index).take?
        return nil unless pointer
        @idle_count.sub(1, :relaxed)
        @filled_below.set(index, :relaxed) unless index == hint
        Bytes.new(pointer, @bytesize)
      end

      private def keep_in?(index : Int32, hint : Int32, bytes : Bytes) : Bool
        return false unless @list_of_slots.unsafe_fetch(index).try_keep(bytes.to_unsafe)
        @idle_count.add(1, :relaxed)
        @filled_below.set(index + 1, :relaxed) unless index + 1 == hint
        true
      end
    end

    # One idle buffer's place in `IdleBuffers`: the buffer's address, or
    # null while empty. The collector sees the address, so a kept buffer
    # stays alive.
    private class Slot
      @address = Atomic(Pointer(UInt8)).new(Pointer(UInt8).null)

      # Empties the slot and returns the buffer it held, or nil when empty.
      def take? : Pointer(UInt8)?
        return nil if @address.get(:relaxed).null?
        pointer = @address.swap(Pointer(UInt8).null, :acquire)
        pointer.null? ? nil : pointer
      end

      # Fills the slot with *pointer* when it is empty; returns whether it
      # did.
      def try_keep(pointer : Pointer(UInt8)) : Bool
        return false unless @address.get(:relaxed).null?
        _, has_kept = @address.compare_and_set(Pointer(UInt8).null, pointer, :release, :relaxed)
        has_kept
      end

      def filled? : Bool
        !@address.get(:acquire).null?
      end
    end
  end
end
