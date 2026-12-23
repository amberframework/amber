require "socket"
require "mica/http2"

# A small HTTP/2 server for the client specs, written frame by frame on the
# vendored Mica frame codec and HPACK, so a spec controls exactly what the
# client receives: a GOAWAY in the middle of a batch, REFUSED_STREAM, a
# PING never acknowledged, a header block built to explode.
#
# Each accepted connection runs the script given to `new` in its own fiber,
# with the connection's `Peer` and its index (0 for the first).
#
# ```
# server = HTTP2HostileServer.new do |peer, index|
#   peer.send_settings
#   while request = peer.next_request
#     peer.respond(request.stream_id, body: "hello")
#   end
# end
# Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true).get("/").body # => "hello"
# ```
class HTTP2HostileServer
  alias H2 = ::Mica::HTTP2
  alias HPACK = ::Mica::HPACK

  # A request the peer read: its stream, fields and body.
  record Request, stream_id : Int32, list_of_headers : Array(HPACK::Header), body : Bytes do
    def path : String
      list_of_headers.find { |header| header.name == ":path" }.try(&.value) || ""
    end
  end

  # One accepted connection.
  class Peer
    MAX_FRAME_BYTESIZE = 16_384

    # Whether the client acknowledged the SETTINGS this peer sent.
    getter? has_settings_acknowledged = false
    # The client's PINGs, counted as they are read.
    getter ping_count = 0

    @list_of_frames = Deque(H2::Frame).new
    @list_of_pending_requests = {} of Int32 => {Array(HPACK::Header), IO::Memory}
    @write_lock = Mutex.new
    @open_block = IO::Memory.new
    @open_block_stream_id = 0
    @open_block_ends_stream = false

    def initialize(@socket : TCPSocket)
      @socket.read_timeout = 10.seconds
      @parser = H2::FrameParser.new(limits: H2::FrameLimits::PUBLIC_SERVER, expect_preface: true)
      @decoder = HPACK::Decoder.new(limits: HPACK::DecodeLimits::PUBLIC_SERVER)
      @encoder = HPACK::Encoder.new
    end

    def send_settings(list_of_settings : Array(H2::Setting) = [] of H2::Setting) : Nil
      write_frame(H2::SettingsFrame.new(list_of_settings))
    end

    # Returns the next frame from the client, or nil once it closed.
    def next_frame : H2::Frame?
      while @list_of_frames.empty?
        buffer = Bytes.new(65_536)
        count = @socket.read(buffer)
        return nil if count == 0
        @parser.feed(buffer[0, count]) { |frame| @list_of_frames << frame }
      end
      @list_of_frames.shift
    rescue IO::Error
      nil
    end

    # Reads frames until a request is complete (its HEADERS, and its DATA
    # up to END_STREAM), answering SETTINGS and crediting DATA on the way;
    # PINGs are acknowledged when *answers_pings* is true. Returns nil once
    # the client closed.
    def next_request(answers_pings : Bool = true) : Request?
      while frame = next_frame
        if request = take_request(frame, answers_pings)
          return request
        end
      end
      nil
    end

    # Acts on one frame; returns a request it completed.
    def take_request(frame : H2::Frame, answers_pings : Bool = true) : Request?
      if frame.is_a?(H2::SettingsFrame)
        if frame.ack?
          @has_settings_acknowledged = true
        else
          write_frame(H2::SettingsFrame.new(ack: true))
        end
      elsif frame.is_a?(H2::PingFrame)
        unless frame.ack?
          @ping_count += 1
          write_frame(H2::PingFrame.new(frame.opaque_data, ack: true)) if answers_pings
        end
      elsif frame.is_a?(H2::HeadersFrame)
        @open_block.clear
        @open_block.write(frame.field_block)
        @open_block_stream_id = frame.stream_id.to_i
        @open_block_ends_stream = frame.end_stream?
        return finish_header_block if frame.end_headers?
      elsif frame.is_a?(H2::ContinuationFrame)
        @open_block.write(frame.field_block)
        return finish_header_block if frame.end_headers?
      elsif frame.is_a?(H2::DataFrame)
        stream_id = frame.stream_id.to_i
        if pending = @list_of_pending_requests[stream_id]?
          pending[1].write(frame.data)
        end
        if frame.payload_size > 0
          write_frame(H2::WindowUpdateFrame.new(0_u32, frame.payload_size.to_u32))
          write_frame(H2::WindowUpdateFrame.new(stream_id.to_u32, frame.payload_size.to_u32)) unless frame.end_stream?
        end
        if frame.end_stream? && (pending = @list_of_pending_requests.delete(stream_id))
          return Request.new(stream_id, pending[0], pending[1].to_slice)
        end
      end
      nil
    end

    # The header block of a request whose stream is still open, such as an
    # extended CONNECT, once `take_request` has read it; nil otherwise.
    def open_request_headers(stream_id : Int32) : Array(HPACK::Header)?
      if pending = @list_of_pending_requests[stream_id]?
        pending[0]
      end
    end

    # Sends a response: a header block with *status* and *list_of_fields*,
    # *body* as DATA, then *list_of_trailers* as a trailer block if given.
    def respond(stream_id : Int32, status : Int32 = 200, body : String = "",
                list_of_fields : Array({String, String}) = [] of {String, String},
                list_of_trailers : Array({String, String})? = nil) : Nil
      @write_lock.synchronize do
        list_of_headers = [HPACK::Header.new(":status", status.to_s)]
        list_of_fields.each { |(name, value)| list_of_headers << HPACK::Header.new(name, value) }
        ends_with_headers = body.empty? && list_of_trailers.nil?
        write_header_block(stream_id, @encoder.encode(list_of_headers), ends_with_headers)
        unless body.empty?
          write_unlocked(H2::DataFrame.new(stream_id.to_u32, body.to_slice, end_stream: list_of_trailers.nil?))
        end
        if list_of_trailers
          list_of_trailer_headers = list_of_trailers.map { |(name, value)| HPACK::Header.new(name, value) }
          write_header_block(stream_id, @encoder.encode(list_of_trailer_headers), true)
        end
      end
    end

    # Sends a response whose header block holds *list_of_headers* as the
    # encoder codes them, split into CONTINUATION frames as needed.
    def respond_with_header_list(stream_id : Int32, list_of_headers : Array(HPACK::Header)) : Nil
      @write_lock.synchronize do
        write_header_block(stream_id, @encoder.encode(list_of_headers), true)
      end
    end

    def reset(stream_id : Int32, error_code : H2::ErrorCode) : Nil
      write_frame(H2::RstStreamFrame.new(stream_id.to_u32, error_code))
    end

    def send_goaway(last_stream_id : Int32, error_code : H2::ErrorCode = H2::ErrorCode::NoError) : Nil
      write_frame(H2::GoawayFrame.new(last_stream_id.to_u32, error_code))
    end

    def write_frame(frame : H2::Frame) : Nil
      @write_lock.synchronize { write_unlocked(frame) }
    end

    def close : Nil
      @socket.close
    rescue IO::Error
    end

    private def write_unlocked(frame : H2::Frame) : Nil
      @socket.write(frame.to_slice(max_frame_size: MAX_FRAME_BYTESIZE))
      @socket.flush
    rescue IO::Error
    end

    private def write_header_block(stream_id : Int32, block : Bytes, ends_stream : Bool) : Nil
      if block.size <= MAX_FRAME_BYTESIZE
        write_unlocked(H2::HeadersFrame.new(stream_id.to_u32, block, end_stream: ends_stream, end_headers: true))
        return
      end
      write_unlocked(H2::HeadersFrame.new(stream_id.to_u32, block[0, MAX_FRAME_BYTESIZE], end_stream: ends_stream, end_headers: false))
      offset = MAX_FRAME_BYTESIZE
      while offset < block.size
        count = Math.min(MAX_FRAME_BYTESIZE, block.size - offset)
        write_unlocked(H2::ContinuationFrame.new(stream_id.to_u32, block[offset, count], end_headers: offset + count == block.size))
        offset += count
      end
    end

    private def finish_header_block : Request?
      list_of_headers = @decoder.decode(@open_block.to_slice)
      stream_id = @open_block_stream_id
      if @open_block_ends_stream
        Request.new(stream_id, list_of_headers, Bytes.empty)
      else
        @list_of_pending_requests[stream_id] = {list_of_headers, IO::Memory.new}
        nil
      end
    end
  end

  getter port : Int32
  # Connections accepted so far.
  getter connection_count = Atomic(Int32).new(0)

  def initialize(&@script : Peer, Int32 -> Nil)
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.local_address.port
    spawn(name: "http2 hostile server") { accept_connections }
  end

  def close : Nil
    @server.close
  rescue IO::Error
  end

  private def accept_connections : Nil
    while socket = @server.accept?
      run_script(Peer.new(socket), connection_count.add(1))
    end
  rescue IO::Error
  end

  # Runs the script for one connection in its own fiber. A method of its
  # own, so each fiber captures its own *peer*: a variable of the accept
  # loop would be shared by every fiber the loop spawns.
  private def run_script(peer : Peer, index : Int32) : Nil
    script = @script
    spawn(name: "http2 hostile server connection") do
      script.call(peer, index)
    ensure
      peer.close
    end
  end
end
