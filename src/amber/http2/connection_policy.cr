module Amber::HTTP2
  # The limits and timeouts every HTTP/2 connection of one server runs
  # under, built once from `server.http2` when the server starts.
  struct ConnectionPolicy
    # The limits handed to each `Mica::HTTP2::Connection`.
    getter limits : ::Mica::HTTP2::ConnectionLimits
    getter preface_timeout : Time::Span
    getter idle_timeout : Time::Span
    getter header_timeout : Time::Span
    getter ping_timeout : Time::Span
    getter drain_timeout : Time::Span
    # How long one write may wait on a client that takes no bytes before it
    # fails: the PING timeout, the time a silent client is given to answer.
    getter write_timeout : Time::Span

    def initialize(config : Amber::Configuration::HTTP2Config)
      @limits = self.class.limits_for(config)
      @preface_timeout = config.preface_timeout
      @idle_timeout = config.idle_timeout
      @header_timeout = config.header_timeout
      @ping_timeout = config.ping_timeout
      @drain_timeout = config.drain_timeout
      @write_timeout = config.ping_timeout
    end

    # Returns the connection limits of *config*: its preset, with the
    # stream counts, windows, header table size and header list size it
    # sets, and extended CONNECT as `extended_connect` says. The byte counts
    # are at most `HTTP2Config::LARGEST_BYTE_COUNT` once *config* has passed
    # `validate!`, so they fit Mica's `Int32`; an unchecked one past it
    # raises `OverflowError` here.
    def self.limits_for(config : Amber::Configuration::HTTP2Config) : ::Mica::HTTP2::ConnectionLimits
      preset = config.uses_internal_server_limits? ? ::Mica::HTTP2::ConnectionLimits::INTERNAL_SERVER : ::Mica::HTTP2::ConnectionLimits::PUBLIC_SERVER
      max_header_list_bytes = config.max_header_list_bytes.try(&.to_i32) || preset.max_header_list_bytes
      hpack_limits = ::Mica::HPACK::DecodeLimits.custom(
        max_header_list_bytes: Math.max(max_header_list_bytes, preset.hpack_limits.max_header_list_bytes),
        max_header_block_bytes: preset.hpack_limits.max_header_block_bytes,
        max_table_bytes: config.header_table_size || preset.hpack_limits.max_table_bytes,
        work_per_unit: preset.hpack_limits.work_per_unit,
        base_work: preset.hpack_limits.base_work,
        work_ceiling: preset.hpack_limits.work_ceiling,
      )
      ::Mica::HTTP2::ConnectionLimits.custom(
        frame_limits: preset.frame_limits,
        hpack_limits: hpack_limits,
        max_concurrent_streams: config.max_concurrent_streams || preset.max_concurrent_streams,
        initial_window_size: config.initial_window_size.try(&.to_i32) || preset.initial_window_size,
        connection_window_size: config.connection_window_size.try(&.to_i32) || preset.connection_window_size,
        max_header_list_bytes: max_header_list_bytes,
        max_resets_per_window: preset.max_resets_per_window,
        reset_ratio_floor: preset.reset_ratio_floor,
        max_control_frames_per_window: preset.max_control_frames_per_window,
        max_streams_per_connection: config.max_streams_per_connection || preset.max_streams_per_connection,
        max_outbound_queue_bytes: preset.max_outbound_queue_bytes,
        abuse_window: preset.abuse_window,
        abuse_window_frames: preset.abuse_window_frames,
        allows_extended_connect: config.allows_extended_connect?,
      )
    end
  end
end
