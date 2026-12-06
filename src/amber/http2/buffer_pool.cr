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

    @lock = Mutex.new
    @list_of_idle_small_buffers = [] of Bytes
    @list_of_idle_large_buffers = [] of Bytes
    @count_of_buffers_made = 0_i64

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
    # `LARGE_BYTESIZE`, a new one of exactly *bytesize* beyond it.
    def take(bytesize : Int32) : Bytes
      if bytesize <= SMALL_BYTESIZE
        take_pooled(@list_of_idle_small_buffers, SMALL_BYTESIZE)
      elsif bytesize <= LARGE_BYTESIZE
        take_pooled(@list_of_idle_large_buffers, LARGE_BYTESIZE)
      else
        Bytes.new(bytesize)
      end
    end

    # Takes back a buffer `#take` returned. One of another size is left to
    # the collector, and so is one past the idle limit.
    def give_back(bytes : Bytes) : Nil
      bytes.fill(POISON_BYTE) if poisons_returned_buffers?
      if bytes.size == SMALL_BYTESIZE
        keep_idle(@list_of_idle_small_buffers, bytes, MAX_IDLE_SMALL_BUFFERS)
      elsif bytes.size == LARGE_BYTESIZE
        keep_idle(@list_of_idle_large_buffers, bytes, MAX_IDLE_LARGE_BUFFERS)
      end
    end

    # Returns how many idle buffers of each size the pool holds (for specs).
    def count_of_idle_buffers : {Int32, Int32}
      @lock.synchronize { {@list_of_idle_small_buffers.size, @list_of_idle_large_buffers.size} }
    end

    # Returns how many pooled-size buffers `#take` had to make because none
    # was idle: in a steady load it stops growing once the pool holds
    # enough (for specs and benchmarks).
    def count_of_buffers_made : Int64
      @lock.synchronize { @count_of_buffers_made }
    end

    private def take_pooled(list_of_idle_buffers : Array(Bytes), bytesize : Int32) : Bytes
      idle = @lock.synchronize do
        buffer = list_of_idle_buffers.pop?
        @count_of_buffers_made += 1 unless buffer
        buffer
      end
      idle || Bytes.new(bytesize)
    end

    private def keep_idle(list_of_idle_buffers : Array(Bytes), bytes : Bytes, max_idle_count : Int32) : Nil
      @lock.synchronize do
        list_of_idle_buffers << bytes if list_of_idle_buffers.size < max_idle_count
      end
    end
  end
end
