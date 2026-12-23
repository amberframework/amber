require "../../spec_helper"
require "../../support/http2_test_client"

# The handler of a tunnel alone on its connection reads the socket itself
# (H2F-6): into the connection's kept `ReadBuffer` (h2c) or a buffer it
# borrows from `BufferPool`, which takes no lock (TLS), and the read's own lock
# take moves the DATA frame it brought into the body's view and starts the
# handler's work clock. A paced message (one socket read each) then costs
# two lock takes: the locked body read that found nothing and chose to
# read the socket (`#take_request_body_bytes`), and the read (`#receive`).

# A server-side socket whose bytes `PlaintextWait` can wait on, as a TLS
# socket's are.
private class InlineTunnelReadSocket < IO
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
    count = Math.min(slice.size, wait_for_bytes)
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
  def self.wait_for_plaintext(io : InlineTunnelReadSocket) : Int32?
    io.wait_for_bytes
  end
end

# Counts, for the one connection a spec arms it for, the locked body reads
# and the socket reads fed to the core.
private class InlineTunnelReadCounts
  @lock = Mutex.new
  @armed_connection : Amber::HTTP2::ServeConnection? = nil
  @count_of_body_takes = 0
  @count_of_receives = 0
  @count_of_lone_frames = 0_u32

  def arm(connection : Amber::HTTP2::ServeConnection) : Nil
    @lock.synchronize do
      @armed_connection = connection
      @count_of_body_takes = 0
      @count_of_receives = 0
      @count_of_lone_frames = 0_u32
    end
  end

  def disarm : Nil
    @lock.synchronize { @armed_connection = nil }
  end

  def count_body_take(connection : Amber::HTTP2::ServeConnection) : Nil
    @lock.synchronize { @count_of_body_takes += 1 if @armed_connection.same?(connection) }
  end

  def count_receive(connection : Amber::HTTP2::ServeConnection) : Nil
    @lock.synchronize { @count_of_receives += 1 if @armed_connection.same?(connection) }
  end

  def count_lone_frame(connection : Amber::HTTP2::ServeConnection) : Nil
    @lock.synchronize { @count_of_lone_frames += 1 if @armed_connection.same?(connection) }
  end

  # The reads taken straight into the view (`#take_lone_tunnel_frame`).
  def count_of_lone_frames : UInt32
    @lock.synchronize { @count_of_lone_frames }
  end

  def counts : {Int32, Int32}
    @lock.synchronize { {@count_of_body_takes, @count_of_receives} }
  end
end

private INLINE_TUNNEL_READ_COUNTS = InlineTunnelReadCounts.new

# Every HTTP/2 spec compiles into one binary, so these reopens are in all
# of them; they count nothing until a spec arms the counts for its own
# connection.
class Amber::HTTP2::ServeConnection
  private def take_request_body_bytes(body : RequestBody, stream : Stream, slice : Bytes) : {Int32?, Bool}
    INLINE_TUNNEL_READ_COUNTS.count_body_take(self)
    previous_def
  end

  private def receive(bytes : Bytes, borrowed_buffer : Bytes? = nil) : Stream?
    INLINE_TUNNEL_READ_COUNTS.count_receive(self)
    previous_def
  end

  private def take_lone_tunnel_frame(bytes : Bytes, borrowed_buffer : Bytes?, now : Time::Instant) : Bool
    is_taken = previous_def
    INLINE_TUNNEL_READ_COUNTS.count_lone_frame(self) if is_taken
    is_taken
  end

  # Returns `true` while the inline tunnel's handler is timed at its work
  # and listed with `InlineTunnelSweep`.
  def inline_tunnel_clock_running_for_spec? : Bool
    @lock.synchronize { !@inline_serve_started_at.nil? && @is_listed_in_inline_tunnel_sweep }
  end
end

