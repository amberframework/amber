module Amber::HTTP2
  # The body of one HTTP/2 request, as the handler reads it
  # (`context.request.body`).
  #
  # The connection's reader appends each DATA frame's bytes; a read takes
  # them in order and waits while none have arrived (or, in the handler of
  # a tunnel alone on its connection, reads the socket itself:
  # `ServeConnection#read_request_body`). Bytes the
  # handler has read are credited back to the client (WINDOW_UPDATE) once
  # `ACKNOWLEDGE_THRESHOLD_BYTESIZE` have gathered or the buffer runs dry,
  # so a handler that reads slowly holds the client back by flow control
  # instead of letting the body pile up in memory: at most the stream's
  # window (`server.http2.initial_window_size`) is ever buffered, plus the
  # one chunk in the view (below).
  #
  # A read takes the connection's lock once per DATA frame, not once per
  # read: it moves the rest of the oldest chunk into a view only the
  # reading fiber touches (`@view`), and the reads after it copy from that
  # view with no lock until it is empty. A WebSocket decoder makes 3-6
  # small reads per message, so a message whose frame arrived in one DATA
  # frame costs one lock take. The bytes moved into the view count as read
  # for flow control, so the client may send one chunk past what the
  # handler has read. What the connection decides at a locked read (the
  # inline tunnel handing reading off, see
  # `ServeConnection#read_request_body`) now happens after the current
  # DATA frame's view drains, not at the handler's next read. The handler
  # of a tunnel alone on its connection, reading the socket itself, gets
  # the view from that read's own lock take
  # (`ServeConnection#take_inline_tunnel_view`): its message costs that
  # take and the one in which its empty read decided to read the socket.
  #
  # Every other field is guarded by the connection's lock, except
  # `@may_view_lent_bytes`, an atomic the reading fiber clears when its
  # view drains; the methods marked protected are called with the lock
  # held.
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
    # The unread rest of the chunk the last locked read took (see
    # `#take_view_into`). Only the fiber reading the body touches it, with
    # no lock; it is empty whenever that fiber takes the lock to read.
    @view = Bytes.empty
    # Set while the view may point into a read buffer Mica lent, which only
    # a fiber holding the connection's right to read may keep. The reading
    # fiber clears it (release) once its view drains, after its last copy
    # out of that buffer, so the connection, reading it (acquire) under its
    # lock from any thread, gives up a buffer only while a view still
    # needs it. Also cleared at the next locked read, or once the
    # connection left that buffer to the collector
    # (`ServeConnection#keep_inline_tunnel_view_valid`).
    @may_view_lent_bytes = Atomic(Bool).new(false)

    def initialize(@connection : ServeConnection, @stream : Stream)
    end

    # The id of the stream this body arrives on.
    def stream_id : Int32
      @stream.id
    end

    # Reads body bytes into *slice*: the view's first, then the next chunk
    # under the connection's lock. Returns 0 at the end of the body. Raises
    # `StreamClosedError` once the stream was reset, or its handler
    # finished, and nothing is left to read: a fiber the handler started
    # that still reads the body after the handler returned gets the rest of
    # its view (the DATA frame it was reading) before that error.
    def read(slice : Bytes) : Int32
      return 0 if slice.empty?
      raise IO::Error.new("Closed stream") if @is_closed
      loop do
        view = @view
        unless view.empty?
          count = Math.min(slice.size, view.size)
          slice.copy_from(view.to_unsafe, count)
          keep_rest_of_view(view, count)
          return count
        end
        # Waits, when nothing was there, before it returns nil; the read
        # that ends the wait may have filled the view.
        count = @connection.read_request_body(self, @stream, slice)
        return count if count
      end
    end

    # Keeps what follows the first *count* bytes of *view* as the view. A
    # drained view lets go of its buffer (an empty slice pins nothing) and
    # clears the lent mark, so a hand-off after it leaves the read buffer
    # in use.
    private def keep_rest_of_view(view : Bytes, count : Int32) : Nil
      if count < view.size
        @view = view + count
        return
      end
      @view = Bytes.empty
      @may_view_lent_bytes.set(false, :release) if @may_view_lent_bytes.get(:relaxed)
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

    # Moves the unread rest of the oldest chunk into the view and copies the
    # first of it into *slice*, so the reads after this one take no lock.
    # Returns the count, 0 at the end of the body, or nil when the caller
    # must wait for more. Raises `StreamClosedError` once the stream was
    # reset. Called by the fiber reading the body, whose view is empty.
    #
    # A chunk Mica lent is viewed only when *may_view_lent_bytes*: the
    # caller holds the connection's right to read, so nothing reads the
    # socket into that buffer before the view is empty, unless the
    # connection first leaves the buffer to the collector
    # (`#may_view_lent_bytes?`). Otherwise a lent chunk is copied straight
    # into *slice*, read by read under the lock, as before views
    # (`#take_into`).
    protected def take_view_into(slice : Bytes, may_view_lent_bytes : Bool) : Int32?
      return take_into(slice) unless take_view(may_view_lent_bytes)
      view = @view
      count = Math.min(slice.size, view.size)
      slice.copy_from(view.to_unsafe, count)
      keep_rest_of_view(view, count)
      count
    end

    # Moves the unread rest of the oldest chunk into the view, with no copy,
    # and counts it as read for flow control. Returns `false`, the view
    # left empty, when no chunk waits or the oldest is lent and
    # *may_view_lent_bytes* is not set (see `#take_view_into`). Called by
    # the fiber reading the body, whose view is empty: from
    # `#take_view_into`, or from the socket read of the inline tunnel's
    # handler that brought the chunk
    # (`ServeConnection#take_inline_tunnel_view`).
    protected def take_view(may_view_lent_bytes : Bool) : Bool
      @may_view_lent_bytes.set(false, :release)
      chunk = @first_chunk
      return false unless chunk
      list_of_later_chunks = @list_of_later_chunks
      later_count = list_of_later_chunks ? list_of_later_chunks.size : 0
      # The lent chunks are the newest ones (see `#keep_lent_bytes`).
      is_lent = @lent_chunk_count > later_count
      return false if is_lent && !may_view_lent_bytes
      view = chunk + @first_chunk_offset
      @first_chunk = list_of_later_chunks ? list_of_later_chunks.shift? : nil
      @first_chunk_offset = 0
      @lent_chunk_count -= 1 if is_lent
      @may_view_lent_bytes.set(is_lent, :release)
      @buffered_bytesize -= view.size
      @unacknowledged_bytesize += view.size
      @view = view
      true
    end

    # Returns whether bytes may go straight into the view
    # (`#view_lent_bytes`): the view is empty, no chunk and no uncredited
    # byte waits before them, and the body takes data. Runs under the
    # connection's lock, in the fiber reading the body.
    # collar: none, called under a live connection's lock; request_body_spec.cr drives every state it reads
    protected def can_view_next_bytes? : Bool
      @view.empty? && @first_chunk.nil? && @unacknowledged_bytesize == 0 && accepts_data?
    end

    # Makes *payload*, non-empty bytes Mica lent and already credited, the
    # view, as `#append` and then `#take_view` would. Runs under the
    # connection's lock, in the fiber reading the body, once
    # `#can_view_next_bytes?` held.
    protected def view_lent_bytes(payload : Bytes) : Nil
      @has_received_data = true
      @may_view_lent_bytes.set(true, :release)
      @view = payload
    end

    # Returns `true` while the view may point into a read buffer Mica lent.
    protected def may_view_lent_bytes? : Bool
      @may_view_lent_bytes.get(:acquire)
    end

    # Called once the connection left the buffer the view points into to
    # the collector: nothing reads the socket into it again, so the view
    # stays valid without the right to read.
    protected def forget_lent_view : Nil
      @may_view_lent_bytes.set(false, :release)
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
