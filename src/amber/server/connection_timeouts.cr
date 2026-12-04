module Amber
  class Server
    # How long an HTTP/1.1 connection may wait on its client.
    #
    # - *request_head* (`server.request_head_timeout_seconds`) is a deadline
    #   for a whole request head: from the start of the connection for the
    #   first request, and from the first byte of each later request. A
    #   client that sends nothing, or sends its head a byte at a time, is
    #   closed when the deadline passes. While the app handles a request,
    #   each read of the request body must return within it.
    # - *keep_alive* (`server.keep_alive_timeout_seconds`) bounds only the
    #   wait for the first byte of the next request on a keep-alive
    #   connection. Without it, that wait uses *request_head*.
    # - *write* (`server.write_timeout_seconds`) bounds each write, so a
    #   client that stops reading a response gives its connection back.
    #
    # An upgraded connection (a WebSocket) has no read timeout from then on;
    # its own ping and close rules apply. HTTP/2 connections run under
    # `server.http2`'s own timeouts instead. TLS handshakes are bounded
    # separately (Beryl, 10 seconds).
    record ConnectionTimeouts, keep_alive : Time::Span? = nil, request_head : Time::Span? = nil, write : Time::Span? = nil do
      # Builds the timeouts from settings in whole seconds, where 0 means none.
      def self.from_seconds(keep_alive_seconds : Int32, request_head_seconds : Int32, write_seconds : Int32 = 0) : self
        new(
          keep_alive: span_or_none(keep_alive_seconds),
          request_head: span_or_none(request_head_seconds),
          write: span_or_none(write_seconds)
        )
      end

      private def self.span_or_none(seconds : Int32) : Time::Span?
        seconds > 0 ? seconds.seconds : nil
      end

      def any? : Bool
        reads_timed? || !write.nil?
      end

      # Whether reads have a timeout or deadline at all.
      def reads_timed? : Bool
        !keep_alive.nil? || !request_head.nil?
      end

      # The read timeout while the connection waits for the first byte of
      # its next request.
      def wait_for_next_request : Time::Span?
        keep_alive || request_head
      end
    end
  end
end
