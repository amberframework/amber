module Amber::HTTP2
  class Client
    # The socket of an HTTP/1.1 connection as one request uses it: before
    # each read and each write, the socket's timeout is set to the longest
    # the request's clock still allows, so the request timeout bounds the
    # upload, the response head and the body as a whole, as it does over
    # HTTP/2. Writes take the read timeout as their bound; reads take the
    # bound of `#reading_phase`. The response head is one wait, as an HTTP/2
    # header block is: its bound is a deadline set at the first read of the
    # head, and every read of the head is cut to what is left of it, so a
    # head sent a byte at a time still ends at the bound. A wait the clock
    # no longer allows raises `TimeoutError` (the client's) at once; a read
    # or write the socket's timeout cuts short raises it too.
    class ClockedIO < IO
      # Whether any byte of the response has arrived: a request whose
      # connection failed before then may be sent again on a new one.
      getter? has_received_response_bytes = false
      # Whether a read found the end of what the server sends: it closed its
      # side of the connection, and every byte before that was read.
      getter? has_reached_the_end = false
      # Which bound each read takes: the response head timeout while the
      # head is parsed, the body read timeout once the body is read.
      property reading_phase : RequestClock::Phase = RequestClock::Phase::AwaitingResponseHead
      # When the whole response head must have arrived; set at the first
      # read of the head.
      @head_deadline : Time::Instant? = nil

      def initialize(@socket : IO, @clock : RequestClock)
      end

      def read(slice : Bytes) : Int32
        return 0 if slice.empty?
        bound_next_read
        count = @socket.read(slice)
        if count > 0
          @has_received_response_bytes = true
        else
          @has_reached_the_end = true
        end
        count
      rescue error : IO::TimeoutError
        raise @clock.timeout_error("No HTTP/1.1 response bytes arrived", @reading_phase)
      end

      # Returns the socket's buffered bytes, filling the buffer first when
      # it is empty, as `IO::Buffered#peek` does.
      def peek : Bytes?
        bound_next_read
        list_of_bytes = @socket.peek
        return nil unless list_of_bytes
        if list_of_bytes.empty?
          @has_reached_the_end = true
        else
          @has_received_response_bytes = true
        end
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
        wait = within_the_head_deadline(wait) if @reading_phase.awaiting_response_head?
        socket.read_timeout = wait if socket.responds_to?(:read_timeout=)
      end

      # Cuts *wait* to what is left of the head deadline, which the first
      # read of the head sets to the response head bound from then; raises
      # once the deadline has passed.
      private def within_the_head_deadline(wait : Time::Span) : Time::Span
        phase = RequestClock::Phase::AwaitingResponseHead
        now = Time.instant
        head_deadline = @head_deadline ||= now + @clock.timeout_for(phase)
        time_left = head_deadline - now
        raise @clock.timeout_error("No complete HTTP/1.1 response head arrived", phase) if time_left <= Time::Span.zero
        Math.min(wait, time_left)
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