# Decodes WebSocket messages, telling the spec of each; after the message
# numbered `#holds_after_message`, works (waits for `#release`) before it
# reads on.
private class InlineTunnelReadHandler
  include HTTP::Handler

  getter message_received = Channel(Nil).new(1)
  getter release = Channel(Nil).new(1)
  property holds_after_message = 0

  def call(context : HTTP::Server::Context) : Nil
    context.response.status = :ok
    context.response.upgrade do |io|
      protocol = HTTP::WebSocket::Protocol.new(io, sync_close: false)
      buffer = Bytes.new(4_096)
      received = 0
      loop do
        frame_info = protocol.receive(buffer)
        break if frame_info.opcode.close?
        next unless frame_info.final
        received += 1
        @message_received.send(nil)
        @release.receive if received == holds_after_message
      end
    rescue IO::Error
    end
  end
end

private def serving_inline_tunnel_read_connection(handler : HTTP::Handler, waits_on_plaintext : Bool, &)
  listener = TCPServer.new("127.0.0.1", 0)
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  accepted = Channel(Amber::HTTP2::ServeConnection).new(1)
  spawn(name: "inline tunnel read spec listener") do
    if tcp_socket = listener.accept?
      socket = waits_on_plaintext ? InlineTunnelReadSocket.new(tcp_socket) : tcp_socket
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
    INLINE_TUNNEL_READ_COUNTS.disarm
    client.close
    listener.close
  end
end

private def inline_tunnel_read_eventually(timeout : Time::Span = 5.seconds, &) : Bool
  deadline = Time.instant + timeout
  until yield
    return false if Time.instant >= deadline
    sleep 5.milliseconds
  end
  true
end

private def open_inline_tunnel_read_websocket(client : HTTP2TestClient) : Int32
  stream_id = client.send_request("CONNECT", "/tunnel", [{":protocol", "websocket"}, {"sec-websocket-version", "13"}], sends_body_later: true)
  inline_tunnel_read_eventually { client.stream(stream_id).list_of_headers.any? }.should be_true
  stream_id
end

private def receive_inline_tunnel_read_signal(channel : Channel(Nil), what : String) : Nil
  select
  when channel.receive
  when timeout(5.seconds)
    fail "timed out waiting for #{what}"
  end
end

private def masked_inline_tunnel_read_frame(bytesize : Int32) : Bytes
  io = IO::Memory.new
  HTTP::WebSocket::Protocol.new(io, masked: true).send(Bytes.new(bytesize, 0x61_u8))
  io.to_slice
end

private def live_inline_tunnel_read_reader_count : Int32
  count = 0
  Fiber.unsafe_each { |fiber| count += 1 if fiber.name == "amber.http2.reader" && !fiber.dead? }
  count
end

private INLINE_TUNNEL_READ_MESSAGE_COUNT = 40

private def check_two_lock_takes_per_paced_message(waits_on_plaintext : Bool) : Nil
  handler = InlineTunnelReadHandler.new
  serving_inline_tunnel_read_connection(handler, waits_on_plaintext) do |client, connection|
    stream_id = open_inline_tunnel_read_websocket(client)
    frame = masked_inline_tunnel_read_frame(36)
    # The first message lets the handler settle into its socket read.
    client.send_body(stream_id, frame, ends_stream: false)
    receive_inline_tunnel_read_signal(handler.message_received, "the first message")
    INLINE_TUNNEL_READ_COUNTS.arm(connection)
    read_buffer = connection.@read_buffer
    kept_bytes = read_buffer.bytes unless waits_on_plaintext
    pool = Amber::HTTP2::BufferPool::INSTANCE
    buffers_made_before = pool.count_of_buffers_made
    INLINE_TUNNEL_READ_MESSAGE_COUNT.times do |index|
      client.send_body(stream_id, frame, ends_stream: false)
      receive_inline_tunnel_read_signal(handler.message_received, "message #{index + 2}")
    end
    body_takes, receives = INLINE_TUNNEL_READ_COUNTS.counts
    receives.should eq INLINE_TUNNEL_READ_MESSAGE_COUNT
    INLINE_TUNNEL_READ_COUNTS.count_of_lone_frames.should eq INLINE_TUNNEL_READ_MESSAGE_COUNT
    # One body take per message (the one after the last may have run).
    body_takes.should be >= INLINE_TUNNEL_READ_MESSAGE_COUNT - 1
    body_takes.should be <= INLINE_TUNNEL_READ_MESSAGE_COUNT + 1
    if kept_bytes
      # Every read went into the buffer the connection keeps: the last
      # message's DATA frame (9 bytes of frame header, then the WebSocket
      # frame) sits in it.
      connection.@read_buffer.should be(read_buffer)
      read_buffer.bytes.to_unsafe.should eq kept_bytes.to_unsafe
      read_buffer.bytes[9, frame.size].should eq frame
    else
      # Every read borrowed a buffer the pool already held, and the
      # handler, back in its socket read, holds none.
      pool.count_of_buffers_made.should be <= buffers_made_before + 1
      inline_tunnel_read_eventually { connection.@lent_read_buffer.nil? }.should be_true
      connection.@read_buffer.@bytes.size.should eq 0
    end
    live_inline_tunnel_read_reader_count.should eq 0
  end
