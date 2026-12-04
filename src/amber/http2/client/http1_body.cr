module Amber::HTTP2
  class Client
    # The body of one HTTP/1.1 response as the caller reads it: stdlib's
    # body reader, with each read bounded by the request's clock and its
    # transport errors named as the client's (`TimeoutError`,
    # `ConnectionLostError`). Closing it leaves the rest of the body to the
    # connection, which skips it before the next request.
    class HTTP1Body < IO
      getter? closed = false

      def initialize(@session : HTTP1Session, @raw_body : IO, @clock : RequestClock)
      end

      def read(slice : Bytes) : Int32
        raise IO::Error.new("Closed stream") if @closed
        return 0 if slice.empty?
        wait = @clock.next_wait
        raise @clock.timeout_error("No HTTP/1.1 response bytes arrived") if wait <= Time::Span.zero
        @session.read_timeout = wait
        begin
          @raw_body.read(slice)
        rescue error : IO::TimeoutError
          @session.close
          raise @clock.timeout_error("No HTTP/1.1 response bytes arrived")
        rescue error : IO::Error
          # `Client::Error`: inside an `IO` subclass a bare `Error` means `IO::Error`.
          raise error if error.is_a?(Client::Error)
          @session.close
          raise ConnectionLostError.new("The HTTP/1.1 connection failed while its response body was read: #{error.message}", cause: error)
        end
      end

      def write(slice : Bytes) : NoReturn
        raise IO::Error.new("An HTTP/1.1 response body is read-only")
      end

      def close : Nil
        @closed = true
      end
    end
  end
end
