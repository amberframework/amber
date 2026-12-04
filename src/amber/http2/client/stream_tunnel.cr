module Amber::HTTP2
  class Client
    # The client's end of an extended CONNECT stream (RFC 8441) the server
    # accepted: a read takes what the server sent in DATA frames, a write
    # sends DATA frames on the same stream. A `WebSocketSession` runs its
    # RFC 6455 frames through it.
    #
    # Both directions keep HTTP/2 flow control: a read credits the server's
    # window as it consumes bytes, and a write waits while the stream's or
    # the connection's window is spent, each wait bounded by the read
    # timeout. Writes gather in a buffer that leaves at `flush` (one
    # WebSocket frame, one DATA frame) or once it holds
    # `WRITE_BUFFER_BYTESIZE`.
    #
    # A read waits for the server without a deadline, since a WebSocket may
    # stay quiet for as long as both sides like; a server that is gone is
    # found by the connection's PING check (`ping_timeout`), which fails the
    # read. `close` ends the client's side (END_STREAM); once the server has
    # ended its side too, the stream is released. `abort` resets it.
    class StreamTunnel < IO
      # Buffered bytes past which a write sends them without waiting for
      # `flush`.
      WRITE_BUFFER_BYTESIZE = 16_384

      # How long one wait of a read lasts before it checks the stream again.
      READ_RECHECK_PERIOD = 30.seconds

      getter stream_id : Int32

      @write_buffer = IO::Memory.new
      # Serializes writers, so the bytes of one flush leave together.
      @write_lock = Mutex.new
      @is_closed = false
      @has_read_end = Atomic(Bool).new(false)

      def initialize(@connection : Connection, @stream : Stream, @write_timeout : Time::Span)
        @stream_id = @stream.id
      end

      # Reads what the server sent; returns 0 once the server ended its side
      # of the stream. Raises `StreamResetError` or `ConnectionLostError`
      # when the stream or the connection failed first.
      def read(slice : Bytes) : Int32
        return 0 if slice.empty? || @has_read_end.get
        loop do
          count = begin
            @connection.read_body(@stream, slice)
          rescue error : Client::Error
            mark_read_end
            raise error
          end
          if count
            mark_read_end if count == 0
            return count
          end
          @stream.wait_for_wakeup(READ_RECHECK_PERIOD)
        end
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

      # Sends what is buffered and ends the client's side of the stream
      # (END_STREAM). The stream is released once the server's side has
      # ended as well.
      def close : Nil
        @write_lock.synchronize do
          return if @is_closed
          @is_closed = true
          begin
            send_buffered(ends_stream: true)
          rescue error : Client::Error
            Log.debug { "HTTP/2 client stream #{@stream_id}: the tunnel could not end: #{error.message}" }
            @connection.release(@stream)
          end
        end
        @connection.release(@stream) if @has_read_end.get
      end

      def closed? : Bool
        @is_closed
      end

      # Resets the stream with CANCEL at once; later reads and writes fail.
      def abort : Nil
        @write_lock.synchronize { @is_closed = true }
        @has_read_end.set(true)
        @connection.release(@stream)
      end

      private def mark_read_end : Nil
        @has_read_end.set(true)
        @connection.release(@stream) if @write_lock.synchronize { @is_closed }
      end

      # Sends the buffered bytes, waiting for flow control. Runs under the
      # write lock.
      private def send_buffered(ends_stream : Bool) : Nil
        bytes = @write_buffer.to_slice
        return if bytes.empty? && !ends_stream
        clock = RequestClock.new(@write_timeout, nil)
        unless @connection.send_data(@stream, bytes, ends_stream, clock)
          raise ConnectionLostError.new("The server ended HTTP/2 stream #{@stream_id}; nothing more can be sent")
        end
        @write_buffer.clear
      end
    end
  end
end
