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
  # out as one DATA frame) or once it holds `WRITE_BUFFER_BYTESIZE`.
  # `close` sends what is buffered with END_STREAM, ending the server's side
  # of the stream; the client's side ends with its own END_STREAM, which a
  # read sees as the end of the stream.
  class StreamTunnel < IO
    # Buffered bytes past which a write sends them without waiting for
    # `flush`: one DATA frame at the default SETTINGS_MAX_FRAME_SIZE.
    WRITE_BUFFER_BYTESIZE = 16_384

    @write_buffer = IO::Memory.new
    # Serializes writers, so the bytes of one flush leave together.
    @write_lock = Mutex.new
    @is_closed = false

    def initialize(@stream : Stream, @request_body : RequestBody)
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
        @write_buffer.write(slice)
        send_buffered(ends_stream: false) if @write_buffer.bytesize >= WRITE_BUFFER_BYTESIZE
      end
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
        return if @stream.was_reset? || @stream.has_ended_response?
        begin
          send_buffered(ends_stream: true)
        rescue error : StreamClosedError
          Log.debug { "HTTP/2 stream #{@stream.id}: the tunnel could not end: #{error.message}" }
        end
      end
    end

    def closed? : Bool
      @is_closed
    end

    # Sends the buffered bytes on the stream, waiting for flow control. Runs
    # under the write lock.
    private def send_buffered(ends_stream : Bool) : Nil
      bytes = @write_buffer.to_slice
      return if bytes.empty? && !ends_stream
      @stream.send_response_body(bytes, ends_stream)
      @write_buffer.clear
    end
  end
end
