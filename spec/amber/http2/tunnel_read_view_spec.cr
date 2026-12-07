require "../../spec_helper"
require "../../support/http2_test_client"

# The inline tunnel's body reads through a view (`RequestBody#take_view_into`):
# one lock take per DATA frame, and the view may point into a read buffer
# Mica lent. These specs hand reading off while the handler holds half of
# such a view, and check the bytes it reads afterwards are still its own,
# with the connection reading into its `ReadBuffer` (h2c) and into buffers
# borrowed from `BufferPool` (as over TLS).

# A server-side socket whose bytes `PlaintextWait` can wait on, as a TLS
# socket's are, so the connection reads them into buffers it borrows from
# `BufferPool`.
private class TunnelViewPooledSocket < IO
  @pending = Bytes.new(65_536)
  @pending_offset = 0
  @pending_size = 0

  def initialize(@socket : TCPSocket)
  end

  # Waits until bytes are pending; returns their count, 0 at the end.
  def wait_for_bytes : Int32
    if @pending_offset == @pending_size
      @pending_size = @socket.read(@pending)
      @pending_offset = 0
    end
    @pending_size - @pending_offset
  end

  def read(slice : Bytes) : Int32
    available = wait_for_bytes
    count = Math.min(slice.size, available)
    slice.copy_from(@pending[@pending_offset, count])
    @pending_offset += count
    count
  end

  def write(slice : Bytes) : Nil
    @socket.write(slice)
  end

  def flush : Nil
    @socket.flush
  end

  def close : Nil
    @socket.close
  end

  def closed? : Bool
    @socket.closed?
  end
end

module Amber::HTTP2::PlaintextWait
  def self.wait_for_plaintext(io : TunnelViewPooledSocket) : Int32?
    io.wait_for_bytes
  end
end

private TUNNEL_VIEW_CHUNK_BYTESIZE = 2_508
private TUNNEL_VIEW_HALF_BYTESIZE  = TUNNEL_VIEW_CHUNK_BYTESIZE // 2

# Reads half of the tunnel's first DATA frame, tells the spec, works until
# the spec releases it (reading is handed off meanwhile), then reads the
# other half and reports both. A GET answers "ok".
private class TunnelViewHandOffHandler
  include HTTP::Handler

  getter half_read = Channel(Nil).new(1)
  getter release = Channel(Nil).new(1)
  getter whole_chunk_read = Channel(String).new(1)

  def call(context : HTTP::Server::Context) : Nil
    unless context.request.method == "CONNECT"
      context.response.print "ok"
      return
    end
    context.response.status = :ok
    context.response.upgrade do |io|
      first_half = Bytes.new(TUNNEL_VIEW_HALF_BYTESIZE)
      io.read_fully(first_half)
      @half_read.send(nil)
      @release.receive
      second_half = Bytes.new(TUNNEL_VIEW_HALF_BYTESIZE)
      io.read_fully(second_half)
      @whole_chunk_read.send(String.new(first_half) + String.new(second_half))
      leftover = Bytes.new(4_096)
      while io.read(leftover) > 0
      end
    end
  end
end

# Decodes WebSocket messages on the tunnel and tells the spec each time
# *message_count* of them have arrived.
private class TunnelViewDecodingHandler
  include HTTP::Handler

  getter batch_received = Channel(Nil).new(1)

  def initialize(@message_count : Int32)
  end

  def call(context : HTTP::Server::Context) : Nil
    context.response.status = :ok
    context.response.upgrade do |io|
      protocol = HTTP::WebSocket::Protocol.new(io, sync_close: false)
      buffer = Bytes.new(4_096)
      received_count = 0
      loop do
        frame_info = protocol.receive(buffer)
        break if frame_info.opcode.close?
        next unless frame_info.final
        received_count += 1
        if received_count == @message_count
          received_count = 0
          @batch_received.send(nil)
        end
      end
    end
  end
end

# Serves one connection on a loopback port with a bare `ServeConnection`
# whose inline serve limit is 50 ms, reading through `TunnelViewPooledSocket`
# when *reads_into_pooled_buffers*; yields the raw client and the
# connection.
private def serving_tunnel_view_connection(handler : HTTP::Handler, reads_into_pooled_buffers : Bool, &)
  listener = TCPServer.new("127.0.0.1", 0)
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  accepted = Channel(Amber::HTTP2::ServeConnection).new(1)
  spawn(name: "tunnel view spec listener") do
    if tcp_socket = listener.accept?
      socket = reads_into_pooled_buffers ? TunnelViewPooledSocket.new(tcp_socket) : tcp_socket
      connection = Amber::HTTP2::ServeConnection.new(socket, handler, policy, inline_serve_limit: 50.milliseconds)
      accepted.send(connection)
      connection.perform
    end
  end
  client_socket = TCPSocket.new("127.0.0.1", listener.local_address.port)
  client_socket.tcp_nodelay = true
  client = HTTP2TestClient.new(client_socket)
  begin
    yield client, accepted.receive
  ensure
    client.close
    listener.close
  end
end

