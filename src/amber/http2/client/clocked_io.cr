module Amber::HTTP2
  class Client
    # The socket of an HTTP/1.1 connection as one request uses it: before
    # each read and each write, the socket's timeout is set to the longest
    # the request's clock still allows, so the request timeout bounds the
    # upload, the response head and the body as a whole, as it does over
    # HTTP/2. Writes take the read timeout as their bound; reads take the
    # bound of `#reading_phase`. A wait the clock no longer allows raises
    # `TimeoutError` (the client's) at once; a read or write the socket's
    # timeout cuts short raises it too.
    class ClockedIO < IO
      # Whether any byte of the response has arrived: a request whose
      # connection failed before then may be sent again on a new one.
      getter? has_received_response_bytes = false
      # Which bound each read takes: the response head timeout while the
      # head is parsed, the body read timeout once the body is read.
      property reading_phase : RequestClock::Phase = RequestClock::Phase::AwaitingResponseHead

      def initialize(@socket : IO, @clock : RequestClock)
      end

      def read(slice : Bytes) : Int32
        return 0 if slice.empty?
        bound_next_read
        count = @socket.read(slice)
        @has_received_response_bytes = true if count > 0
        count
      rescue error : IO::TimeoutError
        raise @clock.timeout_error("No HTTP/1.1 response bytes arrived", @reading_phase)
      end

      # Returns the socket's buffered bytes, filling the buffer first when
      # it is empty, as `IO::Buffered#peek` does.
      def peek : Bytes?
        bound_next_read
        list_of_bytes = @socket.peek
        @has_received_response_bytes = true if list_of_bytes && !list_of_bytes.empty?
        list_of_bytes
      rescue error : IO::TimeoutError
        raise @clock.timeout_error("No HTTP/1.1 response bytes arrived", @reading_phase)
      end

      def skip(bytes_count : Int) : Nil
        bound_next_read
        @socket.skip(bytes_count)
      rescue error : IO::TimeoutError
        raise @clock.timeout_error("No HTTP/1.1 response bytes arrived", @reading_phase)
      end

      def write(slice : Bytes) : Nil
        return if slice.empty?
        socket = @socket
        wait = next_wait("The HTTP/1.1 request could not be sent")
        socket.write_timeout = wait if socket.responds_to?(:write_timeout=)
        socket.write(slice)
      rescue error : IO::TimeoutError
        raise @clock.timeout_error("The HTTP/1.1 request could not be sent")
      end

      def flush : self
        socket = @socket
        wait = next_wait("The HTTP/1.1 request could not be sent")
        socket.write_timeout = wait if socket.responds_to?(:write_timeout=)
        socket.flush
        self
      rescue error : IO::TimeoutError
        raise @clock.timeout_error("The HTTP/1.1 request could not be sent")
      end

      private def bound_next_read : Nil
        socket = @socket
        wait = next_wait("No HTTP/1.1 response bytes arrived", @reading_phase)
        socket.read_timeout = wait if socket.responds_to?(:read_timeout=)
      end

      # The clock's next wait in *phase*; raises once it has run out.
      private def next_wait(what : String, phase : RequestClock::Phase = RequestClock::Phase::SendingRequest) : Time::Span
        wait = @clock.next_wait(phase)
        raise @clock.timeout_error(what, phase) if wait <= Time::Span.zero
        wait
      end
    end
  end
end
