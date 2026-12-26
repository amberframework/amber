require "socket"
require "mica/http2"

# A small HTTP/2 client for the specs, written frame by frame on the
# Mica shard's frame codec and HPACK, so a spec controls exactly what the
# server receives: when PINGs are answered, whether flow-control windows
# open, and what is sent between two GOAWAYs.
#
# A fiber reads the connection; each stream's result is waited for with
# `#response`.
#
# ```
# client = HTTP2TestClient.new(TCPSocket.new("127.0.0.1", port))
# stream_id = client.send_request("GET", "/hello")
# client.response(stream_id).body_text # => "hello"
# ```
class HTTP2TestClient
  alias H2 = ::Mica::HTTP2
  alias HPACK = ::Mica::HPACK

  # What arrived on one stream.
  class StreamResult
    getter list_of_headers = [] of HPACK::Header
    getter body = IO::Memory.new
    property reset_code : UInt32? = nil
    property? has_ended = false
    # How many DATA frames arrived on the stream, empty ones included.
    property count_of_data_frames = 0_u32
    # Whether END_STREAM came on a header block, not on a DATA frame.
    property? ended_by_headers = false
    getter finished = Channel(Nil).new(1)
    # Receives once for each informational (1xx) header block.
    getter informational_received = Channel(Nil).new(4)

    def status : Int32
      field = list_of_headers.find { |header| header.name == ":status" }
      field ? field.value.to_i : 0
    end

    # Returns every `:status` received, informational ones first.
    def list_of_statuses : Array(Int32)
      list_of_headers.select { |header| header.name == ":status" }.map(&.value.to_i)
    end

    # Returns the value of the first field named *name*, or nil.
    def header(name : String) : String?
      list_of_headers.find { |header| header.name == name }.try &.value
    end

    def body_text : String
      String.new(body.to_slice)
    end

    protected def finish : Nil
      select
      when finished.send(nil)
      else
      end
    end
  end

  # Raised when a stream does not finish in time.
  class Timeout < Exception
  end

  getter list_of_goaways = [] of H2::GoawayFrame
  getter list_of_unanswered_pings = [] of UInt64
  getter goaway_received = Channel(H2::GoawayFrame).new(8)
  # Every SETTINGS parameter the server sent, in order.
  getter list_of_peer_settings = [] of H2::Setting
  # Receives once for each SETTINGS frame (not acknowledgments) the server sent.
  getter settings_received = Channel(Nil).new(8)
  # PING acknowledgments received from the server.
  getter ping_acknowledgment_count = Atomic(Int32).new(0)
  # WINDOW_UPDATE frames received, the connection's and every stream's.
  getter count_of_window_updates_received = Atomic(Int32).new(0)
  # DATA bytes received on all streams.
  getter received_data_bytesize = Atomic(Int32).new(0)
  # Whether the server's PINGs are answered as they arrive.
  property? answers_pings = true
  # Whether DATA received is credited back with WINDOW_UPDATE.
  property? opens_windows = true
  # Whether this side closes once the server closes its side, as a browser
  # does; a client that keeps its socket open leaves the server's lingering
  # close to wait.
  property? closes_when_server_closes = true
  getter? is_closed = false

  @streams = {} of Int32 => StreamResult
  @streams_lock = Mutex.new
  @write_lock = Mutex.new
  @next_stream_id = 1
  @open_block = IO::Memory.new
  @open_block_stream_id = 0
  @open_block_ends_stream = false
  @closed = Channel(Nil).new(1)
  # Send windows, which the server's SETTINGS and WINDOW_UPDATEs open.
  @window_lock = Mutex.new
  @connection_send_window = 65_535_i64
  @peer_initial_window = 65_535_i64
  @stream_send_windows = {} of Int32 => Int64
  @window_opened = Channel(Nil).new(1)

  def initialize(@io : IO, initial_window_size : Int32 = 65_535, sends_preface : Bool = true)
    @parser = H2::FrameParser.new(limits: H2::FrameLimits::CLIENT, expect_preface: false)
    @decoder = HPACK::Decoder.new(limits: HPACK::DecodeLimits::CLIENT)
    @encoder = HPACK::Encoder.new
    if sends_preface
      list_of_settings = [H2::Setting.new(H2::SettingId::EnablePush, 0_u32),
                          H2::Setting.new(H2::SettingId::InitialWindowSize, initial_window_size.to_u32)]
      write_bytes(H2::PREFACE)
      write_frame(H2::SettingsFrame.new(list_of_settings))
    end
    spawn(name: "http2 test client reader") { read_frames }
  end

  # Sends a request and returns its stream id. A *body* goes out as DATA
  # frames of at most 16 KiB, the last with END_STREAM, as the server's
  # flow-control windows allow. With *sends_body_later* the HEADERS frame
  # leaves the stream open for a body sent with `#send_body`. Set *sends_path*
  # to false to exercise the peer's handling of a missing `:path` field, and
  # *sends_scheme* or *sends_authority* for the other two.
  def send_request(method : String, path : String, list_of_fields : Array({String, String}) = [] of {String, String},
                   body : Bytes? = nil, authority : String = "localhost", scheme : String = "http",
                   sends_body_later : Bool = false, sends_path : Bool = true,
                   sends_scheme : Bool = true, sends_authority : Bool = true) : Int32
    stream_id = 0
    @write_lock.synchronize do
      stream_id = @next_stream_id
      @next_stream_id += 2
      @streams_lock.synchronize { @streams[stream_id] = StreamResult.new }
      list_of_headers = [HPACK::Header.new(":method", method)]
      list_of_headers << HPACK::Header.new(":scheme", scheme) if sends_scheme
      list_of_headers << HPACK::Header.new(":authority", authority) if sends_authority
      list_of_headers << HPACK::Header.new(":path", path) if sends_path
      list_of_fields.each { |(name, value)| list_of_headers << HPACK::Header.new(name, value) }
      block = @encoder.encode(list_of_headers)
      @window_lock.synchronize { @stream_send_windows[stream_id] = @peer_initial_window }
      @io.write(H2::HeadersFrame.new(stream_id.to_u32, block, end_stream: body.nil? && !sends_body_later, end_headers: true).to_slice(max_frame_size: 16_384))
      @io.flush
    end
    send_body(stream_id, body) if body
    stream_id
  end

  # Sends a request whose HEADERS frame and one DATA frame carrying *body*
  # with END_STREAM are encoded into one buffer and written at once, so the
  # server reads the whole request together; returns the stream id. *body*
  # fits in one frame and the initial windows.
  def send_request_with_body_at_once(method : String, path : String, list_of_fields : Array({String, String}), body : Bytes) : Int32
    stream_id = 0
    @write_lock.synchronize do
      stream_id = @next_stream_id
      @next_stream_id += 2
      @streams_lock.synchronize { @streams[stream_id] = StreamResult.new }
      list_of_headers = [HPACK::Header.new(":method", method), HPACK::Header.new(":scheme", "http"),
                         HPACK::Header.new(":authority", "localhost"), HPACK::Header.new(":path", path)]
      list_of_fields.each { |(name, value)| list_of_headers << HPACK::Header.new(name, value) }
      block = @encoder.encode(list_of_headers)
      @window_lock.synchronize do
        @stream_send_windows[stream_id] = @peer_initial_window - body.size
        @connection_send_window -= body.size
      end
      both_frames = IO::Memory.new
      both_frames.write(H2::HeadersFrame.new(stream_id.to_u32, block, end_stream: false, end_headers: true).to_slice(max_frame_size: 16_384))
      both_frames.write(H2::DataFrame.new(stream_id.to_u32, body, end_stream: true).to_slice(max_frame_size: 16_384))
      @io.write(both_frames.to_slice)
      @io.flush
    end
    stream_id
  end

  # Encodes the HEADERS frame of a request without sending it, for a spec
  # that writes it with other frames at once (`#write_bytes`); returns the
  # stream id and the frame. END_STREAM is set unless *sends_body_later*.
  # Write the frame before any other request goes out: the encoder's
  # header table assumes the server decodes the frames in this order.
  def encode_request(method : String, path : String, list_of_fields : Array({String, String}) = [] of {String, String},
                     sends_body_later : Bool = false) : {Int32, Bytes}
    @write_lock.synchronize do
      stream_id = @next_stream_id
      @next_stream_id += 2
      @streams_lock.synchronize { @streams[stream_id] = StreamResult.new }
      list_of_headers = [HPACK::Header.new(":method", method), HPACK::Header.new(":scheme", "http"),
                         HPACK::Header.new(":authority", "localhost"), HPACK::Header.new(":path", path)]
      list_of_fields.each { |(name, value)| list_of_headers << HPACK::Header.new(name, value) }
      block = @encoder.encode(list_of_headers)
      @window_lock.synchronize { @stream_send_windows[stream_id] = @peer_initial_window }
      {stream_id, H2::HeadersFrame.new(stream_id.to_u32, block, end_stream: !sends_body_later, end_headers: true).to_slice(max_frame_size: 16_384)}
    end
  end

  # Sends a GET for *path* and an RST_STREAM CANCEL for it, encoded into
  # one buffer and written at once, as a Rapid Reset client does; returns
  # the stream id.
  def send_request_and_reset(path : String) : Int32
    stream_id = 0
    @write_lock.synchronize do
      stream_id = @next_stream_id
      @next_stream_id += 2
      @streams_lock.synchronize { @streams[stream_id] = StreamResult.new }
      list_of_headers = [HPACK::Header.new(":method", "GET"), HPACK::Header.new(":scheme", "http"),
                         HPACK::Header.new(":authority", "localhost"), HPACK::Header.new(":path", path)]
      block = @encoder.encode(list_of_headers)
      both_frames = IO::Memory.new
      both_frames.write(H2::HeadersFrame.new(stream_id.to_u32, block, end_stream: true, end_headers: true).to_slice(max_frame_size: 16_384))
      both_frames.write(H2::RstStreamFrame.new(stream_id.to_u32, H2::ErrorCode::Cancel).to_slice(max_frame_size: 16_384))
      @io.write(both_frames.to_slice)
      @io.flush
    end
    stream_id
  end

  # Resets *stream_id* with *error_code*.
  def send_reset(stream_id : Int32, error_code : H2::ErrorCode = H2::ErrorCode::Cancel) : Nil
    write_frame(H2::RstStreamFrame.new(stream_id.to_u32, error_code))
  end

  # Sends *body* on *stream_id* as DATA frames of at most 16 KiB, the last
  # with END_STREAM unless *ends_stream* is false, waiting whenever the
  # server's windows are spent. Each wait ends on close or after five
  # seconds without progress, even if other streams keep receiving credit.
  def send_body(stream_id : Int32, body : Bytes, ends_stream : Bool = true) : Nil
    offset = 0
    window_deadline = Time.instant + 5.seconds
    loop do
      size = 0
      @window_lock.synchronize do
        window = Math.min(@connection_send_window, @stream_send_windows[stream_id])
        size = Math.min(Math.min(16_384_i64, window), (body.size - offset).to_i64).to_i
        @connection_send_window -= size
        @stream_send_windows[stream_id] -= size
      end
      if size == 0 && offset < body.size
        remaining = window_deadline - Time.instant
        if remaining > 0.seconds
          select
          when @window_opened.receive
            next
          when @closed.receive
            @closed.send(nil)
            raise IO::Error.new("connection closed waiting for send credit on stream #{stream_id}")
          when timeout(remaining)
          end
        end
        raise Timeout.new("timed out waiting for send credit on stream #{stream_id}")
      end
      last = offset + size == body.size
      write_frame(H2::DataFrame.new(stream_id.to_u32, body[offset, size], end_stream: last && ends_stream))
      offset += size
      break if last
      window_deadline = Time.instant + 5.seconds
    end
  end

  # Waits for *stream_id* to end (END_STREAM, RST_STREAM or the connection
  # closing) and returns what arrived on it.
  def response(stream_id : Int32, timeout : Time::Span = 10.seconds) : StreamResult
    result = stream(stream_id)
    select
    when result.finished.receive
      result.finish
    when timeout(timeout)
      raise Timeout.new("stream #{stream_id} did not finish within #{timeout}")
    end
    result
  end

  def stream(stream_id : Int32) : StreamResult
    @streams_lock.synchronize { @streams[stream_id] }
  end

  # The bytes this client may still send on *stream_id* before the
  # server opens its window further.
  def stream_send_window(stream_id : Int32) : Int64
    @window_lock.synchronize { @stream_send_windows[stream_id] }
  end

  def send_window_update(stream_id : Int32, increment : Int32) : Nil
    write_frame(H2::WindowUpdateFrame.new(stream_id.to_u32, increment.to_u32))
  end

  # Answers a PING the client held back (`answers_pings?` false).
  def answer_ping(opaque_data : UInt64) : Nil
    write_frame(H2::PingFrame.new(opaque_data, ack: true))
  end

  def send_goaway(last_stream_id : Int32 = 0) : Nil
    write_frame(H2::GoawayFrame.new(last_stream_id.to_u32, H2::ErrorCode::NoError))
  end

  def write_frame(frame : H2::Frame) : Nil
    write_bytes(frame.to_slice(max_frame_size: 16_384))
  end

  def write_bytes(bytes : Bytes) : Nil
    @write_lock.synchronize do
      @io.write(bytes)
      @io.flush
    end
  end

  # Waits until the server closes the connection; returns false on timeout.
  def wait_until_closed(timeout : Time::Span = 10.seconds) : Bool
    select
    when @closed.receive
      @closed.send(nil)
      true
    when timeout(timeout)
      false
    end
  end

  def close : Nil
    @io.close
  rescue IO::Error
  end

  private def read_frames : Nil
    buffer = Bytes.new(65_536)
    loop do
      count = @io.read(buffer)
      break if count == 0
      @parser.feed(buffer[0, count]) { |frame| handle(frame) }
    end
  rescue IO::Error
  ensure
    @is_closed = true
    @streams_lock.synchronize { @streams.each_value(&.finish) }
    # The server closed: close this side too, as a browser does.
    close if closes_when_server_closes?
    @closed.send(nil)
  end

  private def handle(frame : H2::Frame) : Nil
    if frame.is_a?(H2::HeadersFrame)
      @open_block.clear
      @open_block.write(frame.field_block)
      @open_block_stream_id = frame.stream_id.to_i
      @open_block_ends_stream = frame.end_stream?
      finish_header_block if frame.end_headers?
    elsif frame.is_a?(H2::ContinuationFrame)
      @open_block.write(frame.field_block)
      finish_header_block if frame.end_headers?
    elsif frame.is_a?(H2::DataFrame)
      stream_id = frame.stream_id.to_i
      result = stream(stream_id)
      result.body.write(frame.data)
      result.count_of_data_frames += 1_u32
      @received_data_bytesize.add(frame.data.size)
      if opens_windows? && frame.payload_size > 0
        write_frame_quietly(H2::WindowUpdateFrame.new(stream_id.to_u32, frame.payload_size.to_u32)) unless frame.end_stream?
        write_frame_quietly(H2::WindowUpdateFrame.new(0_u32, frame.payload_size.to_u32))
      end
      if frame.end_stream?
        result.has_ended = true
        result.finish
      end
    elsif frame.is_a?(H2::RstStreamFrame)
      result = stream(frame.stream_id.to_i)
      result.reset_code = frame.error_code_value
      result.finish
    elsif frame.is_a?(H2::SettingsFrame)
      unless frame.ack?
        @list_of_peer_settings.concat(frame.list_of_settings)
        frame.list_of_settings.each do |setting|
          next unless setting.id.initial_window_size?
          @window_lock.synchronize do
            delta = setting.value.to_i64 - @peer_initial_window
            @peer_initial_window = setting.value.to_i64
            @stream_send_windows.each_key { |id| @stream_send_windows[id] += delta }
          end
        end
        write_frame_quietly(H2::SettingsFrame.new(ack: true))
        select
        when settings_received.send(nil)
        else
        end
      end
    elsif frame.is_a?(H2::WindowUpdateFrame)
      @count_of_window_updates_received.add(1)
      @window_lock.synchronize do
        if frame.stream_id == 0
          @connection_send_window += frame.increment
        elsif @stream_send_windows.has_key?(frame.stream_id.to_i)
          @stream_send_windows[frame.stream_id.to_i] += frame.increment
        end
      end
      select
      when @window_opened.send(nil)
      else
      end
    elsif frame.is_a?(H2::PingFrame)
      if frame.ack?
        @ping_acknowledgment_count.add(1)
      else
        if answers_pings?
          write_frame_quietly(H2::PingFrame.new(frame.opaque_data, ack: true))
        else
          @list_of_unanswered_pings << frame.opaque_data
        end
      end
    elsif frame.is_a?(H2::GoawayFrame)
      @list_of_goaways << frame
      goaway_received.send(frame)
    end
  end

  # Writes a frame the reader owes the server (a WINDOW_UPDATE, a SETTINGS
  # or PING acknowledgement). Once the server has closed its side the
  # write fails; the reader goes on to the end of what the server sent.
  private def write_frame_quietly(frame : H2::Frame) : Nil
    write_frame(frame)
  rescue IO::Error
  end

  private def finish_header_block : Nil
    result = stream(@open_block_stream_id)
    list_of_fields = @decoder.decode(@open_block.to_slice)
    result.list_of_headers.concat(list_of_fields)
    status_field = list_of_fields.find { |header| header.name == ":status" }
    if status_field && status_field.value.starts_with?('1')
      select
      when result.informational_received.send(nil)
      else
      end
    end
    if @open_block_ends_stream
      result.has_ended = true
      result.ended_by_headers = true
      result.finish
    end
  end
end