# Opens a WebSocket over HTTP/2 on *client* and waits for its 200; returns
# the stream id.
private def open_tunnel_view_websocket(client : HTTP2TestClient) : Int32
  stream_id = client.send_request("CONNECT", "/tunnel", [{":protocol", "websocket"}, {"sec-websocket-version", "13"}], sends_body_later: true)
  tunnel_view_eventually { client.stream(stream_id).list_of_headers.any? }.should be_true
  stream_id
end

private def tunnel_view_eventually(timeout : Time::Span = 5.seconds, &) : Bool
  deadline = Time.instant + timeout
  until yield
    return false if Time.instant >= deadline
    sleep 5.milliseconds
  end
  true
end

private def live_tunnel_view_reader_count : Int32
  count = 0
  Fiber.unsafe_each { |fiber| count += 1 if fiber.name == "amber.http2.reader" && !fiber.dead? }
  count
end

private def masked_tunnel_view_frame(bytesize : Int32) : Bytes
  io = IO::Memory.new
  HTTP::WebSocket::Protocol.new(io, masked: true).send(Bytes.new(bytesize, 0x61_u8))
  io.to_slice
end

# The hand-off spec, for either way the connection reads: the handler holds
# half of a lent view, the sweep hands reading off, the new reader fiber
# reads a frame of other bytes (and a GET) into the buffer the view came
# from, and the handler's second half must still be its own bytes.
private def check_lent_view_survives_hand_off(reads_into_pooled_buffers : Bool) : Nil
  handler = TunnelViewHandOffHandler.new
  serving_tunnel_view_connection(handler, reads_into_pooled_buffers) do |client, _connection|
    stream_id = open_tunnel_view_websocket(client)
    client.send_body(stream_id, Bytes.new(TUNNEL_VIEW_CHUNK_BYTESIZE, 'a'.ord.to_u8), ends_stream: false)
    handler.half_read.receive
    # The handler works past the 50 ms inline serve limit: the sweep hands
    # reading to a reader fiber.
    tunnel_view_eventually { live_tunnel_view_reader_count >= 1 }.should be_true
    # Same size, so these bytes land where the first frame's did.
    client.send_body(stream_id, Bytes.new(TUNNEL_VIEW_CHUNK_BYTESIZE, 'b'.ord.to_u8), ends_stream: false)
    get_id = client.send_request("GET", "/after")
    client.response(get_id, 5.seconds).body_text.should eq "ok"
    handler.release.send(nil)
    whole_chunk = handler.whole_chunk_read.receive
    whole_chunk.count('b').should eq 0
    whole_chunk.should eq "a" * TUNNEL_VIEW_CHUNK_BYTESIZE
  end
end

describe "Amber::HTTP2::RequestBody's view on an inline tunnel" do
  describe "a hand-off while the handler holds half of a lent view" do
    it "leaves the handler's bytes unchanged when the reader fiber reads the ReadBuffer again (h2c)" do
      check_lent_view_survives_hand_off(reads_into_pooled_buffers: false)
    end

    it "leaves the handler's bytes unchanged when the reader fiber borrows pooled buffers again (as over TLS)" do
      check_lent_view_survives_hand_off(reads_into_pooled_buffers: true)
    end
  end

  describe "flow control over a long tunnel session" do
    it "credits every byte received, with no more WINDOW_UPDATE frames than one per half window" do
      message_count = 1_000
      handler = TunnelViewDecodingHandler.new(message_count)
      serving_tunnel_view_connection(handler, reads_into_pooled_buffers: false) do |client, connection|
        stream_id = open_tunnel_view_websocket(client)
        window_updates_before = client.count_of_window_updates_received.get
        received_bytesize = 0_i64
        {36, 2_508}.each do |payload_bytesize|
          frame = masked_tunnel_view_frame(payload_bytesize)
          message_count.times { client.send_body(stream_id, frame, ends_stream: false) }
          received_bytesize += frame.size.to_i64 * message_count
          handler.batch_received.receive
        end
        # Every byte the client sent was read, so every byte was credited:
        # none is left unacknowledged in the core, nor read and uncredited
        # in the body.
        connection.@lock.synchronize do
          core_stream = connection.@core.@streams[stream_id]?.should_not be_nil
          core_stream.unacknowledged_bytes.should eq 0
          body = connection.@streams[stream_id]?.should_not be_nil
          request_body = body.request_body.should_not be_nil
          request_body.@unacknowledged_bytesize.should eq 0
          request_body.@buffered_bytesize.should eq 0
        end
        # The core sends a stream's and the connection's WINDOW_UPDATE once
        # half of each window is consumed, so the count stays at one per
        # half window each (v2-dev sent 65 for this traffic; views send 64).
        limits = connection.policy.limits
        most_window_updates = received_bytesize // (limits.initial_window_size // 2) +
                              received_bytesize // (limits.connection_window_size // 2)
        window_updates = client.count_of_window_updates_received.get - window_updates_before
        window_updates.should be <= most_window_updates
        window_updates.should be > 0
      end
    end
  end
end