end

private def check_work_clock_started_by_the_read(waits_on_plaintext : Bool) : Nil
  handler = InlineTunnelReadHandler.new
  handler.holds_after_message = 2
  serving_inline_tunnel_read_connection(handler, waits_on_plaintext) do |client, connection|
    stream_id = open_inline_tunnel_read_websocket(client)
    frame = masked_inline_tunnel_read_frame(36)
    client.send_body(stream_id, frame, ends_stream: false)
    receive_inline_tunnel_read_signal(handler.message_received, "the first message")
    live_inline_tunnel_read_reader_count.should eq 0
    client.send_body(stream_id, frame, ends_stream: false)
    receive_inline_tunnel_read_signal(handler.message_received, "the second message")
    # The handler works on the second message, which its own read brought:
    # the clock that read started is running, and the sweep hands reading
    # off once the handler is past the 50 ms limit.
    connection.inline_tunnel_clock_running_for_spec?.should be_true
    inline_tunnel_read_eventually { live_inline_tunnel_read_reader_count == 1 }.should be_true
    handler.release.send(nil)
    # The handled-off reader still brings the tunnel's messages.
    client.send_body(stream_id, frame, ends_stream: false)
    receive_inline_tunnel_read_signal(handler.message_received, "the third message")
  end
end

# The handler of the hand-back spec, by path:
# - CONNECT /tunnel: decodes WebSocket messages and hands each one's text to
#   the spec.
# - POST /hold: tells the spec it started, then waits for the spec's release
#   without reading its body, so the body accepts the DATA that follows.
private class InlineTunnelHandBackHandler
  include HTTP::Handler

  getter message_text = Channel(String).new(4)
  getter post_started = Channel(Nil).new(1)
  getter release_post = Channel(Nil).new(1)

  def call(context : HTTP::Server::Context) : Nil
    if context.request.method == "CONNECT"
      context.response.status = :ok
      context.response.upgrade { |io| send_message_texts(io) }
    else
      @post_started.send(nil)
      @release_post.receive
      context.response.print "ok"
    end
  end

  private def send_message_texts(io : IO) : Nil
    protocol = HTTP::WebSocket::Protocol.new(io, sync_close: false)
    buffer = Bytes.new(4_096)
    message = IO::Memory.new
    loop do
      frame_info = protocol.receive(buffer)
      break if frame_info.opcode.close?
      message.write(buffer[0, frame_info.size])
      next unless frame_info.final
      @message_text.send(message.to_s)
      message.clear
    end
  rescue IO::Error
  end
end

private def masked_inline_tunnel_read_text_frame(text : String) : Bytes
  io = IO::Memory.new
  HTTP::WebSocket::Protocol.new(io, masked: true).send(text)
  io.to_slice
end

private def receive_inline_tunnel_hand_back_text(channel : Channel(String), what : String) : String
  select
  when text = channel.receive
    text
  when timeout(5.seconds)
    fail "timed out waiting for #{what}"
  end
