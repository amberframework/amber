module Amber::HTTP2
  class Client
    # The time bounds of one request: one bound for each wait, chosen by the
    # wait's `Phase`, and the request timeout, when one is set, which bounds
    # all of them together from the moment the request starts.
    #
    # The read timeout bounds the waits while the request goes out (for a
    # free connection or stream, a flow-control window, the socket taking
    # the request's bytes). The response head timeout bounds the wait for
    # the response's head (an HTTP/1.1 status line and header fields, an
    # HTTP/2 header block), and the body read timeout each read of the
    # body; each is the read timeout when the client left it unset.
    struct RequestClock
      # Which part of the request a wait belongs to, which picks its bound.
      enum Phase
        # Sending the request: bounded by the read timeout.
        SendingRequest
        # Waiting for the response's head: bounded by the response head
        # timeout.
        AwaitingResponseHead
        # Reading the response's body: bounded by the body read timeout.
        ReadingBody
      end

      getter read_timeout : Time::Span
      getter request_timeout : Time::Span?
      # Nil when the client left it unset: the read timeout applies.
      @response_head_timeout : Time::Span?
      # Nil when the client left it unset: the read timeout applies.
      @body_read_timeout : Time::Span?
      @deadline : Time::Instant?

      # *response_head_timeout* and *body_read_timeout* fall back to
      # *read_timeout* when nil.
      def initialize(@read_timeout : Time::Span, @request_timeout : Time::Span?, *,
                     @response_head_timeout : Time::Span? = nil, @body_read_timeout : Time::Span? = nil)
        request_timeout = @request_timeout
        @deadline = request_timeout ? now + request_timeout : nil
      end

      # Returns the bound of one wait in *phase*: the phase's own timeout
      # when the client set one, the read timeout otherwise.
      def timeout_for(phase : Phase) : Time::Span
        phase_timeout_set_by_the_client(phase) || @read_timeout
      end

      # Returns how long the next wait in *phase* may take: that phase's
      # bound, cut to what is left of the request timeout (zero once it has
      # passed).
      def next_wait(phase : Phase = Phase::SendingRequest) : Time::Span
        bound = timeout_for(phase)
        deadline = @deadline
        return bound unless deadline
        Math.min(bound, Math.max(deadline - now, Time::Span.zero))
      end

      # Whether the request timeout has passed.
      def expired? : Bool
        deadline = @deadline
        !deadline.nil? && now >= deadline
      end

      # Returns what is left of the request timeout, zero once it has passed,
      # or nil when none is set.
      def time_left_of_request : Time::Span?
        deadline = @deadline
        deadline ? Math.max(deadline - now, Time::Span.zero) : nil
      end

      # Returns the error for a wait for *what* in *phase* that ran out: it
      # names the request timeout once that has passed, the phase's own
      # bound otherwise.
      def timeout_error(what : String, phase : Phase = Phase::SendingRequest) : TimeoutError
        request_timeout = @request_timeout
        if request_timeout && expired?
          TimeoutError.new("#{what}: the request took longer than its request timeout of #{request_timeout}")
        else
          TimeoutError.new("#{what} within the #{bound_name(phase)} of #{timeout_for(phase)}")
        end
      end

      # The time the request timeout is measured in. A spec overrides it to
      # put a request at an exact instant.
      private def now : Time::Instant
        Time.instant
      end

      # The phase's own timeout, or nil when the read timeout applies to it.
      private def phase_timeout_set_by_the_client(phase : Phase) : Time::Span?
        case phase
        in .sending_request?        then nil
        in .awaiting_response_head? then @response_head_timeout
        in .reading_body?           then @body_read_timeout
        end
      end

      # The name of the bound a wait in *phase* ran out of, as the client's
      # settings call it.
      private def bound_name(phase : Phase) : String
        return "read timeout" unless phase_timeout_set_by_the_client(phase)
        phase.awaiting_response_head? ? "response head timeout" : "body read timeout"
      end
    end
  end
end
