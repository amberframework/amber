module Amber::Mica::HTTP2
  # :nodoc:
  # How a closed stream got there, which decides how frames that arrive on
  # it later are answered (RFC 9113, section 5.1).
  enum ClosedBy
    # Both sides ended the stream with END_STREAM.
    EndStream
    # We sent RST_STREAM: frames already in flight are ignored.
    LocalReset
    # The peer sent RST_STREAM: later frames are a STREAM_CLOSED error.
    RemoteReset
  end

  # :nodoc:
  # One stream that is open or half-closed, as the connection core keeps
  # it. Windows are Int64 so arithmetic past 2^31-1 can be detected before
  # it is stored.
  class Stream
    getter id : Int32
    property state : StreamState
    # Our window for sending DATA (the peer's credit to us).
    property send_window : Int64
    # The peer's remaining credit for sending DATA to us.
    property receive_window : Int64
    # Flow-controlled bytes received that the application has not yet
    # acknowledged.
    property unacknowledged_bytes = 0_i64
    # Acknowledged bytes not yet returned in a WINDOW_UPDATE.
    property pending_credit = 0_i64
    # The `content-length` the peer declared, and the DATA bytes counted.
    property expected_content_length : Int64? = nil
    property received_content_bytes = 0_i64
    # True once a final (non-1xx) header block arrived from the peer.
    property? final_headers_received = false
    # True once we sent a final (non-1xx) header block.
    property? final_headers_sent = false
    # True when the response may carry a body its content-length does not
    # describe (a response to HEAD, or a 304).
    property? content_length_unchecked = false
    # The request method we sent (client side), to know a HEAD response.
    property request_method : String? = nil

    def initialize(@id : Int32, @state : StreamState, @send_window : Int64, @receive_window : Int64)
    end

    # Returns true while the peer may still send on the stream.
    def remote_open? : Bool
      @state.open? || @state.half_closed_local?
    end

    # Returns true while we may still send on the stream.
    def local_open? : Bool
      @state.open? || @state.half_closed_remote?
    end
  end
end
