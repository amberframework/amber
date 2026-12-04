module Amber::Mica::HTTP2
  # The sans-IO HTTP/2 connection core (RFC 9113): bytes from the peer go
  # in through `receive_data` and come out as `Event`s; bytes for the peer
  # come out of `data_to_send`. The core owns the stream states (section
  # 5.1), SETTINGS and their acknowledgments, both directions' flow-control
  # windows, GOAWAY bookkeeping, the two HPACK tables and the abuse
  # counters. It performs no I/O, reads no clock and spawns no fibers.
  #
  # ```
  # connection = Amber::Mica::HTTP2::Connection.new(Amber::Mica::HTTP2::Role::Server, Amber::Mica::HTTP2::ConnectionLimits::PUBLIC_SERVER)
  # socket.write(connection.data_to_send) # our SETTINGS
  # connection.receive_data(bytes_read).each do |event|
  #   if event.is_a?(Amber::Mica::HTTP2::RequestReceived)
  #     connection.send_headers(event.stream_id, [Amber::Mica::HPACK::Header.new(":status", "200")])
  #     connection.send_data(event.stream_id, "hello".to_slice, end_stream: true)
  #   end
  # end
  # socket.write(connection.data_to_send)
  # ```
  #
  # Peer behavior never raises: a stream error queues RST_STREAM and
  # returns `StreamReset`; a connection error queues GOAWAY, returns
  # `ConnectionTerminated`, and later calls to `receive_data` return no
  # events. The application's own mistakes (sending on a closed stream)
  # raise `ConnectionStateError`.
  #
  # Abuse answers (plan section 2.4): resets (the peer's and the ones the
  # core sends for protocol errors) and control frames are counted per
  # window (see `ConnectionLimits`, `tick`); past a limit the core sends
  # GOAWAY ENHANCE_YOUR_CALM. CONTINUATION floods stop at the
  # `FrameLimits`, HPACK bombs at the `HPACK::DecodeLimits` (an oversized
  # request header list is answered with a 431 response), and a peer that
  # makes us queue answers it never reads stops at
  # `ConnectionLimits#max_outbound_queue_bytes`.
  #
  # WARNING: A connection is not concurrency-safe. The reader that calls
  # `receive_data` and the writers that call the `send_*` methods must hold
  # one lock, or be one fiber.
  class Connection
    # Closed streams whose closing reason is remembered, to answer late
    # frames on them as section 5.1 requires.
    CLOSED_STREAMS_KEPT = 1_024

    # The largest dynamic table our HPACK encoder keeps, whatever larger
    # SETTINGS_HEADER_TABLE_SIZE the peer allows.
    MAX_ENCODER_TABLE_SIZE = HPACK::DEFAULT_TABLE_SIZE

    # The longest GOAWAY debug data the core sends.
    MAX_DEBUG_DATA_BYTES = 256

    private enum GoawayPhase
      None
      # The first GOAWAY of a graceful drain (last stream id 2^31-1) is out.
      Draining
      # A GOAWAY with the real last stream id is out: no new streams.
      Final
    end

    getter role : Role
    getter limits : ConnectionLimits

    # The peer's settings as they now apply.
    getter peer_max_frame_size : Int32 = DEFAULT_MAX_FRAME_SIZE
    getter peer_initial_window_size : Int32 = DEFAULT_WINDOW_SIZE
    # SETTINGS_MAX_CONCURRENT_STREAMS of the peer, or nil while unlimited.
    getter peer_max_concurrent_streams : UInt32? = nil
    # SETTINGS_MAX_HEADER_LIST_SIZE of the peer, or nil while unlimited.
    getter peer_max_header_list_size : UInt32? = nil
    getter? peer_enable_connect_protocol : Bool = false

    # The highest stream id the peer opened, and the highest we opened.
    getter highest_peer_stream_id : Int32 = 0
    getter highest_local_stream_id : Int32 = 0

    @parser : FrameParser
    @decoder : HPACK::Decoder
    @encoder : HPACK::Encoder
    @outbound = IO::Memory.new
    # Bytes of frames queued in answer to the peer since the last
    # `data_to_send`.
    @response_bytes_pending = 0_i64
    @events = [] of Event

    @streams = {} of Int32 => Stream
    @closed_streams = {} of Int32 => ClosedBy
    # Bytes the application may still acknowledge on streams that ended.
    @closed_unacknowledged = {} of Int32 => Int64

    @connection_send_window : Int64 = DEFAULT_WINDOW_SIZE.to_i64
    @connection_receive_window : Int64 = DEFAULT_WINDOW_SIZE.to_i64
    @connection_pending_credit = 0_i64
    # SETTINGS_INITIAL_WINDOW_SIZE as it applies to the windows we receive
    # in: raised when we send a larger value, lowered when the peer
    # acknowledges a smaller one.
    @local_initial_window_size : Int64 = DEFAULT_WINDOW_SIZE.to_i64
    @list_of_unacknowledged_settings = Deque(Array(Setting)).new

    @settings_received = false
    @peer_streams_opened = 0
    @goaway_phase = GoawayPhase::None
    @goaway_last_stream_id : Int32 = MAX_STREAM_ID.to_i32
    @peer_goaway_last_stream_id : Int32? = nil
    @peer_goaway_error_code_value : UInt32? = nil
    @terminated = false

    # The header block waiting for CONTINUATION frames.
    @block_buffer : IO::Memory? = nil
    @block_stream_id = 0
    @block_end_stream = false
    @block_error : ErrorCode? = nil

    # Abuse counters for the current window.
    @frames_in_window = 0
    @resets_in_window = 0
    @streams_opened_in_window = 0
    @control_frames_in_window = 0
    @window_started_at : Time::Span? = nil
    @clock_driven = false

    # Creates the core for one connection. A server queues its SETTINGS
    # (and the WINDOW_UPDATE that raises the connection window) at once; a
    # client queues the connection preface before them.
    def initialize(@role : Role, @limits : ConnectionLimits)
      @parser = FrameParser.new(limits: @limits.frame_limits, expect_preface: @role.server?)
      @decoder = HPACK::Decoder.new(limits: @limits.hpack_limits)
      @encoder = HPACK::Encoder.new(max_table_size: HPACK::DEFAULT_TABLE_SIZE)
      @outbound.write(PREFACE) if @role.client?
      send_settings(initial_settings)
      if (raise_by = @limits.connection_window_size.to_i64 - DEFAULT_WINDOW_SIZE) > 0
        queue_frame(WindowUpdateFrame.new(0_u32, raise_by.to_u32))
        @connection_receive_window += raise_by
      end
    end

    # Feeds bytes read from the socket and returns the events they
    # complete, in order. After a connection error (which ends the list
    # with `ConnectionTerminated`) it returns no events.
    def receive_data(bytes : Bytes) : Array(Event)
      return [] of Event if @terminated
      @parser.feed(bytes)
      until @terminated
        frame = begin
          @parser.next_frame
        rescue error : FrameLimitError
          connection_error(error.error_code, error.detail)
          break
        rescue error : FrameError
          if error.connection_error?
            connection_error(error.error_code, error.detail)
            break
          end
          count_frame
          handle_frame_stream_error(error)
          check_response_bytes
          next
        end
        break unless frame
        count_frame
        handle_frame(frame)
        check_response_bytes
      end
      events = @events
      @events = [] of Event
      events
    end

    # Returns the bytes to write to the socket now and forgets them; an
    # empty slice when nothing is queued.
    def data_to_send : Bytes
      return Bytes.empty if @outbound.size == 0
      bytes = @outbound.to_slice
      @outbound = IO::Memory.new
      @response_bytes_pending = 0_i64
      bytes
    end

    # Returns the number of bytes `data_to_send` would return.
    def outbound_bytes : Int32
      @outbound.size.to_i32
    end

    # Sends a header block on *stream_id*. On a server it answers the
    # peer's stream: informational (1xx) blocks first, then one final
    # block. On a client a new odd stream id above every one used opens a
    # request (see `next_stream_id`). After the final block, a block with
    # *end_stream* is a trailer block.
    #
    # Field names are sent lowercase and connection-specific fields
    # (section 8.2.2) are left out.
    def send_headers(stream_id : Int32, headers : Array(HPACK::Header), end_stream : Bool = false) : Nil
      check_not_terminated
      list_of_headers = outbound_headers(headers)
      stream = @streams[stream_id]?
      unless stream
        open_local_stream(stream_id, list_of_headers, end_stream)
        return
      end
      raise StreamClosedError.new("Stream #{stream_id} is closed for sending") unless stream.local_open?
      if stream.final_headers_sent?
        raise ConnectionStateError.new("Stream #{stream_id} already sent its headers; trailers need end_stream") unless end_stream
        write_header_block(stream_id, list_of_headers, true)
        local_ended(stream)
        return
      end
      informational = @role.server? && informational_status?(list_of_headers)
      raise ArgumentError.new("An informational response cannot end the stream") if informational && end_stream
      write_header_block(stream_id, list_of_headers, end_stream)
      stream.final_headers_sent = true unless informational
      local_ended(stream) if end_stream
    end

    # Queues up to `local_flow_control_window(stream_id)` bytes of *data*,
    # split to the peer's SETTINGS_MAX_FRAME_SIZE and capped by the room
    # left under `ConnectionLimits#max_outbound_queue_bytes`, and returns
    # how many it queued. *end_stream* applies only when all of *data* was
    # queued; wait for `WindowUpdated` before sending the rest.
    def send_data(stream_id : Int32, data : Bytes, end_stream : Bool = false) : Int32
      check_not_terminated
      stream = sendable_stream(stream_id)
      raise ConnectionStateError.new("Stream #{stream_id} has sent no headers yet") unless stream.final_headers_sent?
      room = Math.max(@limits.max_outbound_queue_bytes.to_i64 - @outbound.size, 0_i64)
      count = Math.min(Math.min(data.size.to_i64, flow_control_window(stream)), room).to_i32
      ending = end_stream && count == data.size
      return 0 if count == 0 && !ending
      offset = 0
      loop do
        chunk = Math.min(count - offset, @peer_max_frame_size)
        last = offset + chunk == count
        queue_frame(DataFrame.new(stream_id.to_u32, data[offset, chunk], end_stream: ending && last))
        offset += chunk
        break if last
      end
      stream.send_window -= count
      @connection_send_window -= count
      local_ended(stream) if ending
      count
    end

    # Ends our side of the stream with an empty DATA frame.
    def end_stream(stream_id : Int32) : Nil
      send_data(stream_id, Bytes.empty, end_stream: true)
    end

    # Sends a trailer block, which ends our side of the stream.
    def send_trailers(stream_id : Int32, headers : Array(HPACK::Header)) : Nil
      check_not_terminated
      stream = sendable_stream(stream_id)
      raise ConnectionStateError.new("Stream #{stream_id} has sent no headers yet") unless stream.final_headers_sent?
      write_header_block(stream_id, outbound_headers(headers), true)
      local_ended(stream)
    end

    # Resets the stream with RST_STREAM. A stream that is already closed is
    # left as it is. Resets the application asks for do not count toward
    # `ConnectionLimits#max_resets_per_window`.
    def reset_stream(stream_id : Int32, error_code : ErrorCode = ErrorCode::Cancel) : Nil
      return if @terminated
      if stream = @streams[stream_id]?
        queue_frame(RstStreamFrame.new(stream_id.to_u32, error_code))
        close_stream(stream, ClosedBy::LocalReset)
      elsif idle?(stream_id)
        raise StreamClosedError.new("Stream #{stream_id} is idle; it cannot be reset")
      end
    end

    # Returns how many DATA bytes the stream may send now: the smaller of
    # its window and the connection's, and 0 for a stream that is not open
    # for sending.
    def local_flow_control_window(stream_id : Int32) : Int32
      stream = @streams[stream_id]?
      return 0 unless stream && stream.local_open?
      flow_control_window(stream).to_i32
    end

    # Credits the peer once the application has consumed *byte_count*
    # body bytes of the stream (a `DataReceived`'s
    # `flow_controlled_length` or `data.size`). The core never credits more
    # than arrived, and sends WINDOW_UPDATE frames once half a window is
    # consumed.
    def acknowledge_received_data(stream_id : Int32, byte_count : Int32) : Nil
      raise ArgumentError.new("byte_count must not be negative") if byte_count < 0
      return if @terminated
      if stream = @streams[stream_id]?
        acknowledge(stream, byte_count.to_i64)
      elsif pending = @closed_unacknowledged[stream_id]?
        credit = Math.min(pending, byte_count.to_i64)
        if pending == credit
          @closed_unacknowledged.delete(stream_id)
        else
          @closed_unacknowledged[stream_id] = pending - credit
        end
        credit_connection(credit)
      end
    end

    # Sends a PING with 8 bytes of *opaque* data; the peer's answer comes
    # back as `PingAcknowledged`.
    def ping(opaque : Bytes) : Nil
      raise ArgumentError.new("PING data is 8 bytes, not #{opaque.size}") unless opaque.size == 8
      check_not_terminated
      queue_frame(PingFrame.new(IO::ByteFormat::BigEndian.decode(UInt64, opaque)))
    end

    # Sends GOAWAY. With NO_ERROR and no *last_stream_id* it drains in two
    # phases (section 6.8): the first call sends last stream id 2^31-1 and
    # new streams are still accepted; the second, one round trip later (a
    # PING's acknowledgment), sends the highest stream id the peer opened,
    # and later streams are ignored. Open streams finish either way. Any
    # other *error_code* ends the connection at once.
    def close(error_code : ErrorCode = ErrorCode::NoError, last_stream_id : Int32? = nil) : Nil
      return if @terminated
      if error_code.no_error? && last_stream_id.nil?
        case @goaway_phase
        in .none?
          queue_frame(GoawayFrame.new(MAX_STREAM_ID, ErrorCode::NoError))
          @goaway_phase = GoawayPhase::Draining
        in .draining?
          send_final_goaway(@highest_peer_stream_id)
        in .final?
        end
        return
      end
      last = last_stream_id || @highest_peer_stream_id
      if error_code.no_error?
        send_final_goaway(last)
      else
        queue_frame(GoawayFrame.new(last.to_u32, error_code))
        @goaway_phase = GoawayPhase::Final
        @goaway_last_stream_id = last
        @terminated = true
      end
    end

    # Starts a new abuse window when *now_monotonic* is `abuse_window` past
    # the current one's start. Once called, windows follow these calls and
    # no longer the frame count.
    def tick(now_monotonic : Time::Span) : Nil
      @clock_driven = true
      started = @window_started_at
      if started.nil?
        @window_started_at = now_monotonic
      elsif now_monotonic - started >= @limits.abuse_window
        restart_window
        @window_started_at = now_monotonic
      end
    end

    # Returns the number of streams that are open or half-closed.
    def open_stream_count : Int32
      @streams.size
    end

    # Returns true when we may close the connection: after a connection
    # error, or once our final GOAWAY is out and every stream finished.
    # Write `data_to_send` once more, then close the socket. The peer's
    # GOAWAY alone does not close it: the peer closes, and frames it sends
    # meanwhile are still answered (closing first would reset them).
    def closed? : Bool
      return true if @terminated
      @goaway_phase.final? && @streams.empty?
    end

    # Returns true while the connection waits for the rest of something the
    # peer started: part of the preface or of a frame, or a header block
    # waiting for CONTINUATION frames. False means every byte received so
    # far was handled, even when it produced no event (PRIORITY, an unknown
    # frame type, a WINDOW_UPDATE on a closed stream), so a caller can tell
    # an idle connection from a stalled one.
    def partial_frame_buffered? : Bool
      return false if @terminated
      @parser.partial_input_buffered? || @parser.inside_header_block?
    end

    # Returns the ids of the streams that are open or half-closed.
    def list_of_open_stream_ids : Array(Int32)
      @streams.keys
    end

    # Returns the stream's state (section 5.1).
    def stream_state(stream_id : Int32) : StreamState
      if stream = @streams[stream_id]?
        stream.state
      elsif idle?(stream_id)
        StreamState::Idle
      else
        StreamState::Closed
      end
    end

    # Returns the id a client's next request takes.
    def next_stream_id : Int32
      parity = @role.client? ? 1 : 2
      @highest_local_stream_id == 0 ? parity : @highest_local_stream_id + 2
    end

    # Returns the peer's remaining connection-level credit for DATA it
    # sends us.
    def connection_receive_window : Int64
      @connection_receive_window
    end

    # Returns our remaining connection-level credit for DATA we send.
    def connection_send_window : Int64
      @connection_send_window
    end

    # Returns the peer's remaining credit for DATA on the stream, or nil
    # for a stream that is not open or half-closed.
    def stream_receive_window(stream_id : Int32) : Int64?
      stream = @streams[stream_id]?
      stream.receive_window if stream
    end

    # Returns our remaining credit for DATA on the stream (which may be
    # negative after a SETTINGS change), or nil for a stream that is not
    # open or half-closed.
    def stream_send_window(stream_id : Int32) : Int64?
      stream = @streams[stream_id]?
      stream.send_window if stream
    end

    # --- Frames from the peer ---

    private def handle_frame(frame : Frame) : Nil
      unless @settings_received
        unless frame.is_a?(SettingsFrame) && !frame.ack?
          connection_error(ErrorCode::ProtocolError, "The peer's first frame is #{frame.type}, not SETTINGS")
          return
        end
      end
      case frame
      when DataFrame         then handle_data(frame)
      when HeadersFrame      then handle_headers(frame, nil)
      when ContinuationFrame then handle_continuation(frame)
      when PriorityFrame     then count_control_frame
      when RstStreamFrame    then handle_rst_stream(frame)
      when SettingsFrame     then handle_settings(frame)
      when PushPromiseFrame
        connection_error(ErrorCode::ProtocolError, "PUSH_PROMISE received, but push is disabled")
      when PingFrame         then handle_ping(frame)
      when GoawayFrame       then handle_goaway(frame)
      when WindowUpdateFrame then handle_window_update(frame)
      end
    end

    # A stream error the frame parser found in one frame.
    private def handle_frame_stream_error(error : FrameError) : Nil
      unless @settings_received
        connection_error(ErrorCode::ProtocolError, "The peer's first frame is not SETTINGS (#{error.detail})")
        return
      end
      stream_id = error.stream_id.to_i32
      frame = error.frame
      if frame.is_a?(HeadersFrame)
        # The block still goes through the decoder, to keep its table in
        # step; the stream is then reset (or, when discarded, ignored).
        handle_headers(frame, error.error_code)
        return
      end
      # Streams ignored after our final GOAWAY take no answer.
      return if discarded?(stream_id)
      if !@streams.has_key?(stream_id) && idle?(stream_id)
        # RST_STREAM is never sent for an idle stream (section 6.4).
        connection_error(error.error_code, error.detail)
        return
      end
      stream_error(stream_id, error.error_code, error.detail)
    end

    private def handle_data(frame : DataFrame) : Nil
      stream_id = frame.stream_id.to_i32
      length = frame.payload_size.to_i64
      stream = @streams[stream_id]?
      if stream.nil? && idle?(stream_id)
        connection_error(ErrorCode::ProtocolError, "DATA on idle stream #{stream_id}")
        return
      end
      if length > @connection_receive_window
        connection_error(ErrorCode::FlowControlError, "DATA of #{length} bytes is over the connection window " \
                                                      "(#{@connection_receive_window})")
        return
      end
      @connection_receive_window -= length
      if discarded?(stream_id)
        # Ignored after our final GOAWAY: no answer, no reset counted.
        credit_connection(length)
        return
      end
      if frame.data.empty? && !frame.end_stream?
        count_control_frame
        return if @terminated
      end
      unless stream && stream.remote_open?
        # The bytes never reach the application, so the connection gets
        # them back at once (section 6.9).
        credit_connection(length)
        answer_frame_on_closed_stream(stream_id, stream, "DATA")
        return
      end
      if length > stream.receive_window
        credit_connection(length)
        stream_error(stream_id, ErrorCode::FlowControlError,
          "DATA of #{length} bytes is over stream #{stream_id}'s window (#{stream.receive_window})")
        return
      end
      stream.receive_window -= length
      stream.unacknowledged_bytes += length
      padding = length - frame.data.size
      acknowledge(stream, padding) if padding > 0
      unless stream.final_headers_received?
        stream_error(stream_id, ErrorCode::ProtocolError, "DATA on stream #{stream_id} before its headers")
        return
      end
      stream.received_content_bytes += frame.data.size
      if violation = content_length_violation(stream, frame.end_stream?)
        stream_error(stream_id, ErrorCode::ProtocolError, violation)
        return
      end
      emit DataReceived.new(stream_id, frame.data, length.to_i32, frame.end_stream?)
      remote_ended(stream) if frame.end_stream?
    end

    # Answers DATA (or a header block) on a stream that is half-closed
    # (remote) or closed (section 5.1).
    private def answer_frame_on_closed_stream(stream_id : Int32, stream : Stream?, kind : String) : Nil
      if stream
        stream_error(stream_id, ErrorCode::StreamClosed, "#{kind} on half-closed stream #{stream_id}")
        return
      end
      case @closed_streams[stream_id]?
      when ClosedBy::LocalReset
        # In flight when we reset the stream: ignored. A header block was
        # still decoded, so it counts as a control frame.
        count_control_frame if kind == "HEADERS"
      when ClosedBy::EndStream
        if kind == "DATA"
          stream_error(stream_id, ErrorCode::StreamClosed, "DATA on closed stream #{stream_id}")
        else
          connection_error(ErrorCode::StreamClosed, "#{kind} on closed stream #{stream_id}")
        end
      when ClosedBy::RemoteReset
        stream_error(stream_id, ErrorCode::StreamClosed, "#{kind} on stream #{stream_id} after its RST_STREAM")
      else
        if kind == "DATA"
          stream_error(stream_id, ErrorCode::StreamClosed, "DATA on closed stream #{stream_id}")
        else
          connection_error(ErrorCode::ProtocolError, "#{kind} on stream #{stream_id}, below a stream already opened")
        end
      end
    end

    private def handle_headers(frame : HeadersFrame, forced_error : ErrorCode?) : Nil
      stream_id = frame.stream_id.to_i32
      if frame.end_headers?
        complete_header_block(stream_id, frame.field_block, frame.end_stream?, forced_error)
      else
        buffer = IO::Memory.new
        buffer.write(frame.field_block)
        @block_buffer = buffer
        @block_stream_id = stream_id
        @block_end_stream = frame.end_stream?
        @block_error = forced_error
      end
    end

    private def handle_continuation(frame : ContinuationFrame) : Nil
      buffer = @block_buffer
      # The parser only passes CONTINUATION frames inside a header block.
      return unless buffer
      buffer.write(frame.field_block)
      return unless frame.end_headers?
      @block_buffer = nil
      complete_header_block(@block_stream_id, buffer.to_slice, @block_end_stream, @block_error)
    end

    private def complete_header_block(stream_id : Int32, block : Bytes, end_stream : Bool,
                                      forced_error : ErrorCode?) : Nil
      list_of_headers = [] of HPACK::Header
      too_large = false
      begin
        @decoder.decode(block) { |header| list_of_headers << header }
      rescue error : HPACK::DecodeLimitError
        unless error.table_intact?
          connection_error(ErrorCode::EnhanceYourCalm, error.detail)
          return
        end
        too_large = true
      rescue error : HPACK::DecodingError
        connection_error(ErrorCode::CompressionError, error.detail)
        return
      rescue error : Amber::Mica::WorkBudgetExceededError
        connection_error(ErrorCode::EnhanceYourCalm, error.detail)
        return
      end
      if stream = @streams[stream_id]?
        receive_headers_on_stream(stream, list_of_headers, end_stream, too_large, forced_error)
        return
      end
      if discarded?(stream_id)
        # Ignored after our final GOAWAY; decoded to keep the table in step.
        count_control_frame
        return
      end
      unless idle?(stream_id)
        answer_frame_on_closed_stream(stream_id, nil, "HEADERS")
        return
      end
      if !peer_initiated?(stream_id) || @role.client?
        # A client never opens our parity of ids, and with push off a
        # server opens no stream with HEADERS.
        connection_error(ErrorCode::ProtocolError, "HEADERS opens stream #{stream_id}, which the peer may not open")
        return
      end
      open_peer_stream(stream_id, list_of_headers, end_stream, too_large, forced_error)
    end

    # A request opens a stream (server side).
    private def open_peer_stream(stream_id : Int32, list_of_headers : Array(HPACK::Header), end_stream : Bool,
                                 too_large : Bool, forced_error : ErrorCode?) : Nil
      @highest_peer_stream_id = stream_id
      # After our final GOAWAY new streams are ignored (section 6.8); the
      # block was still decoded, so it counts as a control frame.
      if stream_id > @goaway_last_stream_id
        count_control_frame
        return
      end
      @peer_streams_opened += 1
      @streams_opened_in_window += 1
      if @peer_streams_opened >= @limits.max_streams_per_connection
        send_final_goaway(stream_id)
      end
      if forced_error
        new_stream_error(stream_id, forced_error, "Malformed HEADERS on stream #{stream_id}")
        return
      end
      if @streams.size >= @limits.max_concurrent_streams
        new_stream_error(stream_id, ErrorCode::RefusedStream,
          "Stream #{stream_id} is over SETTINGS_MAX_CONCURRENT_STREAMS (#{@limits.max_concurrent_streams})")
        return
      end
      stream = Stream.new(stream_id, end_stream ? StreamState::HalfClosedRemote : StreamState::Open,
        @peer_initial_window_size.to_i64, @local_initial_window_size)
      if too_large
        answer_oversized_request(stream)
        return
      end
      result = FieldRules.check_request(list_of_headers)
      if violation = result.violation
        new_stream_error(stream_id, ErrorCode::ProtocolError, violation)
        return
      end
      content_length = result.content_length
      if end_stream && content_length && content_length != 0
        new_stream_error(stream_id, ErrorCode::ProtocolError,
          "Request ends with its headers but declares content-length #{content_length}")
        return
      end
      stream.expected_content_length = content_length
      stream.final_headers_received = true
      @streams[stream_id] = stream
      emit RequestReceived.new(stream_id, list_of_headers, end_stream)
      if priority = list_of_headers.find { |header| header.name == "priority" }
        urgency, incremental = FieldRules.parse_priority(priority.value)
        emit PriorityUpdated.new(stream_id, urgency, incremental)
      end
      emit StreamEnded.new(stream_id) if end_stream
    end

    # A request header list over the decoder's limit (an HPACK bomb, or
    # just too many fields) is answered 431 (section 10.5.1), and a
    # request still sending is then reset with NO_ERROR (section 8.1).
    private def answer_oversized_request(stream : Stream) : Nil
      @streams[stream.id] = stream
      write_header_block(stream.id, [HPACK::Header.new(":status", "431")], true)
      stream.final_headers_sent = true
      if stream.remote_open?
        queue_response(RstStreamFrame.new(stream.id.to_u32, ErrorCode::NoError))
        close_stream(stream, ClosedBy::LocalReset)
      else
        close_stream(stream, ClosedBy::EndStream)
      end
      emit StreamReset.new(stream.id, ErrorCode::NoError, false)
      count_reset
    end

    # A header block on a stream that is already open: trailers, or on a
    # client the response.
    private def receive_headers_on_stream(stream : Stream, list_of_headers : Array(HPACK::Header), end_stream : Bool,
                                          too_large : Bool, forced_error : ErrorCode?) : Nil
      stream_id = stream.id
      unless stream.remote_open?
        answer_frame_on_closed_stream(stream_id, stream, "HEADERS")
        return
      end
      if forced_error
        stream_error(stream_id, forced_error, "Malformed HEADERS on stream #{stream_id}")
        return
      end
      if too_large
        stream_error(stream_id, ErrorCode::EnhanceYourCalm, "Header list on stream #{stream_id} is over the limit")
        return
      end
      if !stream.final_headers_received?
        receive_response(stream, list_of_headers, end_stream)
        return
      end
      unless end_stream
        stream_error(stream_id, ErrorCode::ProtocolError, "Trailers on stream #{stream_id} do not end the stream")
        return
      end
      if violation = FieldRules.check_trailers(list_of_headers).violation || content_length_violation(stream, true)
        stream_error(stream_id, ErrorCode::ProtocolError, violation)
        return
      end
      emit TrailersReceived.new(stream_id, list_of_headers)
      remote_ended(stream)
    end

    # A response header block (client side).
    private def receive_response(stream : Stream, list_of_headers : Array(HPACK::Header), end_stream : Bool) : Nil
      stream_id = stream.id
      result = FieldRules.check_response(list_of_headers)
      if violation = result.violation
        stream_error(stream_id, ErrorCode::ProtocolError, violation)
        return
      end
      status = list_of_headers.first.value
      if status.starts_with?('1')
        if status == "101" || end_stream
          stream_error(stream_id, ErrorCode::ProtocolError, "Informational response #{status} is not allowed here")
          return
        end
        emit InformationalResponseReceived.new(stream_id, list_of_headers)
        return
      end
      stream.final_headers_received = true
      stream.expected_content_length = result.content_length
      stream.content_length_unchecked = true if status == "304" || stream.request_method == "HEAD"
      if violation = content_length_violation(stream, end_stream)
        stream_error(stream_id, ErrorCode::ProtocolError, violation)
        return
      end
      emit ResponseReceived.new(stream_id, list_of_headers, end_stream)
      remote_ended(stream) if end_stream
    end

    private def handle_rst_stream(frame : RstStreamFrame) : Nil
      stream_id = frame.stream_id.to_i32
      if stream = @streams[stream_id]?
        # A server's NO_ERROR after it finished its response asks the client
        # to stop sending (section 8.1): a normal ending, not a reset to
        # count. A server counts every reset a client sends, whatever its
        # code, or HEADERS+END_STREAM then RST_STREAM(NO_ERROR) would be
        # Rapid Reset that is never counted.
        countable = !(@role.client? && frame.error_code_value == ErrorCode::NoError.value && !stream.remote_open?)
        close_stream(stream, ClosedBy::RemoteReset)
        code = frame.error_code || ErrorCode::InternalError
        emit StreamReset.new(stream_id, code, true, frame.error_code_value)
        count_reset if countable
      elsif idle?(stream_id)
        connection_error(ErrorCode::ProtocolError, "RST_STREAM on idle stream #{stream_id}")
      end
      # A reset of a stream that is already closed (or ignored after our
      # final GOAWAY) changes nothing and is not counted.
    end

    private def handle_settings(frame : SettingsFrame) : Nil
      count_control_frame
      return if @terminated
      if frame.ack?
        list_of_settings = @list_of_unacknowledged_settings.shift?
        # An acknowledgment of nothing is ignored.
        return unless list_of_settings
        apply_acknowledged_settings(list_of_settings)
        emit SettingsAcknowledged.new(list_of_settings)
        return
      end
      @settings_received = true
      window_before = @peer_initial_window_size
      frame.list_of_settings.each do |setting|
        apply_peer_setting(setting)
        return if @terminated
      end
      queue_response(SettingsFrame.new(ack: true))
      emit SettingsChanged.new(frame.list_of_settings)
      delta = @peer_initial_window_size - window_before
      if delta > 0
        @streams.each_value do |stream|
          emit WindowUpdated.new(stream.id, delta) if stream.local_open?
        end
      end
    end

    private def apply_peer_setting(setting : Setting) : Nil
      value = setting.value
      case setting.id
      when .header_table_size?
        size = Math.min(value, MAX_ENCODER_TABLE_SIZE.to_u32).to_i32
        @encoder.max_table_size = size unless size == @encoder.max_table_size
      when .enable_push?
        if @role.client? && value == 1
          connection_error(ErrorCode::ProtocolError, "A server sent SETTINGS_ENABLE_PUSH 1")
        end
      when .max_concurrent_streams?
        @peer_max_concurrent_streams = value
      when .initial_window_size?
        delta = value.to_i64 - @peer_initial_window_size
        if delta > 0 && (stream = @streams.each_value.max_by?(&.send_window)) && stream.send_window + delta > MAX_WINDOW_SIZE
          connection_error(ErrorCode::FlowControlError,
            "SETTINGS_INITIAL_WINDOW_SIZE of #{value} takes stream #{stream.id}'s window over 2^31-1")
          return
        end
        @streams.each_value { |each_stream| each_stream.send_window += delta }
        @peer_initial_window_size = value.to_i32
      when .max_frame_size?
        @peer_max_frame_size = value.to_i32
      when .max_header_list_size?
        @peer_max_header_list_size = value
      when .enable_connect_protocol?
        @peer_enable_connect_protocol = value == 1
      else
        # SETTINGS_NO_RFC7540_PRIORITIES needs no action: Mica ignores
        # RFC 7540 priorities either way.
      end
    end

    private def handle_ping(frame : PingFrame) : Nil
      count_control_frame
      return if @terminated
      opaque = Bytes.new(8)
      IO::ByteFormat::BigEndian.encode(frame.opaque_data, opaque)
      if frame.ack?
        emit PingAcknowledged.new(opaque)
      else
        queue_response(PingFrame.new(frame.opaque_data, ack: true))
        emit PingReceived.new(opaque)
      end
    end

    private def handle_goaway(frame : GoawayFrame) : Nil
      count_control_frame
      return if @terminated
      last = frame.last_stream_id.to_i32
      earlier = @peer_goaway_last_stream_id
      # The last stream id may only go down (section 6.8).
      last = earlier if earlier && earlier < last
      changed = earlier.nil? || last < earlier || frame.error_code_value != @peer_goaway_error_code_value
      @peer_goaway_last_stream_id = last
      @peer_goaway_error_code_value = frame.error_code_value
      return unless changed
      code = frame.error_code || ErrorCode::InternalError
      emit ConnectionTerminated.new(code, last, frame.debug_data, true, frame.error_code_value)
      return unless earlier.nil? || last < earlier
      # Our streams above the last id were never processed: safe to retry.
      list_of_refused_ids = [] of Int32
      @streams.each_key do |stream_id|
        list_of_refused_ids << stream_id unless peer_initiated?(stream_id) || stream_id <= last
      end
      list_of_refused_ids.each do |stream_id|
        if stream = @streams[stream_id]?
          close_stream(stream, ClosedBy::RemoteReset)
          emit StreamReset.new(stream_id, ErrorCode::RefusedStream, true)
        end
      end
    end

    private def handle_window_update(frame : WindowUpdateFrame) : Nil
      stream_id = frame.stream_id.to_i32
      increment = frame.increment.to_i64
      if stream_id == 0
        if @connection_send_window + increment > MAX_WINDOW_SIZE
          connection_error(ErrorCode::FlowControlError, "WINDOW_UPDATE takes the connection window over 2^31-1")
          return
        end
        @connection_send_window += increment
        emit WindowUpdated.new(0, increment.to_i32)
      elsif stream = @streams[stream_id]?
        if stream.send_window + increment > MAX_WINDOW_SIZE
          stream_error(stream_id, ErrorCode::FlowControlError,
            "WINDOW_UPDATE takes stream #{stream_id}'s window over 2^31-1")
          return
        end
        stream.send_window += increment
        emit WindowUpdated.new(stream_id, increment.to_i32) if stream.local_open?
      elsif idle?(stream_id)
        connection_error(ErrorCode::ProtocolError, "WINDOW_UPDATE on idle stream #{stream_id}")
      end
      # On a closed stream it is ignored (section 6.9).
    end

    # --- Stream bookkeeping ---

    private def peer_initiated?(stream_id : Int32) : Bool
      @role.server? ? stream_id.odd? : stream_id.even?
    end

    # Returns true for a peer stream opened after our final GOAWAY: its
    # frames are ignored (section 6.8), with no answer and no count.
    private def discarded?(stream_id : Int32) : Bool
      peer_initiated?(stream_id) && @goaway_last_stream_id < stream_id <= @highest_peer_stream_id &&
        !@streams.has_key?(stream_id)
    end

    # Returns true for a stream id no side has used yet.
    private def idle?(stream_id : Int32) : Bool
      return false if stream_id <= 0
      if peer_initiated?(stream_id)
        stream_id > @highest_peer_stream_id
      else
        stream_id > @highest_local_stream_id
      end
    end

    private def open_local_stream(stream_id : Int32, list_of_headers : Array(HPACK::Header), end_stream : Bool) : Nil
      unless @role.client? && !peer_initiated?(stream_id) && idle?(stream_id)
        raise StreamClosedError.new("Stream #{stream_id} is not open, and this side cannot open it")
      end
      if @goaway_phase.final? || @peer_goaway_last_stream_id
        raise ConnectionClosedError.new("GOAWAY was sent or received; no new streams")
      end
      if (allowed = @peer_max_concurrent_streams) && @streams.size >= allowed
        raise ConnectionStateError.new("The peer allows #{allowed} concurrent streams")
      end
      @highest_local_stream_id = stream_id
      @streams_opened_in_window += 1
      stream = Stream.new(stream_id, end_stream ? StreamState::HalfClosedLocal : StreamState::Open,
        @peer_initial_window_size.to_i64, @local_initial_window_size)
      stream.final_headers_sent = true
      if method = list_of_headers.find { |header| header.name == ":method" }
        stream.request_method = method.value
      end
      @streams[stream_id] = stream
      write_header_block(stream_id, list_of_headers, end_stream)
    end

    private def sendable_stream(stream_id : Int32) : Stream
      stream = @streams[stream_id]?
      raise StreamClosedError.new("Stream #{stream_id} is closed for sending") unless stream && stream.local_open?
      stream
    end

    private def flow_control_window(stream : Stream) : Int64
      Math.max(Math.min(stream.send_window, @connection_send_window), 0_i64)
    end

    private def remote_ended(stream : Stream) : Nil
      emit StreamEnded.new(stream.id)
      if stream.state.open?
        stream.state = StreamState::HalfClosedRemote
      else
        close_stream(stream, ClosedBy::EndStream)
      end
    end

    private def local_ended(stream : Stream) : Nil
      if stream.state.open?
        stream.state = StreamState::HalfClosedLocal
      else
        close_stream(stream, ClosedBy::EndStream)
      end
    end

    private def close_stream(stream : Stream, closed_by : ClosedBy) : Nil
      stream.state = StreamState::Closed
      @streams.delete(stream.id)
      remember_closed(stream.id, closed_by)
      unacknowledged = stream.unacknowledged_bytes
      return if unacknowledged == 0
      if closed_by.end_stream?
        # The application may still acknowledge a body it is reading.
        @closed_unacknowledged[stream.id] = unacknowledged
        if @closed_unacknowledged.size > CLOSED_STREAMS_KEPT
          oldest_id, oldest_bytes = @closed_unacknowledged.first
          @closed_unacknowledged.delete(oldest_id)
          credit_connection(oldest_bytes)
        end
      else
        credit_connection(unacknowledged)
      end
    end

    private def remember_closed(stream_id : Int32, closed_by : ClosedBy) : Nil
      @closed_streams[stream_id] = closed_by
      @closed_streams.delete(@closed_streams.first_key) if @closed_streams.size > CLOSED_STREAMS_KEPT
    end

    # A stream error the core found: RST_STREAM, a `StreamReset` for a
    # stream the application knows, and a count toward the reset limit.
    private def stream_error(stream_id : Int32, error_code : ErrorCode, detail : String) : Nil
      queue_response(RstStreamFrame.new(stream_id.to_u32, error_code))
      if stream = @streams[stream_id]?
        close_stream(stream, ClosedBy::LocalReset)
        emit StreamReset.new(stream_id, error_code, false)
      end
      count_reset
    end

    # A stream error on the HEADERS that opened the stream.
    private def new_stream_error(stream_id : Int32, error_code : ErrorCode, detail : String) : Nil
      queue_response(RstStreamFrame.new(stream_id.to_u32, error_code))
      remember_closed(stream_id, ClosedBy::LocalReset)
      emit StreamReset.new(stream_id, error_code, false)
      count_reset
    end

    private def content_length_violation(stream : Stream, end_stream : Bool) : String?
      expected = stream.expected_content_length
      return nil if expected.nil? || stream.content_length_unchecked?
      received = stream.received_content_bytes
      if received > expected || (end_stream && received != expected)
        "Stream #{stream.id} declared content-length #{expected} and carried #{received} DATA bytes"
      end
    end

    # --- Flow control we grant ---

    private def acknowledge(stream : Stream, byte_count : Int64) : Nil
      credit = Math.min(byte_count, stream.unacknowledged_bytes)
      return if credit <= 0
      stream.unacknowledged_bytes -= credit
      credit_connection(credit)
      return unless stream.remote_open?
      stream.pending_credit += credit
      if stream.pending_credit >= Math.max(@limits.initial_window_size // 2, 1)
        queue_frame(WindowUpdateFrame.new(stream.id.to_u32, stream.pending_credit.to_u32))
        stream.receive_window += stream.pending_credit
        stream.pending_credit = 0_i64
      end
    end

    private def credit_connection(byte_count : Int64) : Nil
      return if byte_count <= 0
      @connection_pending_credit += byte_count
      if @connection_pending_credit >= Math.max(@limits.connection_window_size // 2, 1)
        queue_frame(WindowUpdateFrame.new(0_u32, @connection_pending_credit.to_u32))
        @connection_receive_window += @connection_pending_credit
        @connection_pending_credit = 0_i64
      end
    end

    # --- SETTINGS we send ---

    private def initial_settings : Array(Setting)
      list_of_settings = [] of Setting
      table_bytes = @limits.hpack_limits.max_table_bytes
      if table_bytes != HPACK::DEFAULT_TABLE_SIZE
        list_of_settings << Setting.new(SettingId::HeaderTableSize, table_bytes.to_u32)
      end
      list_of_settings << Setting.new(SettingId::EnablePush, 0_u32) if @role.client?
      list_of_settings << Setting.new(SettingId::MaxConcurrentStreams, @limits.max_concurrent_streams.to_u32)
      if @limits.initial_window_size != DEFAULT_WINDOW_SIZE
        list_of_settings << Setting.new(SettingId::InitialWindowSize, @limits.initial_window_size.to_u32)
      end
      if @limits.frame_limits.max_frame_size != DEFAULT_MAX_FRAME_SIZE
        list_of_settings << Setting.new(SettingId::MaxFrameSize, @limits.frame_limits.max_frame_size.to_u32)
      end
      list_of_settings << Setting.new(SettingId::MaxHeaderListSize, @limits.max_header_list_bytes.to_u32)
      list_of_settings
    end

    # Queues our SETTINGS. A raise applies at once, since the peer may use
    # it as soon as it reads the frame; a cut waits for the acknowledgment.
    private def send_settings(list_of_settings : Array(Setting)) : Nil
      queue_frame(SettingsFrame.new(list_of_settings))
      @list_of_unacknowledged_settings << list_of_settings
      list_of_settings.each do |setting|
        case setting.id
        when .header_table_size?
          size = setting.value.to_i32
          @decoder.max_table_size = size if size > @decoder.max_table_size
        when .initial_window_size?
          size = setting.value.to_i64
          adjust_local_initial_window(size) if size > @local_initial_window_size
        end
      end
    end

    private def apply_acknowledged_settings(list_of_settings : Array(Setting)) : Nil
      list_of_settings.each do |setting|
        case setting.id
        when .header_table_size?
          size = setting.value.to_i32
          @decoder.max_table_size = size if size < @decoder.max_table_size
        when .initial_window_size?
          size = setting.value.to_i64
          adjust_local_initial_window(size) if size < @local_initial_window_size
        end
      end
    end

    private def adjust_local_initial_window(size : Int64) : Nil
      delta = size - @local_initial_window_size
      @streams.each_value { |stream| stream.receive_window += delta }
      @local_initial_window_size = size
    end

    # --- GOAWAY and errors ---

    private def send_final_goaway(last_stream_id : Int32) : Nil
      return if @goaway_phase.final?
      queue_frame(GoawayFrame.new(last_stream_id.to_u32, ErrorCode::NoError))
      @goaway_phase = GoawayPhase::Final
      @goaway_last_stream_id = last_stream_id
    end

    # A connection error: GOAWAY with *error_code*, `ConnectionTerminated`,
    # and no more events.
    private def connection_error(error_code : ErrorCode, detail : String) : Nil
      return if @terminated
      debug_data = detail.to_slice
      debug_data = debug_data[0, MAX_DEBUG_DATA_BYTES] if debug_data.size > MAX_DEBUG_DATA_BYTES
      queue_frame(GoawayFrame.new(@highest_peer_stream_id.to_u32, error_code, debug_data))
      @goaway_phase = GoawayPhase::Final
      @goaway_last_stream_id = @highest_peer_stream_id
      @events << ConnectionTerminated.new(error_code, @highest_peer_stream_id, debug_data, false)
      @terminated = true
    end

    private def check_not_terminated : Nil
      raise ConnectionClosedError.new("The connection ended with an error") if @terminated
    end

    # --- Abuse counters ---

    private def count_frame : Nil
      @frames_in_window += 1
      restart_window if !@clock_driven && @frames_in_window >= @limits.abuse_window_frames
    end

    private def restart_window : Nil
      @frames_in_window = 0
      @resets_in_window = 0
      @streams_opened_in_window = 0
      @control_frames_in_window = 0
    end

    private def count_reset : Nil
      @resets_in_window += 1
      if @resets_in_window > @limits.max_resets_per_window
        connection_error(ErrorCode::EnhanceYourCalm, "More than #{@limits.max_resets_per_window} stream resets in a window")
      elsif @resets_in_window > @limits.reset_ratio_floor && @resets_in_window * 2 > @streams_opened_in_window
        connection_error(ErrorCode::EnhanceYourCalm,
          "#{@resets_in_window} stream resets for #{@streams_opened_in_window} streams opened in a window")
      end
    end

    private def count_control_frame : Nil
      @control_frames_in_window += 1
      if @control_frames_in_window > @limits.max_control_frames_per_window
        connection_error(ErrorCode::EnhanceYourCalm,
          "More than #{@limits.max_control_frames_per_window} control frames in a window")
      end
    end

    private def check_response_bytes : Nil
      if @response_bytes_pending > @limits.max_outbound_queue_bytes
        connection_error(ErrorCode::EnhanceYourCalm,
          "The peer left #{@response_bytes_pending} bytes of answers unread")
      end
    end

    # --- Output ---

    private def emit(event : Event) : Nil
      @events << event unless @terminated
    end

    private def queue_frame(frame : Frame) : Nil
      frame.write(@outbound, max_frame_size: @peer_max_frame_size)
    end

    # Queues a frame the core sends in answer to the peer, which counts
    # toward the unread-answers cap.
    private def queue_response(frame : Frame) : Nil
      return if @terminated
      @response_bytes_pending += FRAME_HEADER_SIZE + frame.payload_size
      queue_frame(frame)
    end

    private def write_header_block(stream_id : Int32, list_of_headers : Array(HPACK::Header), end_stream : Bool) : Nil
      block = @encoder.encode(list_of_headers)
      size = @peer_max_frame_size
      if block.size <= size
        queue_frame(HeadersFrame.new(stream_id.to_u32, block, end_stream: end_stream, end_headers: true))
        return
      end
      queue_frame(HeadersFrame.new(stream_id.to_u32, block[0, size], end_stream: end_stream, end_headers: false))
      offset = size
      while offset < block.size
        chunk = Math.min(size, block.size - offset)
        queue_frame(ContinuationFrame.new(stream_id.to_u32, block[offset, chunk],
          end_headers: offset + chunk == block.size))
        offset += chunk
      end
    end

    private def informational_status?(list_of_headers : Array(HPACK::Header)) : Bool
      status = list_of_headers.find { |header| header.name == ":status" }
      !status.nil? && status.value.starts_with?('1')
    end

    # Returns *list_of_headers* with lowercase names and without the
    # connection-specific fields HTTP/2 forbids (section 8.2.2).
    private def outbound_headers(list_of_headers : Array(HPACK::Header)) : Array(HPACK::Header)
      return list_of_headers if list_of_headers.all? { |header| sendable_as_is?(header) }
      list_of_headers.compact_map do |header|
        name = header.name.downcase
        next if FieldRules::CONNECTION_SPECIFIC_NAMES.includes?(name)
        next if name == "te" && header.value != "trailers"
        name == header.name ? header : header.copy_with(name: name)
      end
    end

    private def sendable_as_is?(header : HPACK::Header) : Bool
      name = header.name
      return false if name.each_byte.any? { |byte| 0x41 <= byte <= 0x5a }
      return false if FieldRules::CONNECTION_SPECIFIC_NAMES.includes?(name)
      !(name == "te" && header.value != "trailers")
    end
  end
end
