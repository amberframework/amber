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

  def arm(connection : Amber::HTTP2::ServeConnection) : Nil
    @lock.synchronize do
      @armed_connection = connection
      @count_of_body_takes = 0
      @count_of_receives = 0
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

  private def receive(bytes : Bytes) : Stream?
    INLINE_TUNNEL_READ_COUNTS.count_receive(self)
    previous_def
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

describe "Amber::HTTP2::ServeConnection's inline tunnel reading its own socket" do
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
end
