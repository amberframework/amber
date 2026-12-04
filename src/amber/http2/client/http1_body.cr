module Amber::HTTP2
  class Client
    # The body of one HTTP/1.1 response as the caller reads it: stdlib's
    # body reader over the request's `ClockedIO`, so each read is bounded
    # by the request's clock, with its transport errors named as the
    # client's (`TimeoutError`, `ConnectionLostError`).
    #
    # Closing it leaves the rest of the body unread. Once the caller is
    # done, `drain_rest` reads a small rest so the connection can serve the
    # next request; a larger or unknown rest makes the client close the
    # connection instead.
    class HTTP1Body < IO
      getter? closed = false

      def initialize(@session : HTTP1Session, @raw_body : IO)
      end

      def read(slice : Bytes) : Int32
        raise IO::Error.new("Closed stream") if @closed
        read_raw(slice)
      end

      def write(slice : Bytes) : NoReturn
        raise IO::Error.new("An HTTP/1.1 response body is read-only")
      end

      def close : Nil
        @closed = true
      end

      # Reads the rest of the body, under the request's clock, when it is
      # at most *max_bytesize* bytes: a known rest (`Content-Length`) no
      # larger, or a chunked body that ends within it. Returns whether the
      # body was read to its end; false leaves it unread (too large, of
      # unknown length, or a read failed), and the connection must close.
      def drain_rest(max_bytesize : Int32) : Bool
        raw_body = @raw_body
        return false if raw_body.is_a?(IO::Sized) && raw_body.read_remaining > max_bytesize
        return false if raw_body.is_a?(::HTTP::UnknownLengthContent)
        buffer = Bytes.new(Math.min(max_bytesize, 16_384))
        drained_bytesize = 0
        loop do
          count = read_raw(buffer)
          return true if count == 0
          drained_bytesize += count
          return false if drained_bytesize > max_bytesize
        end
      rescue error : IO::Error
        Log.debug { "HTTP/1.1 client: the rest of the body could not be read: #{error.message}" }
        false
      end

      private def read_raw(slice : Bytes) : Int32
        return 0 if slice.empty?
        raw_body = @raw_body
        count = raw_body.read(slice)
        # Stdlib's fixed-length reader ends quietly at the end of input; a
        # body shorter than its Content-Length was cut off.
        if count == 0 && raw_body.is_a?(IO::Sized) && raw_body.read_remaining > 0
          @session.close
          raise ConnectionLostError.new("The HTTP/1.1 connection ended #{raw_body.read_remaining} bytes before the end of the response body")
        end
        # A body that runs to the end of input (no length, not chunked)
        # looks complete when `Client#close` shut the connection down; it
        # was cut off.
        if count == 0 && !@session.usable?
          raise ConnectionLostError.new("The HTTP/1.1 client was closed while the response body was read")
        end
        count
      rescue error : IO::Error
        @session.close
        # `Client::Error`: inside an `IO` subclass a bare `Error` means `IO::Error`.
        raise error if error.is_a?(Client::Error)
        raise ConnectionLostError.new("The HTTP/1.1 connection failed while its response body was read: #{error.message}", cause: error)
      end
    end
  end
end
