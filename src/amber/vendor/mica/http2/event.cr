module Amber::Mica::HTTP2
  # Something the peer's bytes completed, returned in order by
  # `Connection#receive_data`. Branch on the type with `is_a?`.
  abstract struct Event
  end

  # A request's header block arrived on a new stream (server side). The
  # fields passed the RFC 9113 section 8.2 and 8.3 checks: lowercase names,
  # pseudo-header fields first and once each, no connection-specific fields,
  # TE only "trailers", `:authority` and `host` agree. *end_stream?* is true
  # when the request has no body; a `StreamEnded` event follows then too.
  struct RequestReceived < Event
    getter stream_id : Int32
    getter headers : Array(HPACK::Header)
    getter? end_stream : Bool

    def initialize(@stream_id : Int32, @headers : Array(HPACK::Header), @end_stream : Bool)
    end
  end

  # A final response's header block arrived (client side), with the same
  # checks as a request's and a three-digit `:status` of 200 or more.
  struct ResponseReceived < Event
    getter stream_id : Int32
    getter headers : Array(HPACK::Header)
    getter? end_stream : Bool

    def initialize(@stream_id : Int32, @headers : Array(HPACK::Header), @end_stream : Bool)
    end
  end

  # An informational (1xx) response's header block arrived (client side).
  struct InformationalResponseReceived < Event
    getter stream_id : Int32
    getter headers : Array(HPACK::Header)

    def initialize(@stream_id : Int32, @headers : Array(HPACK::Header))
    end
  end

  # Body bytes arrived. *flow_controlled_length* counts the DATA frame's
  # padding too; pass it (or `data.size`) to
  # `Connection#acknowledge_received_data` once the bytes are consumed. The
  # core credits the padding itself and never credits more than arrived.
  struct DataReceived < Event
    getter stream_id : Int32
    getter data : Bytes
    getter flow_controlled_length : Int32
    getter? end_stream : Bool

    def initialize(@stream_id : Int32, @data : Bytes, @flow_controlled_length : Int32, @end_stream : Bool)
    end
  end

  # A trailer block arrived; it always ends the stream, so a
  # `StreamEnded` event follows.
  struct TrailersReceived < Event
    getter stream_id : Int32
    getter headers : Array(HPACK::Header)

    def initialize(@stream_id : Int32, @headers : Array(HPACK::Header))
    end
  end

  # The peer half-closed the stream: it sends nothing more on it.
  struct StreamEnded < Event
    getter stream_id : Int32

    def initialize(@stream_id : Int32)
    end
  end

  # A stream was reset: by the peer's RST_STREAM (*remote?* true) or by the
  # core for a stream error (*remote?* false; the RST_STREAM is queued). A
  # code RFC 9113 does not define reads as INTERNAL_ERROR (section 7);
  # *error_code_value* keeps the value sent.
  struct StreamReset < Event
    getter stream_id : Int32
    getter error_code : ErrorCode
    getter error_code_value : UInt32
    getter? remote : Bool

    def initialize(@stream_id : Int32, @error_code : ErrorCode, @remote : Bool,
                   @error_code_value : UInt32 = error_code.value)
    end
  end

  # The peer's flow-control window grew: by a WINDOW_UPDATE frame, or for
  # each open stream when SETTINGS_INITIAL_WINDOW_SIZE went up. Stream 0
  # is the connection. A writer waiting for window resumes on it.
  struct WindowUpdated < Event
    getter stream_id : Int32
    getter delta : Int32

    def initialize(@stream_id : Int32, @delta : Int32)
    end
  end

  # The peer's SETTINGS frame took effect (its acknowledgment is queued).
  struct SettingsChanged < Event
    getter list_of_settings : Array(Setting)

    def initialize(@list_of_settings : Array(Setting))
    end
  end

  # The peer acknowledged our SETTINGS frame, which now applies.
  struct SettingsAcknowledged < Event
    getter list_of_settings : Array(Setting)

    def initialize(@list_of_settings : Array(Setting))
    end
  end

  # The peer sent a PING; its acknowledgment is queued.
  struct PingReceived < Event
    getter opaque : Bytes

    def initialize(@opaque : Bytes)
    end
  end

  # The peer acknowledged a PING (ours, or one it made up).
  struct PingAcknowledged < Event
    getter opaque : Bytes

    def initialize(@opaque : Bytes)
    end
  end

  # A request carried an RFC 9218 `priority` field (server side): urgency
  # 0 (highest) to 7, default 3, and the incremental flag.
  struct PriorityUpdated < Event
    getter stream_id : Int32
    getter urgency : Int32
    getter? incremental : Bool

    def initialize(@stream_id : Int32, @urgency : Int32, @incremental : Bool)
    end
  end

  # The connection is ending. *remote?* false: the core found a connection
  # error, queued GOAWAY with *error_code*, and returns no more events.
  # *remote?* true: the peer sent GOAWAY; streams up to *last_stream_id*
  # go on, and the core keeps answering frames (an unknown code reads as
  # INTERNAL_ERROR; *error_code_value* keeps it).
  struct ConnectionTerminated < Event
    getter error_code : ErrorCode
    getter error_code_value : UInt32
    getter last_stream_id : Int32
    getter additional_data : Bytes
    getter? remote : Bool

    def initialize(@error_code : ErrorCode, @last_stream_id : Int32, @additional_data : Bytes, @remote : Bool,
                   @error_code_value : UInt32 = error_code.value)
    end
  end
end
