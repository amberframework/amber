require "../../spec_helper"
require "../../support/http2_test_client"

# The inline tunnel's body reads through a view (`RequestBody#take_view_into`):
# one lock take per DATA frame, and the view may point into a read buffer
# Mica lent. These specs hand reading off while the handler holds half of
# such a view, and check the bytes it reads afterwards are still its own,
# with the connection reading into its `ReadBuffer` straight away (h2c)
# and after waiting on plaintext (as over TLS; before H2F-6 such reads went
# into buffers borrowed from `BufferPool`, which the poisoning below
# watched).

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

# The handler of the hand-off specs, by path:
# - CONNECT /tunnel: reads half of the tunnel's first DATA frame, tells the
#   spec, works until the spec releases it, then reads the other half and
#   reports both.
# - POST /half: the same with a request body, in a handler fiber.
# - CONNECT /spawned: a fiber it starts reads half of the first DATA frame;
#   the handler then returns, ending its inline serve, while that fiber
#   waits for the spec's release to read the other half (then the body
#   raises `StreamClosedError`).
# - CONNECT /idle and POST /hold: read until the end.
# - anything else (a GET): answers "ok".
private class TunnelViewHandOffHandler
  include HTTP::Handler

  getter half_read = Channel(Nil).new(1)
  getter release = Channel(Nil).new(1)
  getter whole_chunk_read = Channel(String).new(1)

  def call(context : HTTP::Server::Context) : Nil
    request = context.request
    if request.method == "CONNECT"
      context.response.status = :ok
      path = request.path
      context.response.upgrade do |io|
        if path == "/tunnel"
          read_halves(io)
          drain(io)
        elsif path == "/spawned"
          read_halves_in_a_spawned_fiber(io)
        else
          drain(io)
        end
      end
    elsif request.method == "POST" && (body = request.body)
      read_halves(body) if request.path == "/half"
      drain(body)
      context.response.print "ok"
    else
      context.response.print "ok"
    end
  end

  private def read_halves(io : IO) : Nil
    first_half = Bytes.new(TUNNEL_VIEW_HALF_BYTESIZE)
    io.read_fully(first_half)
    @half_read.send(nil)
    @release.receive
    second_half = Bytes.new(TUNNEL_VIEW_HALF_BYTESIZE)
    io.read_fully(second_half)
    @whole_chunk_read.send(String.new(first_half) + String.new(second_half))
  end

  # Returns once the spawned reader holds its first half, so the tunnel
  # ends while that fiber still reads its view.
  private def read_halves_in_a_spawned_fiber(io : IO) : Nil
    has_first_half = Channel(Nil).new(1)
    spawn(name: "tunnel view spec body reader") do
      first_half = Bytes.new(TUNNEL_VIEW_HALF_BYTESIZE)
      io.read_fully(first_half)
      has_first_half.send(nil)
      @release.receive
      second_half = IO::Memory.new
      begin
        IO.copy(io, second_half, TUNNEL_VIEW_HALF_BYTESIZE)
        # The handler finished, so nothing is left after the view.
        second_half.print "(read #{io.read(Bytes.new(1))} more)"
      rescue error : IO::Error
        second_half.print "(raised #{error.class})"
      end
      @whole_chunk_read.send(String.new(first_half) + second_half.to_s)
    end
    has_first_half.receive
  end

  private def drain(io : IO) : Nil
    leftover = Bytes.new(4_096)
    while io.read(leftover) > 0
    end
  rescue IO::Error
  end
end

# Holds the next reader of one connection just before it copies the lent
# bytes the request bodies have not read (`#keep_lent_bytes_before_read`),
# so a handler can take a chunk from that read first, as it may on another
# thread under preview_mt.
private class TunnelViewReadGate
  @lock = Mutex.new
  @armed_connection : Amber::HTTP2::ServeConnection? = nil
  getter reached = Channel(Nil).new(1)
  getter opened = Channel(Nil).new(1)

  def arm(connection : Amber::HTTP2::ServeConnection) : Nil
    @lock.synchronize { @armed_connection = connection }
  end

  def wait_if_armed(connection : Amber::HTTP2::ServeConnection) : Nil
    is_armed = @lock.synchronize do
      armed = @armed_connection.same?(connection)
      @armed_connection = nil if armed
      armed
    end
    return unless is_armed
    @reached.send(nil)
    @opened.receive
  end
