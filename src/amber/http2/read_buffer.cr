module Amber::HTTP2
  # The buffer one HTTP/2 connection reads its socket into. It starts at
  # `SMALL_BYTESIZE`, which holds what a client sends at rest (a WebSocket
  # message, a request's headers, a PING), and grows to `LARGE_BYTESIZE`,
  # about one TLS record's plaintext, once a read fills it. After
  # `SMALL_READS_BEFORE_SHRINKING` reads in a row that fit the small size
  # it goes back to it, so a connection that carried an upload does not
  # keep a record's worth for the rest of its life.
  #
  # A read over TLS returns at most one record's plaintext (16 KiB), so a
  # larger buffer would only hold more on plaintext h2c. Both sizes are a
  # byte under a multiple of the collector's 4 KiB page: it adds a byte to
  # every object, so a 4,096-byte buffer would take 8 KiB of heap and a
  # 16,393-byte one 24 KiB (measured with Boehm GC as Crystal links it).
  #
  # The reader calls `#record_read` after the bytes of each read were fed to
  # the core, which keeps no view of them (Mica copies the part of a frame
  # still incomplete), so the next `#bytes` may be a new buffer.
  class ReadBuffer
    # Bytes held while reads stay small: one collector page.
    SMALL_BYTESIZE = 4_095

    # Bytes held while reads fill the buffer: four collector pages, a byte
    # under a TLS record's largest plaintext.
    LARGE_BYTESIZE = 16_383

    # Reads in a row that fit `SMALL_BYTESIZE` before a large buffer is let
    # go: a large body sent in pieces keeps it.
    SMALL_READS_BEFORE_SHRINKING = 16

    # The buffer the next read goes into.
    getter bytes : Bytes = Bytes.new(SMALL_BYTESIZE)

    @small_reads_in_a_row = 0

    # Sizes the buffer for the next read from *count*, the bytes the last
    # read put in `#bytes`.
    def record_read(count : Int32) : Nil
      if count == @bytes.size && @bytes.size < LARGE_BYTESIZE
        @bytes = Bytes.new(LARGE_BYTESIZE)
        @small_reads_in_a_row = 0
      elsif @bytes.size > SMALL_BYTESIZE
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
