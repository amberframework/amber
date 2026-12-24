module Amber::HTTP2
  # The byte stream an extended CONNECT request (RFC 8441) opens once its
  # handler answers 2xx and calls `response.upgrade`: what the client sends
  # in DATA frames is read here, and what is written goes back to it in DATA
  # frames on the same stream. A WebSocket over HTTP/2 runs its RFC 6455
  # frames through it, as it runs them through the socket of an HTTP/1.1
  # upgrade.
  #
  # Both directions keep HTTP/2 flow control: a read credits the client's
  # window as the request body does, and a write waits while the client's
  # window or the connection's outbound queue is full. Writes gather in a
  # buffer that leaves at `flush` (a WebSocket frame's header and payload go
  # out as one DATA frame) or once it holds `WRITE_BUFFER_BYTESIZE`; a
  # whole message given to `write_message` goes to the socket without the
  # buffer when nothing holds it back. The
  # buffer is borrowed from `BufferPool` at the first write after a flush
  # and given back once its bytes left, so a tunnel between messages holds
  # none.
  # `close` sends what is buffered with END_STREAM, ending the server's side
  # of the stream; the client's side ends with its own END_STREAM, which a
  # read sees as the end of the stream.
  #
  # A write that waits for flow control gives up after *write_timeout* with
  # no byte leaving: the stream is reset and the write raises
  # `StreamClosedError`, so a client that never opens its stream window
  # holds no writer (a broadcast's fiber, a heartbeat) for longer.
  #
  # When the server drains the connection, the block given to `on_drain`
  # runs, so the protocol on the stream can end it at once (a WebSocket
  # sends close 1001, Going Away) instead of at the drain timeout.
  class StreamTunnel < IO
    # Buffered bytes past which a write sends them without waiting for
    # `flush`: one DATA frame at the default SETTINGS_MAX_FRAME_SIZE.
    WRITE_BUFFER_BYTESIZE = 16_384

    # The longest message head sent straight to the socket: a WebSocket frame
    # header with a 64-bit length and a masking key.
    MOST_MESSAGE_HEAD_BYTESIZE = 14

    # The most bytes a message sent on credit writes before its payload: the
    # DATA frame's header (9) and the message's head.
    private MOST_FRAME_HEAD_BYTESIZE = 23

    # The borrowed buffer and how many of its bytes wait for `flush`;
    # empty between messages.
    @write_buffer = Bytes.empty
    @buffered_bytesize = 0
    # Serializes writers, so the bytes of one flush leave together.
    @write_lock = Mutex.new
    # Set while `#send_buffered` hands buffered bytes to the connection,
    # which may wait for flow control between parts of them; a direct send
    # (`ServeConnection#send_frame_directly`) reads it under the
    # connection's lock and leaves the socket to them meanwhile. Set and
    # cleared under the write lock.
    @is_sending_buffered_bytes = Atomic(Bool).new(false)
    @is_closed = false
    @drain_lock = Mutex.new
    @has_drain_started = false
    @drain_handler : Proc(Nil)? = nil

    # The stream's id, kept here so a message sent on credit leaves the
    # stream's object alone.
    @stream_id : Int32

    def initialize(@stream : Stream, @request_body : RequestBody, @write_right : SocketWriteRight, @write_timeout : Time::Span)
      @stream_id = @stream.id
    end

    # Sets the block that runs, in its own fiber, once the server starts
    # draining the connection; at once when the drain started first. It runs
    # at most once.
    def on_drain(&drain_handler : ->) : Nil
      has_drain_started = @drain_lock.synchronize do
        @drain_handler = drain_handler
        @has_drain_started
      end
      run_drain_handler(drain_handler) if has_drain_started
    end

    # Called by the connection once, when it starts draining.
    protected def notify_drain : Nil
      drain_handler = @drain_lock.synchronize do
        @has_drain_started = true
        @drain_handler
      end
      run_drain_handler(drain_handler) if drain_handler
    end

    private def run_drain_handler(drain_handler : ->) : Nil
      stream_id = @stream.id
      spawn(name: "amber.http2.tunnel_drain") do
        drain_handler.call
      rescue error : IO::Error
        Log.debug { "HTTP/2 stream #{stream_id}: the tunnel could not be told of the drain: #{error.message}" }
      end
    end

    # Reads what the client sent; returns 0 once the client ended its side.
    # Raises `StreamClosedError` once the stream was reset or the
    # connection closed.
    def read(slice : Bytes) : Int32
      @request_body.read(slice)
    end

    def write(slice : Bytes) : Nil
      return if slice.empty?
      @write_lock.synchronize do
        raise IO::Error.new("Closed stream") if @is_closed
        hold(slice)
        send_buffered(ends_stream: false) if @buffered_bytesize >= WRITE_BUFFER_BYTESIZE
      end
    end

    # Writes one whole message, *head* then *payload* (a WebSocket frame's
    # header and payload), and flushes it, as `write(head)`,
    # `write(payload)` and `flush` would.
    #
    # With nothing buffered, a message that fits the send credit the last
    # direct send left is written without the connection's lock
    # (`#send_on_credit`). Otherwise the connection writes the message to the
    # socket as one DATA frame straight from *head* and *payload* when
    # flow control, the outbound queue and the right to write allow (see
    # `ServeConnection#send_frame_directly`); the payload is not copied
    # into the tunnel's buffer or the connection's queue, and the write
    # lock is not taken: the connection's lock orders the message against
    # every other sender, and a direct send waits out a buffered send under
    # way (`@is_sending_buffered_bytes`). Bytes still in the buffer have not
    # reached the connection, so a message sent past them by another fiber
    # leaves whole, before them; the fiber that buffered them sees them
    # here and queues its message after them. Otherwise the message is
    # buffered after what is already buffered and sent the usual way, under
    # one take of the write lock, waiting for flow control, so the bytes of
    # the stream keep their order.
    def write_message(head : Bytes, payload : Bytes) : Nil
      if @buffered_bytesize == 0 && !@is_closed
        return if send_on_credit(head, payload) || @stream.send_frame_directly(head, payload)
      end
      @write_lock.synchronize do
        raise IO::Error.new("Closed stream") if @is_closed
        hold(head)
        hold(payload)
        send_buffered(ends_stream: false)
      end
    end

    # Writes *head* and *payload* to the socket as one DATA frame on the send
    # credit lent to this stream, touching only this tunnel, the right to
    # write and the socket. Returns `false`, having sent nothing, when the
    # credit does not cover them or the right is not free: the caller then
    # goes through the connection, and never waits here for another fiber's
    # write.
    #
    # A buffered send takes the credit back as it reaches the connection,
    # and none is lent until it is done, so no message lands inside it. A
    # write that fails closes the connection and raises, as every direct
    # send does (`ServeConnection#send_frame_directly`).
    private def send_on_credit(head : Bytes, payload : Bytes) : Bool
      return false if head.size > MOST_MESSAGE_HEAD_BYTESIZE
      # At most `MOST_MESSAGE_HEAD_BYTESIZE` past `Int32::MAX`: no overflow.
      data_bytesize = head.size.to_u32 + payload.size.to_u32
      return false unless @write_right.take_on_credit(@stream_id, data_bytesize)
      # This fiber holds the right: nothing may raise before the write.
      frame_head = uninitialized UInt8[MOST_FRAME_HEAD_BYTESIZE]
      frame_head_bytes = frame_head.to_slice
      # The length (24 bits) and the type (0 for DATA), no flags, the stream.
      IO::ByteFormat::BigEndian.encode(data_bytesize << 8, frame_head_bytes[0, 4])
      frame_head_bytes[4] = 0_u8
      IO::ByteFormat::BigEndian.encode(@stream_id, frame_head_bytes[5, 4])
      (frame_head_bytes + ::Mica::HTTP2::FRAME_HEADER_SIZE).copy_from(head)
      begin
        @write_right.write(frame_head_bytes[0, ::Mica::HTTP2::FRAME_HEADER_SIZE + head.size], payload)
      rescue error
        @stream.close_connection_after_failed_write(error)
        raise error
      end
      @stream.write_queued_frames if @write_right.give_up
      true
    end

    def flush : Nil
      @write_lock.synchronize do
        send_buffered(ends_stream: false) unless @is_closed
      end
    end

    # Sends what is buffered and ends the server's side of the stream
    # (END_STREAM). A stream the client reset, or whose connection closed,
    # has nothing left to end.
    def close : Nil
      @write_lock.synchronize do
        return if @is_closed
        @is_closed = true
        begin
          return if @stream.was_reset? || @stream.has_ended_response?
          begin
            send_buffered(ends_stream: true)
          rescue error : StreamClosedError
            Log.debug { "HTTP/2 stream #{@stream.id}: the tunnel could not end: #{error.message}" }
          end
        ensure
          # Closed, so nothing sends what is still buffered (a send that
          # failed left it there): the buffer goes back to the pool.
          @buffered_bytesize = 0
          give_back_write_buffer
        end
      end
    end

    def closed? : Bool
      @is_closed
    end

    # Returns `true` while buffered bytes are being handed to the
    # connection (see `@is_sending_buffered_bytes`). Read under the
    # connection's lock.
    protected def sends_buffered_bytes? : Bool
      @is_sending_buffered_bytes.get(:acquire)
    end

    # Sends the buffered bytes on the stream, waiting for flow control. Runs
    # under the write lock.
    private def send_buffered(ends_stream : Bool) : Nil
      bytes = @write_buffer[0, @buffered_bytesize]
      return if bytes.empty? && !ends_stream
      # The core copies the bytes into its outbound queue before this
      # returns, so the buffer can go back at once. Set before the
      # connection's lock is taken, so a direct send that takes it later
      # sees it.
      @is_sending_buffered_bytes.set(true, :release)
      begin
        @stream.send_response_body(bytes, ends_stream, @write_timeout)
      ensure
        @is_sending_buffered_bytes.set(false, :release)
      end
      @buffered_bytesize = 0
      give_back_write_buffer
    end

    # Copies *slice* after the buffered bytes, first borrowing a buffer large
    # enough for both. Runs under the write lock.
    private def hold(slice : Bytes) : Nil
      needed = @buffered_bytesize + slice.size
      if needed > @write_buffer.size
        grown = BufferPool::INSTANCE.take(needed)
        grown.to_unsafe.copy_from(@write_buffer.to_unsafe, @buffered_bytesize)
        give_back_write_buffer
        @write_buffer = grown
      end
      (@write_buffer + @buffered_bytesize).copy_from(slice)
      @buffered_bytesize = needed
    end

    private def give_back_write_buffer : Nil
      return if @write_buffer.empty?
      BufferPool::INSTANCE.give_back(@write_buffer)
      @write_buffer = Bytes.empty
    end
  end
end