end

private TUNNEL_VIEW_READ_GATE = TunnelViewReadGate.new

# Every HTTP/2 spec compiles into one binary, so this reopen is in all of
# them; it does nothing until a spec arms the gate for its own connection.
class Amber::HTTP2::ServeConnection
  private def keep_lent_bytes_before_read : Nil
    TUNNEL_VIEW_READ_GATE.wait_if_armed(self)
    previous_def
  end
end

# Reads *consumed_message_count* WebSocket messages once the spec starts
# it, tells the spec, then waits for its release before reading on.
private class TunnelViewCreditHandler
  include HTTP::Handler

  getter start = Channel(Nil).new(1)
  getter consumed = Channel(Nil).new(1)
  getter release = Channel(Nil).new(1)

  def initialize(@consumed_message_count : Int32)
  end

  def call(context : HTTP::Server::Context) : Nil
    context.response.status = :ok
    context.response.upgrade do |io|
      @start.receive
      protocol = HTTP::WebSocket::Protocol.new(io, sync_close: false)
      buffer = Bytes.new(4_096)
      @consumed_message_count.times { protocol.receive(buffer) }
      @consumed.send(nil)
      @release.receive
      leftover = Bytes.new(4_096)
      while io.read(leftover) > 0
      end
    rescue IO::Error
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
private def open_tunnel_view_websocket(client : HTTP2TestClient, path : String = "/tunnel") : Int32
  stream_id = client.send_request("CONNECT", path, [{":protocol", "websocket"}, {"sec-websocket-version", "13"}], sends_body_later: true)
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

# Runs the block with returned pooled buffers poisoned when
# *reads_into_pooled_buffers*, so a buffer given back while a view still
# reads it shows `POISON_BYTE`, whoever takes it next.
private def poisoning_returned_buffers(reads_into_pooled_buffers : Bool, &) : Nil
  pool = Amber::HTTP2::BufferPool::INSTANCE
  was_poisoning = pool.poisons_returned_buffers?
  pool.poisons_returned_buffers = true if reads_into_pooled_buffers
  begin
    yield
  ensure
    pool.poisons_returned_buffers = was_poisoning
  end
end

# Sends a same-size frame of "b" on *stream_id* and a GET, and waits for
# the GET's answer, so the reader has read both, into the buffer the "a"
# frame was read into; then releases the handler and checks its whole
# chunk is still "a".
private def check_handler_keeps_its_chunk(client : HTTP2TestClient, handler : TunnelViewHandOffHandler, stream_id : Int32) : Nil
  client.send_body(stream_id, Bytes.new(TUNNEL_VIEW_CHUNK_BYTESIZE, 'b'.ord.to_u8), ends_stream: false)
  get_id = client.send_request("GET", "/after")
  client.response(get_id, 5.seconds).body_text.should eq "ok"
  handler.release.send(nil)
  whole_chunk = handler.whole_chunk_read.receive
  whole_chunk.count('b').should eq 0
  whole_chunk.should eq "a" * TUNNEL_VIEW_CHUNK_BYTESIZE
end

# Waits for *channel*, failing the spec after *timeout* instead of hanging
# when what it waits for never happens.
private def receive_tunnel_view_signal(channel : Channel(Nil), what : String, timeout : Time::Span = 5.seconds) : Nil
  select
  when channel.receive
  when timeout(timeout)
    fail "Timed out after #{timeout} waiting for #{what}"
  end
end

