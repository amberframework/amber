module Amber
  class Server
    # Drops the body and chunk framing for HEAD, 1xx, 204 and 304 responses.
    # A flush still reaches the connection.
    #
    # The response still writes its status line and headers to the
    # connection itself, and its output still counts and buffers the body,
    # so a HEAD response gets the `Content-Length` (or
    # `Transfer-Encoding: chunked`) a GET would have reported. Only the
    # bytes after the headers, chunk framing and the last chunk included,
    # are left out.
    # :nodoc:
    class DiscardedResponseBody < IO
      # The connection to resume writing to after an interim response.
      getter connection : IO

      def initialize(@connection : IO)
      end

      # collar: none, never called by the server (a response is only written); a read is refused like stdlib's output's
      def read(slice : Bytes) : NoReturn
        raise IO::Error.new("Can't read from a response body")
      end

      def write(slice : Bytes) : Nil
      end

      def flush : Nil
        @connection.flush
      end

      def closed? : Bool
        @connection.closed?
      end
    end
  end
end
