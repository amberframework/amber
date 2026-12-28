require "http/server"
require "./connection_timeouts"

module Amber
  class Server
    # One connection's state and its current wall-clock deadline. The
    # connection's own fiber moves it between states; the server's
    # `ConnectionReaper` reads the deadline from its own fiber and, once it
    # has passed, shuts the connection's TCP socket down (shutdown(2), both
    # ways) in a fiber of its own. That ends whatever read or write the
    # connection was waiting on, over plain HTTP or TLS alike, so the
    # connection's fiber finishes, closes the socket itself, and its slot
    # comes back. The shutdown never flushes a buffer and never waits on
    # the connection, so a client that stopped reading cannot stall the
    # reaper.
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
        # Writing the response: a progress deadline, from its first write
        # and extended by the write timeout each time the client accepts
        # another `PROGRESS_BYTES`.
        WritingResponse
        # Waiting for the next request on a keep-alive connection.
        AwaitingNextRequest
        # Upgraded to a WebSocket or handed to HTTP/2: no deadline here.
        HandedOff
      end

      NO_DEADLINE = Int64::MAX

      # The bytes a client must accept to extend a response's write deadline
      # by the write timeout: a reader slower than this per write timeout is
      # closed, while a large download or a stream that keeps moving goes on.
      PROGRESS_BYTES = 64 * 1024

      getter state : State = State::ReadingHead
      getter timeouts : ConnectionTimeouts

      # The deadline as nanoseconds after *epoch*; `NO_DEADLINE` when none.
      @deadline_nanoseconds = Atomic(Int64).new(NO_DEADLINE)
      # When the connection began waiting for its next request, as
      # nanoseconds after *epoch*; `NO_DEADLINE` while it is not waiting.
      @awaiting_next_request_since_nanoseconds = Atomic(Int64).new(NO_DEADLINE)
      @expired = Atomic(Bool).new(false)
      @body_deadline : Time::Instant? = nil
      @response_write_deadline : Time::Instant? = nil
      @bytes_accepted_since_extension = 0

      # *socket_to_close* is the TCP socket under the connection (under the
      # TLS layer, for an HTTPS connection); *epoch* is the reaper's clock.
      def initialize(@socket_to_close : IO, @timeouts : ConnectionTimeouts, @epoch : Time::Instant)
        move_to(State::ReadingHead, deadline_after(@timeouts.wait_for_first_request))
      end

      # Whether the reaper closed this connection.
      def expired? : Bool
        @expired.get
      end

      # Whether the current deadline is before *now*.
      def past_deadline?(now : Time::Instant) : Bool
        @deadline_nanoseconds.get < (now - @epoch).total_nanoseconds.to_i64
      end

      # Whether the connection has waited for its next request for longer
      # than *idle_timeout* at *now*. The reaper asks while the server is
      # under pressure (`ConnectionTimeouts#keep_alive_under_pressure`).
      def idle_longer_than?(idle_timeout : Time::Span, now : Time::Instant) : Bool
        since = @awaiting_next_request_since_nanoseconds.get
        return false if since == NO_DEADLINE

        (now - @epoch).total_nanoseconds.to_i64 - since > idle_timeout.total_nanoseconds.to_i64
      end

      # Shuts the connection's socket down, once, in a fiber of its own: the
      # reaper calls it once the deadline has passed. It logs one debug line.
      def expire : Nil
        return unless mark_expired

        socket = @socket_to_close
        spawn(name: "amber connection expiry") { ConnectionDeadline.shut_down(socket) }
      end

      # Shuts the connection's socket down at once, from the connection's own
      # fiber, before it can write anything more. The reaper may have marked
      # it already, with its shutdown still waiting to run.
      private def expire_in_this_fiber : Nil
        mark_expired
        ConnectionDeadline.shut_down(@socket_to_close)
      end

      # Marks the connection expired and logs it, the first time only.
      private def mark_expired : Bool
        return false if @expired.swap(true)

        Log.debug { "Closing a connection past its deadline (#{@state})" }
        true
      end

      # Ends every read and write on *socket* without flushing it and without
      # waiting on the connection: shutdown(2) both ways on a socket, through
      # `Socket#close_read` and `#close_write`, which take only the
      # descriptor's reference lock. The connection's own fiber then fails its
      # read or write and closes the socket itself. Any other IO is closed.
      def self.shut_down(socket : IO) : Nil
        if socket.is_a?(::Socket)
          shut_down_one_way { socket.close_read }
          shut_down_one_way { socket.close_write }
        else
          socket.close
        end
      rescue IO::Error
      end

      private def self.shut_down_one_way(&) : Nil
        yield
      rescue IO::Error
        # Already shut down, closed, or reset by the peer.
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
        @bytes_accepted_since_extension = 0
        move_to(State::HandlingRequest, nil)
      end

      # Runs a read of the request body under the body's deadline. A read
      # that starts after the deadline shuts the connection down before it
      # returns, so the answer the server would write next never reaches the
      # client: it gets no answer, as when the reaper closes it.
      def reading_body(&)
        deadline = @body_deadline
        if deadline && deadline <= Time.instant
          expire_in_this_fiber
          raise HTTP::Server::ClientError.new("Request body not received within #{@timeouts.request_body}")
        end
        within(State::ReadingBody, deadline) { yield }
      end

      # Runs a write of *byte_count* bytes of the response under its progress
      # deadline: the write timeout from the response's first write, extended
      # by the write timeout each time the client has accepted another
      # `PROGRESS_BYTES`. A write made while the body is being read (the
      # `100 Continue` of `Expect: 100-continue`) stays under the body's
      # deadline and starts no response deadline. A write inside another one's
      # block is under that one's deadline already, so only its bytes count.
      def writing_response(byte_count : Int32 = 0, &)
        return yield if @state.handed_off? || @state.reading_body?

        if @state.writing_response?
          yield
          note_bytes_accepted(byte_count)
          return
        end

        if timeout = @timeouts.write
          @response_write_deadline ||= Time.instant + timeout
        end
        within(State::WritingResponse, @response_write_deadline) { yield }
        note_bytes_accepted(byte_count)
      end

      # The response is done: the connection waits for its next request.
      def await_next_request : Nil
        move_to(State::AwaitingNextRequest, deadline_after(@timeouts.wait_for_next_request))
      end

      # Upgraded or handed to HTTP/2: no deadline from this layer.
      def hand_off : Nil
        move_to(State::HandedOff, nil)
      end

      private def note_bytes_accepted(byte_count : Int32) : Nil
        timeout = @timeouts.write
        return unless timeout && byte_count > 0

        @bytes_accepted_since_extension += byte_count
        return if @bytes_accepted_since_extension < PROGRESS_BYTES

        @bytes_accepted_since_extension = 0
        extended_deadline = Time.instant + timeout
        @response_write_deadline = extended_deadline
        # Still inside another write's block: the reaper sees the extension.
        @deadline_nanoseconds.set(nanoseconds_after_epoch(extended_deadline)) if @state.writing_response?
      end

      private def within(state : State, deadline : Time::Instant?, &)
        previous_state = @state
        previous_deadline = @deadline_nanoseconds.get
        previous_awaiting_since = @awaiting_next_request_since_nanoseconds.get
        move_to(state, deadline)
        begin
          yield
        ensure
          # A handoff during the block (an upgrade) stands.
          unless @state.handed_off?
            @state = previous_state
            @deadline_nanoseconds.set(previous_deadline)
            # The last flush of a response runs after the connection began
            # waiting for its next request: the wait keeps its start.
            @awaiting_next_request_since_nanoseconds.set(previous_awaiting_since)
          end
        end
      end

      private def move_to(state : State, deadline : Time::Instant?) : Nil
        @state = state
        @awaiting_next_request_since_nanoseconds.set(state.awaiting_next_request? ? (Time.instant - @epoch).total_nanoseconds.to_i64 : NO_DEADLINE)
        @deadline_nanoseconds.set(deadline ? nanoseconds_after_epoch(deadline) : NO_DEADLINE)
      end

      private def nanoseconds_after_epoch(deadline : Time::Instant) : Int64
        (deadline - @epoch).total_nanoseconds.to_i64
      end

      private def deadline_after(timeout : Time::Span?) : Time::Instant?
        timeout.try { |span| Time.instant + span }
      end
    end
  end
end
