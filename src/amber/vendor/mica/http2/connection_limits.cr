module Amber::Mica::HTTP2
  # The settings one `Connection` advertises and the abuse limits it
  # enforces. A connection takes them as a required argument (there is no
  # default): use a preset (`PUBLIC_SERVER`, `INTERNAL_SERVER`, `CLIENT`) or
  # `ConnectionLimits.custom`.
  #
  # The abuse counters (resets, control frames) count inside a window. The
  # core reads no clock: a window ends after `abuse_window` of the time the
  # caller passes to `Connection#tick`, or, until the caller first calls
  # `tick`, after `abuse_window_frames` received frames.
  #
  # ```
  # limits = Amber::Mica::HTTP2::ConnectionLimits.custom(max_concurrent_streams: 250)
  # limits.initial_window_size # => 65_535 (from PUBLIC_SERVER)
  # ```
  struct ConnectionLimits
    # The frame limits of the connection's `FrameParser`; its
    # `max_frame_size` is the SETTINGS_MAX_FRAME_SIZE we advertise.
    getter frame_limits : FrameLimits
    # The limits of the connection's HPACK decoder; its `max_table_bytes` is
    # the SETTINGS_HEADER_TABLE_SIZE we advertise.
    getter hpack_limits : HPACK::DecodeLimits
    # SETTINGS_MAX_CONCURRENT_STREAMS: streams the peer may have open at
    # once. A HEADERS frame past it is refused with REFUSED_STREAM.
    getter max_concurrent_streams : Int32
    # SETTINGS_INITIAL_WINDOW_SIZE: each stream's receive window.
    getter initial_window_size : Int32
    # The connection's receive window, raised from the protocol's 65,535
    # bytes with a WINDOW_UPDATE right after our SETTINGS.
    getter connection_window_size : Int32
    # SETTINGS_MAX_HEADER_LIST_SIZE, at most `hpack_limits`'s
    # `max_header_list_bytes` (which the decoder enforces).
    getter max_header_list_bytes : Int32
    # Stream resets per window, counting the peer's RST_STREAM frames and
    # the ones the core sends for protocol errors together (Rapid Reset,
    # CVE-2023-44487, and MadeYouReset, CVE-2025-8671).
    getter max_resets_per_window : Int32
    # Past this many resets in a window, resets may also be at most half of
    # the streams the peer opened in it.
    getter reset_ratio_floor : Int32
    # PING, SETTINGS, PRIORITY and empty DATA frames per window
    # (CVE-2019-9512, 9515 and 9518).
    getter max_control_frames_per_window : Int32
    # Streams the peer may open over the connection's life; the stream that
    # reaches it is the last one, announced with a graceful GOAWAY.
    getter max_streams_per_connection : Int32
    # Bytes waiting in `Connection#data_to_send`. Our own DATA stops at it
    # (`send_data` queues less); the frames the core queues in answer to
    # the peer (SETTINGS and PING acknowledgments, resets) may not pass it,
    # or the connection ends with ENHANCE_YOUR_CALM (CVE-2019-9517).
    getter max_outbound_queue_bytes : Int32
    # The length of an abuse window, in the time `Connection#tick` is given.
    getter abuse_window : Time::Span
    # The length of an abuse window in received frames, used until the
    # caller first calls `Connection#tick`.
    getter abuse_window_frames : Int32

    def initialize(*, @frame_limits : FrameLimits, @hpack_limits : HPACK::DecodeLimits, @max_concurrent_streams : Int32,
                   @initial_window_size : Int32, @connection_window_size : Int32, @max_header_list_bytes : Int32,
                   @max_resets_per_window : Int32, @reset_ratio_floor : Int32, @max_control_frames_per_window : Int32,
                   @max_streams_per_connection : Int32, @max_outbound_queue_bytes : Int32,
                   @abuse_window : Time::Span = 10.seconds, @abuse_window_frames : Int32 = 100_000)
      raise ArgumentError.new("max_concurrent_streams must not be negative") if @max_concurrent_streams < 0
      raise ArgumentError.new("initial_window_size must not be negative") if @initial_window_size < 0
      unless DEFAULT_WINDOW_SIZE <= @connection_window_size
        raise ArgumentError.new("connection_window_size must be at least #{DEFAULT_WINDOW_SIZE}")
      end
      unless 0 <= @max_header_list_bytes <= @hpack_limits.max_header_list_bytes
        raise ArgumentError.new("max_header_list_bytes must be between 0 and hpack_limits.max_header_list_bytes " \
                                "(#{@hpack_limits.max_header_list_bytes})")
      end
      raise ArgumentError.new("max_resets_per_window must not be negative") if @max_resets_per_window < 0
      raise ArgumentError.new("reset_ratio_floor must not be negative") if @reset_ratio_floor < 0
      raise ArgumentError.new("max_control_frames_per_window must not be negative") if @max_control_frames_per_window < 0
      raise ArgumentError.new("max_streams_per_connection must be positive") if @max_streams_per_connection < 1
      raise ArgumentError.new("max_outbound_queue_bytes must be positive") if @max_outbound_queue_bytes < 1
      raise ArgumentError.new("abuse_window must be positive") unless @abuse_window.positive?
      raise ArgumentError.new("abuse_window_frames must be positive") if @abuse_window_frames < 1
    end

    # Returns limits that start from `PUBLIC_SERVER` and change only the
    # values given.
    def self.custom(*, frame_limits : FrameLimits = PUBLIC_SERVER.frame_limits,
                    hpack_limits : HPACK::DecodeLimits = PUBLIC_SERVER.hpack_limits,
                    max_concurrent_streams : Int32 = PUBLIC_SERVER.max_concurrent_streams,
                    initial_window_size : Int32 = PUBLIC_SERVER.initial_window_size,
                    connection_window_size : Int32 = PUBLIC_SERVER.connection_window_size,
                    max_header_list_bytes : Int32 = PUBLIC_SERVER.max_header_list_bytes,
                    max_resets_per_window : Int32 = PUBLIC_SERVER.max_resets_per_window,
                    reset_ratio_floor : Int32 = PUBLIC_SERVER.reset_ratio_floor,
                    max_control_frames_per_window : Int32 = PUBLIC_SERVER.max_control_frames_per_window,
                    max_streams_per_connection : Int32 = PUBLIC_SERVER.max_streams_per_connection,
                    max_outbound_queue_bytes : Int32 = PUBLIC_SERVER.max_outbound_queue_bytes,
                    abuse_window : Time::Span = PUBLIC_SERVER.abuse_window,
                    abuse_window_frames : Int32 = PUBLIC_SERVER.abuse_window_frames) : self
      new(frame_limits: frame_limits, hpack_limits: hpack_limits, max_concurrent_streams: max_concurrent_streams,
        initial_window_size: initial_window_size, connection_window_size: connection_window_size,
        max_header_list_bytes: max_header_list_bytes, max_resets_per_window: max_resets_per_window,
        reset_ratio_floor: reset_ratio_floor, max_control_frames_per_window: max_control_frames_per_window,
        max_streams_per_connection: max_streams_per_connection, max_outbound_queue_bytes: max_outbound_queue_bytes,
        abuse_window: abuse_window, abuse_window_frames: abuse_window_frames)
    end

    # For a server that faces the internet (plan section 2.5): 100
    # concurrent streams, 64 KiB stream windows, a 1 MiB connection window,
    # 16 KiB header lists, 200 resets and 1,000 control frames per 10
    # seconds, 10,000 streams per connection and 1 MiB of queued output.
    PUBLIC_SERVER = new(frame_limits: FrameLimits::PUBLIC_SERVER, hpack_limits: HPACK::DecodeLimits::PUBLIC_SERVER,
      max_concurrent_streams: 100, initial_window_size: DEFAULT_WINDOW_SIZE, connection_window_size: 1_048_576,
      max_header_list_bytes: 16_384, max_resets_per_window: 200, reset_ratio_floor: 100,
      max_control_frames_per_window: 1_000, max_streams_per_connection: 10_000, max_outbound_queue_bytes: 1_048_576)

    # For a server behind a proxy the operator runs, which multiplexes many
    # clients onto one connection: 250 concurrent streams, 1 MiB stream
    # windows, a 16 MiB connection window, 64 KiB header lists and a
    # lifetime of 1,000,000 streams.
    INTERNAL_SERVER = new(frame_limits: FrameLimits::INTERNAL_SERVER,
      hpack_limits: HPACK::DecodeLimits::INTERNAL_SERVER, max_concurrent_streams: 250,
      initial_window_size: 1_048_576, connection_window_size: 16_777_216, max_header_list_bytes: 65_536,
      max_resets_per_window: 1_000, reset_ratio_floor: 250, max_control_frames_per_window: 10_000,
      max_streams_per_connection: 1_000_000, max_outbound_queue_bytes: 4_194_304)

    # For a client reading from servers it does not control. The server
    # opens no streams (we send SETTINGS_ENABLE_PUSH 0), so
    # `max_concurrent_streams` only bounds what we advertise.
    CLIENT = new(frame_limits: FrameLimits::CLIENT, hpack_limits: HPACK::DecodeLimits::CLIENT,
      max_concurrent_streams: 100, initial_window_size: 1_048_576, connection_window_size: 16_777_216,
      max_header_list_bytes: 65_536, max_resets_per_window: 200, reset_ratio_floor: 100,
      max_control_frames_per_window: 1_000, max_streams_per_connection: 1_000_000,
      max_outbound_queue_bytes: 1_048_576)
  end
end