end

private def inline_tunnel_hand_back_data_and_reset(stream_id : Int32) : Bytes
  frames = IO::Memory.new
  frames.write(Mica::HTTP2::DataFrame.new(stream_id.to_u32, Bytes.new(512, 0x70_u8), end_stream: false).to_slice(max_frame_size: 16_384))
  frames.write(Mica::HTTP2::RstStreamFrame.new(stream_id.to_u32, Mica::HTTP2::ErrorCode::Cancel).to_slice(max_frame_size: 16_384))
  frames.to_slice
end

# A POST opens beside the inline tunnel, so reading moves to a reader fiber;
# then one socket read brings a DATA frame for the POST and an RST_STREAM
# for it. The POST's body takes a payload Mica lent from that read, and the
# reset leaves the tunnel alone again, so the reader hands reading back to
# the tunnel's handler. That handler copies what the bodies left of the lent
# payloads before its own socket read (`#prepare_to_wait_for_request_data`):
# its next messages arrive intact, and at rest the connection lists no body
# holding lent bytes and holds no borrowed buffer.
private def check_hand_back_after_a_reset_body(waits_on_plaintext : Bool) : Nil
  handler = InlineTunnelHandBackHandler.new
  serving_inline_tunnel_read_connection(handler, waits_on_plaintext) do |client, connection|
    stream_id = open_inline_tunnel_read_websocket(client)
    client.send_body(stream_id, masked_inline_tunnel_read_text_frame("first message"), ends_stream: false)
    receive_inline_tunnel_hand_back_text(handler.message_text, "the first message").should eq "first message"
    live_inline_tunnel_read_reader_count.should eq 0

    post_stream_id = client.send_request("POST", "/hold", sends_body_later: true)
    receive_inline_tunnel_read_signal(handler.post_started, "the POST handler")
    inline_tunnel_read_eventually { live_inline_tunnel_read_reader_count == 1 }.should be_true
    inline_tunnel_read_eventually { connection.@lock.synchronize { connection.@is_inline_tunnel_waiting } }.should be_true

    client.write_bytes(inline_tunnel_hand_back_data_and_reset(post_stream_id))
    # The reader handed reading back to the tunnel's handler and ended.
    inline_tunnel_read_eventually { live_inline_tunnel_read_reader_count == 0 }.should be_true

    ["second message", "third message"].each do |text|
      client.send_body(stream_id, masked_inline_tunnel_read_text_frame(text), ends_stream: false)
      receive_inline_tunnel_hand_back_text(handler.message_text, "the #{text}").should eq text
    end
    inline_tunnel_read_eventually { connection.@lock.synchronize { connection.@list_of_bodies_holding_lent_bytes.empty? } }.should be_true
    inline_tunnel_read_eventually { connection.@lock.synchronize { connection.@lent_read_buffer.nil? } }.should be_true
    live_inline_tunnel_read_reader_count.should eq 0
    handler.release_post.send(nil)
  end
end

# The last message before the tunnel ends was viewed in a borrowed buffer
# that no request body lists: the reader gives it back before its next read.
# Returns whether it did.
private def gives_buffer_back_after_the_tunnel_ends? : Bool
  handler = InlineTunnelReadHandler.new
  is_given_back = false
  serving_inline_tunnel_read_connection(handler, waits_on_plaintext: true) do |client, connection|
    stream_id = open_inline_tunnel_read_websocket(client)
    close_frame = IO::Memory.new
    HTTP::WebSocket::Protocol.new(close_frame, masked: true).close
    INLINE_TUNNEL_READ_COUNTS.arm(connection)
    client.send_body(stream_id, close_frame.to_slice, ends_stream: false)
    inline_tunnel_read_eventually { client.stream(stream_id).has_ended? }.should be_true
    INLINE_TUNNEL_READ_COUNTS.count_of_lone_frames.should eq 1
    is_given_back = inline_tunnel_read_eventually { connection.@lock.synchronize { connection.@lent_read_buffer.nil? } }
  end
  is_given_back
