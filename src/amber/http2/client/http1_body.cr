module Amber::HTTP2
  class Client
    # The body of one HTTP/1.1 response as the caller reads it: stdlib's
    # body reader over the request's `ClockedIO`, so each read is bounded
    # by the request's clock, with its transport errors named as the
    # client's (`TimeoutError`, `ConnectionLostError`).
    #
    # Closing it leaves the rest of the body unread. Once the caller is
    # done, the client keeps the connection only when the body was read to
    # its end (`read_to_its_end?`); otherwise it closes it, unread.
    #
    # A read that raises closes the connection and leaves the body failed:
    # every later read raises the same error again.
    class HTTP1Body < IO
      getter? closed = false
      # The error the first failed read raised; every later read raises it.
      @read_failure : Exception? = nil

      def initialize(@session : HTTP1Session, @raw_body : IO)
      end

      def read(slice : Bytes) : Int32
        if read_failure = @read_failure
          raise read_failure
        end
        raise IO::Error.new("Closed stream") if @closed
        read_raw(slice)
      end

      def write(slice : Bytes) : NoReturn
        raise IO::Error.new("An HTTP/1.1 response body is read-only")
      end

      def close : Nil
        @closed = true
      end

      # Whether the body was read to its end, without reading any payload
      # byte the caller left: a `Content-Length` body with nothing left, or
      # a chunked body whose last chunk the caller had already reached (its
      # terminating chunk and trailer are read here, under the request's
      # clock). A body that runs to the end of the connection, one with
      # payload left, or one whose read failed (now or earlier), gives
      # false, and the connection must close.
      def read_to_its_end? : Bool
        return false if @read_failure
        raw_body = @raw_body
        return raw_body.read_remaining == 0 if raw_body.is_a?(IO::Sized)
        return false if raw_body.is_a?(::HTTP::UnknownLengthContent)
        read_raw(Bytes.new(1)) == 0
      rescue error : IO::Error # `read_raw` raises only `Client::Error`, an `IO::Error`
        Log.debug { "HTTP/1.1 client: the end of the body could not be read: #{error.message}" }
        false
      end

      # Reads the raw body. A read that raises closes the session, and the
      # error it raises is raised again on every later read: a client error
      # as it is, a transport failure as `ConnectionLostError`, and a body the
      # stdlib reader refused with `ArgumentError` (Crystal 1.22.3 refuses an
      # invalid trailer that way) as `InvalidResponseError`.
      # (`Client::Error`: inside an `IO` subclass a bare `Error` means
      # `IO::Error`.)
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
      rescue error : Client::Error
        @session.close
        raise @read_failure = error
      rescue error : IO::Error
        @session.close
        raise @read_failure = ConnectionLostError.new("The HTTP/1.1 connection failed while its response body was read: #{error.message}", cause: error)
      rescue error : ArgumentError
        @session.close
        raise @read_failure = InvalidResponseError.new("The HTTP/1.1 response body is malformed: #{error.message}", cause: error)
      end
    end
  end
end
