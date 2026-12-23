module Amber
  class Server
    # Where the output of a response to a HEAD request writes its body: the
    # bytes are dropped, a flush reaches the connection. RFC 9110 section
    # 9.3.2 says a response to HEAD carries no content, and on a kept-alive
    # connection any byte sent after its headers would be read as the start
    # of the next response.
    #
    # The response still writes its status line and headers to the
    # connection itself, and its output still counts and buffers the body,
    # so a HEAD response gets the `Content-Length` (or
    # `Transfer-Encoding: chunked`) a GET would have reported. Only the
    # bytes after the headers, chunk framing and the last chunk included,
    # are left out.
    # :nodoc:
    class DiscardedResponseBody < IO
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
