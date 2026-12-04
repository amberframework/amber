module Amber::HTTP2
  class Client
    # The time bounds of one request: the read timeout, which bounds each
    # wait (for a free stream, a flow-control window, the response's header
    # block, each body read), and the request timeout, when one is set,
    # which bounds all of them together from the moment the request starts.
    struct RequestClock
      getter read_timeout : Time::Span
      getter request_timeout : Time::Span?
      @deadline : Time::Instant?

      def initialize(@read_timeout : Time::Span, @request_timeout : Time::Span?)
        request_timeout = @request_timeout
        @deadline = request_timeout ? Time.instant + request_timeout : nil
      end

      # Returns how long the next wait may take: the read timeout, cut to
      # what is left of the request timeout (zero once it has passed).
      def next_wait : Time::Span
        deadline = @deadline
        return @read_timeout unless deadline
        Math.min(@read_timeout, Math.max(deadline - Time.instant, Time::Span.zero))
      end

      # Whether the request timeout has passed.
      def expired? : Bool
        deadline = @deadline
        !deadline.nil? && Time.instant >= deadline
      end

      # Returns the error for a wait for *what* that ran out: it names the
      # request timeout once that has passed, the read timeout otherwise.
      def timeout_error(what : String) : TimeoutError
        request_timeout = @request_timeout
        if request_timeout && expired?
          TimeoutError.new("#{what}: the request took longer than its request timeout of #{request_timeout}")
        else
          TimeoutError.new("#{what} within the read timeout of #{@read_timeout}")
        end
      end
    end
  end
end
