require "./connection_timeouts"

module Amber
  class Server
    # One connection's state and its current wall-clock deadline. The
    # connection's own fiber moves it between states; the server's
    # `ConnectionReaper` reads the deadline from its own fiber and, once it
    # has passed, closes the connection's TCP socket. That ends whatever
    # read or write the connection was waiting on, over plain HTTP or TLS
    # alike, so the connection's fiber finishes and its slot comes back.
    #
    # The deadline does not depend on the IO underneath: a client that sends
    # one byte at a time, inside a TLS record or not, cannot move it.
    class ConnectionDeadline
      enum State
        # Reading a request head: deadline from the start of the connection
        # for the first request, from the first byte of each later one.
        ReadingHead
        # Reading the request body: deadline from the end of the head.
        ReadingBody
        # The app is working on the request: no deadline.
        HandlingRequest
        # Writing the response: deadline from its first write.
        WritingResponse
        # Waiting for the next request on a keep-alive connection.
        AwaitingNextRequest
        # Upgraded to a WebSocket or handed to HTTP/2: no deadline here.
        HandedOff
      end

      NO_DEADLINE = Int64::MAX

      getter state : State = State::ReadingHead
      getter timeouts : ConnectionTimeouts

      # The deadline as nanoseconds after *epoch*; `NO_DEADLINE` when none.
      @deadline_nanoseconds = Atomic(Int64).new(NO_DEADLINE)
      @expired = Atomic(Bool).new(false)
      @body_deadline : Time::Instant? = nil
      @response_write_deadline : Time::Instant? = nil

      # *socket_to_close* is the TCP socket under the connection (under the
      # TLS layer, for an HTTPS connection); *epoch* is the reaper's clock.
      def initialize(@socket_to_close : IO, @timeouts : ConnectionTimeouts, @epoch : Time::Instant)
        start_reading_head
      end

      # Whether the reaper closed this connection.
      def expired? : Bool
        @expired.get
      end

      # Whether the current deadline is before *now*.
      def past_deadline?(now : Time::Instant) : Bool
        @deadline_nanoseconds.get < (now - @epoch).total_nanoseconds.to_i64
      end

      # Closes the connection's socket: the reaper calls it once the
      # deadline has passed.
      def expire : Nil
        return if @expired.swap(true)

        @socket_to_close.close
      rescue IO::Error
      end

      def start_reading_head : Nil
        move_to(State::ReadingHead, deadline_after(@timeouts.request_head))
      end

      # The first byte of the next request starts its head's deadline.
      def note_bytes_arrived : Nil
        start_reading_head if @state.awaiting_next_request?
      end

      # The head has been read: the body's deadline starts, and the app
      # works on the request with no deadline of its own.
      def start_handling_request : Nil
        @body_deadline = @timeouts.request_body.try { |timeout| Time.instant + timeout }
        @response_write_deadline = nil
        move_to(State::HandlingRequest, nil)
      end

      # Runs a read of the request body under the body's deadline. A read
      # that starts after the deadline closes the connection, as the reaper
      # would, so the client gets no answer either way.
      def reading_body(&)
        deadline = @body_deadline
        if deadline && deadline <= Time.instant
          expire
          raise IO::TimeoutError.new("Request body not received within #{@timeouts.request_body}")
        end
        within(State::ReadingBody, deadline) { yield }
      end

      # Runs a write of the response under the response's deadline, which
      # starts at its first write.
      def writing_response(&)
        return yield if @state.handed_off?

        if timeout = @timeouts.write
          @response_write_deadline ||= Time.instant + timeout
        end
        within(State::WritingResponse, @response_write_deadline) { yield }
      end

      # The response is done: the connection waits for its next request.
      def await_next_request : Nil
        move_to(State::AwaitingNextRequest, deadline_after(@timeouts.wait_for_next_request))
      end

      # Upgraded or handed to HTTP/2: no deadline from this layer.
      def hand_off : Nil
        move_to(State::HandedOff, nil)
      end

      private def within(state : State, deadline : Time::Instant?, &)
        previous_state = @state
        previous_deadline = @deadline_nanoseconds.get
        move_to(state, deadline)
        begin
          yield
        ensure
          # A handoff during the block (an upgrade) stands.
          unless @state.handed_off?
            @state = previous_state
            @deadline_nanoseconds.set(previous_deadline)
          end
        end
      end

      private def move_to(state : State, deadline : Time::Instant?) : Nil
        @state = state
        @deadline_nanoseconds.set(deadline ? (deadline - @epoch).total_nanoseconds.to_i64 : NO_DEADLINE)
      end

      private def deadline_after(timeout : Time::Span?) : Time::Instant?
        timeout.try { |span| Time.instant + span }
      end
    end
  end
end
