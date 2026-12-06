module Amber::HTTP2
  # Byte buffers that HTTP/2 connections borrow for one socket read, one
  # outbound write or one tunnel message, and give back as soon as it is
  # done. A connection at rest (a WebSocket waiting for its next message)
  # then holds none of them: the buffers are shared by the connections that
  # are busy at the moment, as nginx's per-worker receive buffer and h2o's
  # per-thread recycle bins are.
  #
  # Two sizes are kept, each a byte under what Boehm GC hands out (see
  # `ReadBuffer`): `SMALL_BYTESIZE` (one collector page) for what a client
  # or a tunnel sends at rest, and `LARGE_BYTESIZE` for a whole TLS
  # record's plaintext or a whole full-size frame. A larger request gets a
  # buffer of its own that is not kept. At most `MAX_IDLE_BUFFERS_PER_SIZE`
  # idle buffers of each size are kept; more go to the collector.
  #
  # A borrower owns a buffer until it gives it back, and gives it back once:
  # nothing may keep a view of it afterward.
  class BufferPool
    # The size of a buffer for small reads and writes: 4 KiB on the heap.
    SMALL_BYTESIZE = 4_095

    # The size of a buffer for a TLS record's plaintext or a full-size
    # frame: 24 KiB on the heap.
    LARGE_BYTESIZE = 24_575

    # Idle buffers kept per size.
    MAX_IDLE_BUFFERS_PER_SIZE = 64

    # The pool every HTTP/2 server connection borrows from.
    INSTANCE = new

    @lock = Mutex.new
    @list_of_idle_small_buffers = [] of Bytes
    @list_of_idle_large_buffers = [] of Bytes

    # Returns a buffer of at least *bytesize* bytes: a pooled one up to
    # `LARGE_BYTESIZE`, a new one of exactly *bytesize* beyond it.
    def take(bytesize : Int32) : Bytes
      if bytesize <= SMALL_BYTESIZE
        @lock.synchronize { @list_of_idle_small_buffers.pop? } || Bytes.new(SMALL_BYTESIZE)
      elsif bytesize <= LARGE_BYTESIZE
        @lock.synchronize { @list_of_idle_large_buffers.pop? } || Bytes.new(LARGE_BYTESIZE)
      else
        Bytes.new(bytesize)
      end
    end

    # Takes back a buffer `#take` returned. One of another size is left to
    # the collector, and so is one past the idle limit.
    def give_back(bytes : Bytes) : Nil
      case bytes.size
      when SMALL_BYTESIZE
        @lock.synchronize do
          @list_of_idle_small_buffers << bytes if @list_of_idle_small_buffers.size < MAX_IDLE_BUFFERS_PER_SIZE
        end
      when LARGE_BYTESIZE
        @lock.synchronize do
          @list_of_idle_large_buffers << bytes if @list_of_idle_large_buffers.size < MAX_IDLE_BUFFERS_PER_SIZE
        end
      end
    end

    # Returns how many idle buffers of each size the pool holds (for specs).
    def count_of_idle_buffers : {Int32, Int32}
      @lock.synchronize { {@list_of_idle_small_buffers.size, @list_of_idle_large_buffers.size} }
    end
  end
end