# The hand-off spec, for either way the connection reads: the handler holds
# half of a lent view, the sweep hands reading off, the new reader fiber
# reads a frame of other bytes (and a GET) into the buffer the view came
# from, and the handler's second half must still be its own bytes.
private def check_lent_view_survives_hand_off(reads_into_pooled_buffers : Bool) : Nil
  handler = TunnelViewHandOffHandler.new
  poisoning_returned_buffers(reads_into_pooled_buffers) do
    serving_tunnel_view_connection(handler, reads_into_pooled_buffers) do |client, _connection|
      stream_id = open_tunnel_view_websocket(client)
      client.send_body(stream_id, Bytes.new(TUNNEL_VIEW_CHUNK_BYTESIZE, 'a'.ord.to_u8), ends_stream: false)
      receive_tunnel_view_signal(handler.half_read, "the handler to read half the chunk")
      # The handler works past the 50 ms inline serve limit: the sweep hands
      # reading to a reader fiber.
      tunnel_view_eventually { live_tunnel_view_reader_count >= 1 }.should be_true
      check_handler_keeps_its_chunk(client, handler, stream_id)
    end
  end
end

# The spec for a chunk that arrives after reading was handed off: a second
# stream is open, so a reader fiber reads the chunk, lent, and a handler
# without the right to read takes it (the tunnel's handler, or a POST's
# handler fiber when *reads_a_post_body*). The gate holds the reader just
# before its next read until the handler has read half the chunk, as
# another thread may under preview_mt; the reader then reads a frame of
# other bytes into the same buffer, and the handler's second half must
# still be its own bytes.
private def check_chunk_read_after_hand_off_survives(reads_into_pooled_buffers : Bool, reads_a_post_body : Bool) : Nil
  handler = TunnelViewHandOffHandler.new
  poisoning_returned_buffers(reads_into_pooled_buffers) do
    serving_tunnel_view_connection(handler, reads_into_pooled_buffers) do |client, connection|
      if reads_a_post_body
        open_tunnel_view_websocket(client, "/idle")
        stream_id = client.send_request("POST", "/half", sends_body_later: true)
      else
        stream_id = open_tunnel_view_websocket(client)
        client.send_request("POST", "/hold", sends_body_later: true)
      end
      # The tunnel's handler, in its own socket read, sees the second
      # stream and hands reading to a reader fiber, which waits in its read.
      tunnel_view_eventually { live_tunnel_view_reader_count >= 1 }.should be_true
      sleep 50.milliseconds
      TUNNEL_VIEW_READ_GATE.arm(connection)
      client.send_body(stream_id, Bytes.new(TUNNEL_VIEW_CHUNK_BYTESIZE, 'a'.ord.to_u8), ends_stream: false)
      has_reached_gate = false
      begin
        receive_tunnel_view_signal(TUNNEL_VIEW_READ_GATE.reached, "the reader to reach the gate")
        has_reached_gate = true
        # A gate that tripped on an earlier read holds the reader before the
        # chunk arrives: the handler never reads half of it, and this fails.
        receive_tunnel_view_signal(handler.half_read, "the handler to read half the chunk")
      ensure
        TUNNEL_VIEW_READ_GATE.opened.send(nil) if has_reached_gate
      end
      check_handler_keeps_its_chunk(client, handler, stream_id)
    end
  end
end

# The spec for the end of an inline serve: a fiber the tunnel's handler
# started holds half of a lent view when the handler returns; the reader
# then reads on in the same fiber, a frame of other bytes into the buffer
# the view came from, and the spawned fiber's second half must still be its
# own bytes, before the body raises `StreamClosedError`.
private def check_spawned_reader_keeps_its_view(reads_into_pooled_buffers : Bool) : Nil
  handler = TunnelViewHandOffHandler.new
  poisoning_returned_buffers(reads_into_pooled_buffers) do
    serving_tunnel_view_connection(handler, reads_into_pooled_buffers) do |client, _connection|
      stream_id = open_tunnel_view_websocket(client, "/spawned")
      client.send_body(stream_id, Bytes.new(TUNNEL_VIEW_CHUNK_BYTESIZE, 'a'.ord.to_u8), ends_stream: false)
      # The handler returned, so the server ended its side of the stream.
      tunnel_view_eventually { client.stream(stream_id).has_ended? }.should be_true
      client.send_body(stream_id, Bytes.new(TUNNEL_VIEW_CHUNK_BYTESIZE, 'b'.ord.to_u8), ends_stream: false)
      get_id = client.send_request("GET", "/after")
      client.response(get_id, 5.seconds).body_text.should eq "ok"
      handler.release.send(nil)
      whole_chunk = handler.whole_chunk_read.receive
      whole_chunk[0, TUNNEL_VIEW_CHUNK_BYTESIZE].count('b').should eq 0
      whole_chunk.should eq "a" * TUNNEL_VIEW_CHUNK_BYTESIZE + "(raised Amber::HTTP2::StreamClosedError)"
    end
  end
