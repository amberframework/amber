module Amber::HTTP2
  class Client
    # The client's settings as one request reads them: taken once, under
    # the client's connection lock, when the request starts, so a setting
    # changed meanwhile never applies to half a request. A connection the
    # request opens takes its settings from the same snapshot.
    record SettingsSnapshot,
      limits : H2::ConnectionLimits,
      connect_timeout : Time::Span,
      read_timeout : Time::Span,
      request_timeout : Time::Span?,
      response_head_timeout : Time::Span?,
      body_read_timeout : Time::Span?,
      idle_timeout : Time::Span,
      ping_timeout : Time::Span,
      max_retries : UInt32,
      decompresses : Bool,
      max_response_body_bytesize : UInt64,
      deflate_decode_limits : DeflateLimits,
      brotli_decode_limits : BrotliLimits,
      max_http1_connections : Int32,
      http1_idle_timeout : Time::Span,
      replays_rewindable_bodies : Bool,
      adds_a_default_user_agent : Bool do
      # Whether the request asks for coded responses and decodes them.
      def decompresses? : Bool
        @decompresses
      end

      # Whether a body the client can rewind may be sent again after a
      # reused HTTP/1.1 connection failed before any response byte.
      def replays_rewindable_bodies? : Bool
        @replays_rewindable_bodies
      end

      # Whether a request without a `User-Agent` gets `User-Agent: Crystal`.
      def adds_a_default_user_agent? : Bool
        @adds_a_default_user_agent
      end
    end
  end
end
