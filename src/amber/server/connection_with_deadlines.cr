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

      # Writes *slice* in pieces of at most `ConnectionDeadline::PROGRESS_BYTES`,
      # so each piece the client accepts counts toward extending the
      # response's progress deadline, however large the slice.
      def write(slice : Bytes) : Nil
        offset = 0
        while offset < slice.size
          piece = slice[offset, Math.min(ConnectionDeadline::PROGRESS_BYTES, slice.size - offset)]
          @deadline.writing_response(piece.size) { @io.write(piece) }
          offset += piece.size
        end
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
    #
    # A read that raises leaves the body failed: every later read, peek or
    # skip raises the same error again, and the connection closes after the
    # response (`#read_failed?`).
    class RequestBodyWithDeadline < IO
      # The body as the server read it.
      getter body : IO

      # The error the first failed read raised; every later read raises it.
      @read_failure : Exception? = nil

      def initialize(@body : IO, @deadline : ConnectionDeadline)
      end

      # Whether a read of the body has raised.
      def read_failed? : Bool
        !@read_failure.nil?
      end

      def read(slice : Bytes) : Int32
        keeping_read_failure do
          count = failing_quietly_once_expired { @deadline.reading_body { @body.read(slice) } }
          refuse_end_of_body_once_expired if count == 0 && !slice.empty?
          count
        end
      end

      def peek : Bytes?
        keeping_read_failure do
          bytes = failing_quietly_once_expired { @deadline.reading_body { @body.peek } }
          refuse_end_of_body_once_expired if bytes.nil? || bytes.empty?
          bytes
        end
      end

      def skip(bytes_count : Int) : Nil
        keeping_read_failure { failing_quietly_once_expired { @deadline.reading_body { @body.skip(bytes_count) } } }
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

      # Raises the error of an earlier failed read, if any; otherwise runs
      # the read and, when it raises, keeps the error for the reads after it.
      private def keeping_read_failure(&)
        if read_failure = @read_failure
          raise read_failure
        end
        begin
          yield
        rescue error
          @read_failure = error
          raise error
        end
      end

      # A read that fails because the deadline shut the connection down
      # raises `HTTP::Server::ClientError`, which stdlib's request loop ends
      # quietly, instead of an `IO::Error` it would log as an error and answer
      # with a 500 nobody receives.
      private def failing_quietly_once_expired(&)
        yield
      rescue error : IO::Error
        raise error unless @deadline.expired?
        raise HTTP::Server::ClientError.new("Request body not received before the connection's deadline", cause: error)
      end

      # Once the deadline has shut the connection down, a plain socket's read
      # returns 0 bytes, which would end the body early with no error, and the
      # app would take the bytes it got for the whole body. An end of the body
      # seen after expiry raises `HTTP::Server::ClientError` instead, so the
      # app never acts on a truncated body. (A skip that ends early already
      # raises `IO::EOFError`, an `IO::Error`.)
      private def refuse_end_of_body_once_expired : Nil
        return unless @deadline.expired?

        raise HTTP::Server::ClientError.new("Request body cut short at the connection's deadline")
      end
    end
  end
end
