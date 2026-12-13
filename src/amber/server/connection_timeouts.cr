require "../configuration/server_config"

module Amber
  class Server
    # The wall-clock limits on an HTTP/1.1 connection, each enforced by the
    # server's `ConnectionReaper`, which shuts the connection's socket down
    # once the deadline of the state it is in has passed.
    #
    # - *request_head* (`server.request_head_timeout_seconds`): a deadline
    #   for a whole request head, from the start of the connection for the
    #   first request and from the first byte of each later request.
    # - *request_body* (`server.request_body_timeout_seconds`): a deadline
    #   for reading a whole request body, from the end of its head.
    # - *write* (`server.write_timeout_seconds`): a progress deadline for
    #   writing a response, from its first write, extended by *write* each
    #   time the client accepts another 64 KiB.
    # - *keep_alive* (`server.keep_alive_timeout_seconds`): how long a
    #   keep-alive connection may wait for the first byte of its next
    #   request. Without it, that wait uses *request_head*. Without
    #   *request_head*, a new connection gets this long for its whole first
    #   request head, so a client that connects and never sends a request is
    #   closed as an idle keep-alive connection is.
    # - *keep_alive_under_pressure*
    #   (`server.keep_alive_timeout_under_pressure_seconds`): how long a
    #   keep-alive connection may wait for its next request while the
    #   server holds at least `ConnectionReaper::PRESSURE_PERCENT` of its
    #   `max_connections`, so idle browsers give their slots to new
    #   clients under load.
    #
    # The app's own work on a request has no deadline. A connection upgraded
    # to a WebSocket, or handed to HTTP/2, has none from this layer; its own
    # ping, close and `server.http2` rules apply.
    record ConnectionTimeouts, keep_alive : Time::Span? = nil, request_head : Time::Span? = nil,
      request_body : Time::Span? = nil, write : Time::Span? = nil,
      keep_alive_under_pressure : Time::Span? = nil do
      # Builds the timeouts from settings in whole seconds, where 0 means none.
      def self.from_seconds(keep_alive_seconds : Int32, request_head_seconds : Int32,
                            request_body_seconds : Int32 = 0, write_seconds : Int32 = 0,
                            keep_alive_under_pressure_seconds : Int32 = 0) : self
        new(
          keep_alive: span_or_none(keep_alive_seconds),
          request_head: span_or_none(request_head_seconds),
          request_body: span_or_none(request_body_seconds),
          write: span_or_none(write_seconds),
          keep_alive_under_pressure: span_or_none(keep_alive_under_pressure_seconds)
        )
      end

      # Builds the timeouts from *server_settings*'s
      # `keep_alive_timeout_seconds`, `request_head_timeout_seconds`,
      # `request_body_timeout_seconds`, `write_timeout_seconds` and
      # `keep_alive_timeout_under_pressure_seconds`.
      def self.from_server_config(server_settings : Amber::Configuration::ServerConfig) : self
        from_seconds(
          server_settings.keep_alive_timeout_seconds,
          server_settings.request_head_timeout_seconds,
          server_settings.request_body_timeout_seconds,
          server_settings.write_timeout_seconds,
          server_settings.keep_alive_timeout_under_pressure_seconds
        )
      end

      # The timeouts of the default `server` settings: a keep-alive
      # connection idle for `Configuration::ServerConfig::DEFAULT_KEEP_ALIVE_TIMEOUT_SECONDS`
      # is closed, and nothing else has a deadline.
      # `Amber::HTTP2::DualProtocolServer` applies them when it is built
      # without timeouts of its own.
      def self.framework_default : self
        from_server_config(Amber::Configuration::ServerConfig.new)
      end

      private def self.span_or_none(seconds : Int32) : Time::Span?
        seconds > 0 ? seconds.seconds : nil
      end

      # Whether the server needs a reaper to enforce these timeouts.
      def needs_reaper? : Bool
        any?
      end

      # Whether at least one connection timeout is configured.
      def any? : Bool
        !(keep_alive.nil? && request_head.nil? && request_body.nil? && write.nil? && keep_alive_under_pressure.nil?)
      end

      # How long a keep-alive connection may wait for its next request.
      def wait_for_next_request : Time::Span?
        keep_alive || request_head
      end

      # How long a new connection may take to send its whole first request
      # head, its TLS handshake and protocol detection included.
      def wait_for_first_request : Time::Span?
        request_head || keep_alive
      end
    end
  end
end