end

# A masked WebSocket header is 6, 8 or 14 bytes long: 16,376 bytes fill one
# DATA frame and 16,377 take two.
private LIST_OF_INLINE_TUNNEL_READ_EDGE_SIZES = [0, 1, 125, 126, 16_376, 16_377, 65_535, 65_536]

# Sends a message of each edge size and returns the sizes that reached the
# handler unchanged.
private def list_of_sizes_received_whole(waits_on_plaintext : Bool) : Array(Int32)
  list_of_sizes = [] of Int32
  handler = InlineTunnelHandBackHandler.new
  serving_inline_tunnel_read_connection(handler, waits_on_plaintext) do |client, connection|
    stream_id = open_inline_tunnel_read_websocket(client)
    client.send_body(stream_id, masked_inline_tunnel_read_text_frame("first"), ends_stream: false)
    receive_inline_tunnel_read_text(handler).should eq "first"
    INLINE_TUNNEL_READ_COUNTS.arm(connection)
    LIST_OF_INLINE_TUNNEL_READ_EDGE_SIZES.each_with_index do |bytesize, index|
      text = String.build(bytesize) { |io| bytesize.times { |offset| io << ('a' + offset % 26) } }
      client.send_body(stream_id, masked_inline_tunnel_read_text_frame(text), ends_stream: false)
      list_of_sizes << bytesize if receive_inline_tunnel_read_text(handler) == text
      # The short ones each came in one read, as one DATA frame.
      INLINE_TUNNEL_READ_COUNTS.count_of_lone_frames.should eq index + 1 if bytesize <= 126
    end
  end
  list_of_sizes
end

private def receive_inline_tunnel_read_text(handler : InlineTunnelHandBackHandler) : String
  select
  when text = handler.message_text.receive
    text
  when timeout(5.seconds)
    fail "timed out waiting for a message"
  end
end

describe "Amber::HTTP2::ServeConnection's inline tunnel reading its own socket" do
  it "gives the borrowed buffer of the tunnel's last message back once the tunnel ended (as over TLS)" do
    gives_buffer_back_after_the_tunnel_ends?.should be_true
  end

  describe "messages at the edges of the WebSocket header lengths and of one DATA frame" do
    it "reach the handler unchanged (h2c)" do
      list_of_sizes_received_whole(waits_on_plaintext: false).should eq LIST_OF_INLINE_TUNNEL_READ_EDGE_SIZES
    end

    it "reach the handler unchanged (as over TLS)" do
      list_of_sizes_received_whole(waits_on_plaintext: true).should eq LIST_OF_INLINE_TUNNEL_READ_EDGE_SIZES
    end
  end

  describe "a paced message, one socket read each" do
    it "costs one locked body read and one read of the kept ReadBuffer (h2c)" do
      check_two_lock_takes_per_paced_message(waits_on_plaintext: false)
    end

    it "costs one locked body read and one read into a borrowed buffer, holding none at rest (waiting on plaintext, as over TLS)" do
      check_two_lock_takes_per_paced_message(waits_on_plaintext: true)
    end
  end

  describe "the handler's work clock" do
    it "is started by the read that brought the message, so the sweep hands reading off (h2c)" do
      check_work_clock_started_by_the_read(waits_on_plaintext: false)
    end

    it "is started by the read that brought the message, so the sweep hands reading off (waiting on plaintext, as over TLS)" do
      check_work_clock_started_by_the_read(waits_on_plaintext: true)
    end
  end

  describe "reading handed back after one read brought a POST's DATA and its RST_STREAM" do
    it "copies the reset body's lent bytes before the handler's own read, and the next messages arrive intact (h2c)" do
      check_hand_back_after_a_reset_body(waits_on_plaintext: false)
    end

    it "copies the reset body's lent bytes before the handler's own read, and the next messages arrive intact (waiting on plaintext, as over TLS)" do
      check_hand_back_after_a_reset_body(waits_on_plaintext: true)
    end
  end
end
