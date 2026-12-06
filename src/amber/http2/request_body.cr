module Amber::HTTP2
  # The body of one HTTP/2 request, as the handler reads it
  # (`context.request.body`).
  #
  # The connection's reader appends each DATA frame's bytes; a read takes
  # them in order and waits while none have arrived (or, in the handler of
  # a tunnel alone on its connection, reads the socket itself:
  # `ServeConnection#wait_for_request_data`). Bytes the
  # handler has read are credited back to the client (WINDOW_UPDATE) once
  # `ACKNOWLEDGE_THRESHOLD_BYTESIZE` have gathered or the buffer runs dry,
  # so a handler that reads slowly holds the client back by flow control
  # instead of letting the body pile up in memory: at most the stream's
  # window (`server.http2.initial_window_size`) is ever buffered.
  #
  # Every field is guarded by the connection's lock; the methods marked
  # protected are called with it held.
  class RequestBody < IO
    # Consumed bytes gathered before they are credited back to the client.
    ACKNOWLEDGE_THRESHOLD_BYTESIZE = 16_384

    # The oldest unread chunk. A body that arrives in one DATA frame, the
    # usual small request, lives here alone, so it needs no queue.
    @first_chunk : Bytes? = nil
    # The chunks after the first, made when a second one arrives unread.
    @list_of_later_chunks : Deque(Bytes)? = nil
    # Bytes of the first chunk already read.
    @first_chunk_offset = 0
    # How many of the newest chunks are lent by the connection's read
    # buffer (see `#append`), until `#keep_lent_bytes` copies them.
    @lent_chunk_count = 0
    # Whether the connection lists this body among those whose lent bytes it
    # copies before its next read (`ServeConnection#keep_lent_request_bytes`),
    # so it is listed once however its count of lent chunks changes.
    protected property? listed_for_lent_bytes : Bool = false
    @buffered_bytesize = 0
    @unacknowledged_bytesize = 0
    @has_ended = false
    @was_aborted = false
    @is_closed = false
    @has_received_data = false
    # Set when the request carries `Expect: 100-continue`; cleared once the
    # first read has answered it.
    @expects_continue = false

    def initialize(@connection : ServeConnection, @stream : Stream)
    end

    # The id of the stream this body arrives on.
    def stream_id : Int32
      @stream.id
    end

    def read(slice : Bytes) : Int32
      return 0 if slice.empty?
      raise IO::Error.new("Closed stream") if @is_closed
      loop do
        count = @connection.read_request_body(self, @stream, slice)
        return count if count
        @connection.wait_for_request_data(@stream)
      end
    end

    def write(slice : Bytes) : NoReturn
      raise IO::Error.new("An HTTP/2 request body is read-only")
    end

    def close : Nil
      @is_closed = true
    end

    def closed? : Bool
      @is_closed
    end

    # Returns `true` once the client has sent the whole body (END_STREAM).
    protected def has_ended? : Bool
      @has_ended
    end

    # Returns `true` while the client may still send body bytes.
    protected def accepts_data? : Bool
      !@has_ended && !@was_aborted
    end

    protected def buffered_bytesize : Int32
      @buffered_bytesize
    end

    protected def expects_continue=(@expects_continue : Bool)
    end

    # Returns `true`, once, at the first read of a body whose client waits
    # for a 100 (Continue) response and has sent no body bytes yet.
    protected def take_continue_request : Bool
      return false unless @expects_continue
      @expects_continue = false
      !@has_received_data && !@has_ended && !@was_aborted
    end

    # Keeps *received_bytes*, a DATA frame's payload, without copying it.
    # Mica lends it (`Mica::HTTP2::DataReceived#data` from the block form
    # of `receive_data`): it may view the connection's read buffer, which
    # the next socket read overwrites. The connection calls
    # `#keep_lent_bytes` before that read, which copies only what the
    # handler has not read yet; a handler that reads each payload before
    # the next socket read (a WebSocket's) copies nothing.
    protected def append(received_bytes : Bytes) : Nil
      @has_received_data = true
      return if received_bytes.empty?
      @lent_chunk_count += 1
      if @first_chunk.nil?
        @first_chunk = received_bytes
      else
        list_of_later_chunks = @list_of_later_chunks ||= Deque(Bytes).new
        list_of_later_chunks << received_bytes
      end
      @buffered_bytesize += received_bytes.size
    end

    # Returns `true` while a second chunk waits behind the first, so the
    # body holds a queue (for specs).
    protected def holds_later_chunks? : Bool
      list_of_later_chunks = @list_of_later_chunks
      !list_of_later_chunks.nil? && !list_of_later_chunks.empty?
    end

    # Returns `true` while the body holds lent chunks `#keep_lent_bytes`
    # has not copied yet.
    protected def holds_lent_bytes? : Bool
      @lent_chunk_count > 0
    end

    # Copies the unread part of every lent chunk, so the body keeps its
    # bytes after the connection reads its socket into the buffer they
    # view. The lent chunks are the newest ones: the last of the later
    # chunks, and the first chunk too once no more later chunks are left
    # than were lent.
    protected def keep_lent_bytes : Nil
      lent_count = @lent_chunk_count
      return if lent_count == 0
      @lent_chunk_count = 0
      later_count = 0
      if list_of_later_chunks = @list_of_later_chunks
        later_count = list_of_later_chunks.size
        (Math.max(later_count - lent_count, 0)...later_count).each do |index|
          list_of_later_chunks[index] = list_of_later_chunks[index].dup
        end
      end
      if lent_count > later_count && (chunk = @first_chunk)
        @first_chunk = (chunk + @first_chunk_offset).dup
        @first_chunk_offset = 0
      end
    end

    protected def mark_ended : Nil
      @has_ended = true
    end

    protected def mark_aborted : Nil
      @was_aborted = true
    end

    # Copies buffered bytes into *slice*. Returns the count, 0 at the end of
    # the body, or nil when the caller must wait for more. Raises
    # `StreamClosedError` once the stream was reset.
    protected def take_into(slice : Bytes) : Int32?
      if chunk = @first_chunk
        remaining_chunk = chunk + @first_chunk_offset
        count = Math.min(slice.size, remaining_chunk.size)
        slice.copy_from(remaining_chunk.to_unsafe, count)
        if count == remaining_chunk.size
          list_of_later_chunks = @list_of_later_chunks
          @first_chunk = list_of_later_chunks ? list_of_later_chunks.shift? : nil
          @first_chunk_offset = 0
        else
          @first_chunk_offset += count
        end
        @buffered_bytesize -= count
        @unacknowledged_bytesize += count
        return count
      end
      raise StreamClosedError.new("The client reset the stream") if @was_aborted
      return 0 if @has_ended
      nil
    end

    # Returns the consumed bytes to credit now, and forgets them: all of
    # them once the threshold is reached or nothing is left to read.
    protected def take_acknowledgement : Int32
      return 0 if @unacknowledged_bytesize == 0
      return 0 if @unacknowledged_bytesize < ACKNOWLEDGE_THRESHOLD_BYTESIZE && @buffered_bytesize > 0
      count = @unacknowledged_bytesize
      @unacknowledged_bytesize = 0
      count
    end

    # Drops what the handler left unread and returns the bytes to credit
    # for it, the consumed ones not yet credited included.
    protected def discard : Int32
      count = @buffered_bytesize + @unacknowledged_bytesize
      @first_chunk = nil
      if list_of_later_chunks = @list_of_later_chunks
        list_of_later_chunks.clear
      end
      @first_chunk_offset = 0
      @lent_chunk_count = 0
      @buffered_bytesize = 0
      @unacknowledged_bytesize = 0
      count
    end
  end
end
