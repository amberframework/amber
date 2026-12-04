require "./connection_deadline"

module Amber
  class Server
    # The IO the HTTP/1.1 processor uses for a connection with deadlines. It
    # sets no socket timeouts: it tells the connection's `ConnectionDeadline`
    # when the first byte of a request arrives and when the response is
    # being written, and the server's `ConnectionReaper` enforces the rest.
    class ConnectionWithDeadlines < IO
      getter deadline : ConnectionDeadline

      def initialize(@io : IO, @deadline : ConnectionDeadline)
      end

      def read(slice : Bytes) : Int32
        return 0 if slice.empty?

        count = @io.read(slice)
        @deadline.note_bytes_arrived if count > 0
        count
      end

      def peek : Bytes?
        bytes = @io.peek
        @deadline.note_bytes_arrived if bytes && !bytes.empty?
        bytes
      end

      def skip(bytes_count : Int) : Nil
        return if bytes_count <= 0

        @io.skip(bytes_count)
        @deadline.note_bytes_arrived
      end

      def write(slice : Bytes) : Nil
        @deadline.writing_response { @io.write(slice) }
      end

      def flush : Nil
        @deadline.writing_response { @io.flush }
      end

      def close : Nil
        @io.close
      end

      def closed? : Bool
        @io.closed?
      end

      def remote_address : Socket::Address?
        io = @io
        io.remote_address if io.responds_to?(:remote_address)
      end

      def local_address : Socket::Address?
        io = @io
        io.local_address if io.responds_to?(:local_address)
      end
    end

    # A request body read under the request's body deadline
    # (`server.request_body_timeout_seconds`).
    class RequestBodyWithDeadline < IO
      # The body as the server read it.
      getter body : IO

      def initialize(@body : IO, @deadline : ConnectionDeadline)
      end

      def read(slice : Bytes) : Int32
        @deadline.reading_body { @body.read(slice) }
      end

      def peek : Bytes?
        @deadline.reading_body { @body.peek }
      end

      def skip(bytes_count : Int) : Nil
        @deadline.reading_body { @body.skip(bytes_count) }
      end

      def write(slice : Bytes) : NoReturn
        raise IO::Error.new("Can't write to a request body")
      end

      def close : Nil
        @body.close
      end

      def closed? : Bool
        @body.closed?
      end
    end
  end
end