end

describe "Amber::HTTP2::RequestBody's view on an inline tunnel" do
  describe "a hand-off while the handler holds half of a lent view" do
    it "leaves the handler's bytes unchanged when the reader fiber reads the ReadBuffer again (h2c)" do
      check_lent_view_survives_hand_off(reads_into_pooled_buffers: false)
    end

    it "leaves the handler's bytes unchanged when the reader fiber waits on plaintext, then reads the ReadBuffer again (as over TLS)" do
      check_lent_view_survives_hand_off(reads_into_pooled_buffers: true)
    end
  end

  describe "a chunk a reader fiber read after reading was handed off" do
    it "keeps the tunnel handler's bytes when the reader reads the ReadBuffer again (h2c)" do
      check_chunk_read_after_hand_off_survives(reads_into_pooled_buffers: false, reads_a_post_body: false)
    end

    it "keeps the tunnel handler's bytes when the reader waits on plaintext, then reads the ReadBuffer again (as over TLS)" do
      check_chunk_read_after_hand_off_survives(reads_into_pooled_buffers: true, reads_a_post_body: false)
    end

    it "keeps a POST handler fiber's bytes when the reader reads the ReadBuffer again (h2c)" do
      check_chunk_read_after_hand_off_survives(reads_into_pooled_buffers: false, reads_a_post_body: true)
    end

    it "keeps a POST handler fiber's bytes when the reader waits on plaintext, then reads the ReadBuffer again (as over TLS)" do
      check_chunk_read_after_hand_off_survives(reads_into_pooled_buffers: true, reads_a_post_body: true)
    end
  end

  describe "the end of an inline serve while a fiber the handler started reads a lent view" do
    it "keeps that fiber's bytes when the reader reads the ReadBuffer again (h2c), then raises" do
      check_spawned_reader_keeps_its_view(reads_into_pooled_buffers: false)
    end

    it "keeps that fiber's bytes when the reader waits on plaintext, then reads the ReadBuffer again (as over TLS), then raises" do
      check_spawned_reader_keeps_its_view(reads_into_pooled_buffers: true)
    end
  end

  describe "flow control while read chunks wait behind unread ones" do
    it "credits only the bytes the handler has taken, never the chunks still queued" do
      frame = masked_tunnel_view_frame(TUNNEL_VIEW_CHUNK_BYTESIZE)
      # Sized from the stream window below: the handler consumes C bytes,
      # with W/4 <= C < W/2, while Q more wait unread; crediting the
      # consumed bytes sends no WINDOW_UPDATE, crediting them twice would.
      window = 65_535
      consumed_count = (window * 3 // 10) // frame.size + 1
      queued_count = consumed_count
      handler = TunnelViewCreditHandler.new(consumed_count)
      serving_tunnel_view_connection(handler, reads_into_pooled_buffers: false) do |client, connection|
        connection.policy.limits.initial_window_size.should eq window
        client.settings_received.receive
        stream_id = open_tunnel_view_websocket(client)
        (consumed_count + queued_count).times { client.send_body(stream_id, frame, ends_stream: false) }
        # The handler waits past the inline serve limit, so a reader fiber
        # brings every chunk in before the handler reads any.
        tunnel_view_eventually { live_tunnel_view_reader_count >= 1 }.should be_true
        sleep 100.milliseconds
        handler.start.send(nil)
        handler.consumed.receive
        sleep 200.milliseconds
        queued_bytesize = frame.size * queued_count
        client.stream_send_window(stream_id).should be <= window - queued_bytesize
        handler.release.send(nil)
      end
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
