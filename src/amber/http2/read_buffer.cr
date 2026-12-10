module Amber::HTTP2
  # The buffer one HTTP/2 connection reads its socket into. It starts at
  # `SMALL_BYTESIZE`, which holds what a client sends at rest (a WebSocket
  # message, a request's headers, a PING), and grows to `LARGE_BYTESIZE`
  # once a read fills it: room for a whole TLS record's plaintext (16,384
  # bytes, so an upload over TLS takes one read per record) or a whole
  # full-size frame (16,393 bytes, the most one h2c read needs). After `SMALL_READS_BEFORE_SHRINKING` reads in a row
  # that fit the small size it goes back to it, so a connection that
  # carried an upload does not keep the large buffer for the rest of its
  # life. The socket reads straight into it: `ServeConnection` turns off a
  # buffered socket's own read buffering.
  #
  # Both sizes are a byte under what the collector hands out: Boehm GC, as
  # Crystal links it, adds a byte to every object, and above 8 KiB it
  # hands out 8 KiB steps. Measured on the heap: 4,095 bytes cost 4 KiB
  # and 4,096 cost 8 KiB; 16,383 cost 16 KiB, while 16,384, 20,479 and
  # 24,575 all cost 24 KiB, and 24,576 costs 32 KiB.
  #
  # The reader calls `#record_read` after each read, before it feeds the
  # bytes to the core, so the next `#bytes` may be a new buffer. The core itself
  # keeps no view of them (Mica copies the part of a frame still
  # incomplete); the DATA payloads Mica lends view them until the request
  # bodies that hold them copy what is still unread, before the next read
  # into the buffer (`ServeConnection#keep_lent_bytes_before_read`).
  class ReadBuffer
    # Bytes held while reads stay small: one collector page.
    SMALL_BYTESIZE = 4_095

    # Bytes held while reads fill the buffer: 24 KiB of heap, a byte under
    # it, so one read holds a whole TLS record or a whole full-size frame.
    LARGE_BYTESIZE = 24_575

    # Reads in a row that fit `SMALL_BYTESIZE` before a large buffer is let
    # go: a large body sent in pieces keeps it.
    SMALL_READS_BEFORE_SHRINKING = 16

    @bytes = Bytes.empty

    # The buffer the next read goes into, made at the first read: a
    # connection on a TLS socket reads into buffers it borrows (see
    # `ServeConnection#read_socket`) and never makes this one.
    def bytes : Bytes
      @bytes = Bytes.new(SMALL_BYTESIZE) if @bytes.empty?
      @bytes
    end

    @small_reads_in_a_row = 0

    # Sizes the buffer for the next read from *count*, the bytes the last
    # read put in `#bytes`.
    def record_read(count : Int32) : Nil
      # A buffer not made yet is the small one.
      bytesize = @bytes.empty? ? SMALL_BYTESIZE : @bytes.size
      if count == bytesize && bytesize < LARGE_BYTESIZE
        @bytes = Bytes.new(LARGE_BYTESIZE)
        @small_reads_in_a_row = 0
      elsif bytesize > SMALL_BYTESIZE
        if count > SMALL_BYTESIZE
          @small_reads_in_a_row = 0
        else
          @small_reads_in_a_row += 1
          if @small_reads_in_a_row >= SMALL_READS_BEFORE_SHRINKING
            @bytes = Bytes.new(SMALL_BYTESIZE)
            @small_reads_in_a_row = 0
          end
        end
      end
    end
  end
end
