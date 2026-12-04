require "./connection_timeouts"

module Amber
  class Server
    # The IO an HTTP/1.1 connection is read through when it has read
    # timeouts (`ConnectionTimeouts`). Before each read it sets the socket's
    # read timeout to what the connection's phase allows, so the client
    # cannot stretch a request head by sending it a byte at a time: the head
    # has one deadline, and each read waits at most the time left before it.
    #
    # `RequestProcessorWithDeadlines` moves it between phases as requests
    # are handled; writes, flushes and addresses go straight to the socket.
    class ConnectionWithDeadlines < IO
      enum Phase
        # Reading a request head, under one deadline for the whole head.
        ReadingHead
        # The app is handling a request: each read of its body waits at most
        # the request head timeout.
        HandlingRequest
        # Waiting for the first byte of the next request, at most the
        # keep-alive timeout.
        AwaitingNextRequest
        # Upgraded to another protocol (a WebSocket): no read timeout.
        Upgraded
      end

      getter phase : Phase = Phase::ReadingHead

      @head_deadline : Time::Instant? = nil

      def initialize(@io : IO, @timeouts : ConnectionTimeouts)
        start_head_deadline
      end

      def read(slice : Bytes) : Int32
        return 0 if slice.empty?

        apply_read_timeout
        count = @io.read(slice)
        note_bytes_arrived if count > 0
        count
      end

      def peek : Bytes?
        apply_read_timeout
        bytes = @io.peek
        note_bytes_arrived if bytes && !bytes.empty?
        bytes
      end

      def skip(bytes_count : Int) : Nil
        return if bytes_count <= 0

        apply_read_timeout
        @io.skip(bytes_count)
        note_bytes_arrived
      end

      def write(slice : Bytes) : Nil
        @io.write(slice)
      end

      def flush : Nil
        @io.flush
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

      # The request head has been read and the app handles the request.
      def start_handling_request : Nil
        @phase = Phase::HandlingRequest
        @head_deadline = nil
      end

      # The response is done; the next read waits for the next request.
      def await_next_request : Nil
        @phase = Phase::AwaitingNextRequest
        @head_deadline = nil
      end

      # The connection was upgraded: reads have no timeout from now on.
      def stop_read_timeouts : Nil
        @phase = Phase::Upgraded
        @head_deadline = nil
        apply_socket_read_timeout(nil)
      end

      private def start_head_deadline : Nil
        @phase = Phase::ReadingHead
        @head_deadline = @timeouts.request_head.try { |timeout| Time.instant + timeout }
      end

      # The first byte of the next request starts its head's deadline.
      private def note_bytes_arrived : Nil
        start_head_deadline if @phase.awaiting_next_request?
      end

      private def apply_read_timeout : Nil
        timeout = case @phase
                  in .reading_head?          then time_left_for_head
                  in .handling_request?      then @timeouts.request_head
                  in .awaiting_next_request? then @timeouts.wait_for_next_request
                  in .upgraded?              then nil
                  end
        apply_socket_read_timeout(timeout)
      end

      # Raises `IO::TimeoutError` once the head's deadline has passed.
      private def time_left_for_head : Time::Span?
        deadline = @head_deadline
        return nil unless deadline

        time_left = deadline - Time.instant
        raise IO::TimeoutError.new("Request head not received within #{@timeouts.request_head}") unless time_left.positive?
        time_left
      end

      private def apply_socket_read_timeout(timeout : Time::Span?) : Nil
        io = @io
        io.read_timeout = timeout if io.responds_to?(:read_timeout=)
      end
    end
  end
end
