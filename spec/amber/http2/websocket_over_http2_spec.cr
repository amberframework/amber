require "../../spec_helper"
require "../../support/http2_test_client"

# WebSockets over HTTP/2 (RFC 8441 extended CONNECT), served by
# `DualProtocolServer` through Amber's pipeline and socket routes, and
# opened with `Amber::HTTP2::Client#open_websocket` over h2c.

private alias H2 = ::Mica::HTTP2

# What the echo socket saw close, by the close code the client sent.
private H2WS_CLOSE_EVENTS = Channel(String).new(16)

# Registers, on the live router, the socket route that echoes text and binary
# messages; "close-me" makes the server close the WebSocket itself. It is
# registered per router, not held in a constant: a spec that calls
# `Amber::Server.reset_instance` replaces the router, and under Crystal 1.20
# the constant was built on the router that reset discarded (404 here).
private def register_h2ws_echo_socket : Nil
  return if Amber::Server.router.socket_routes.any? { |socket_route| socket_route[:path] == "/h2ws/echo" }
  Amber::WebSockets::Server::Handler.new("/h2ws/echo") do |socket, context|
    socket.on_message do |message|
      if message == "close-me"
        socket.close(HTTP::WebSocket::CloseCode::GoingAway, "server closes")
      elsif message == "nap"
        # Busy with its own work, away from reading, longer than any
        # inline serve limit a spec sets.
        sleep 2.seconds
        socket.send("awake")
      elsif message == "big-close"
        # Send a deliberately malformed frame directly on the tunnel.
        # The production writer now refuses this payload before writing.
        raw = HTTP::WebSocket::Protocol.new(socket.@ws.@io, sync_close: false)
        raw.close(HTTP::WebSocket::CloseCode::NormalClosure, "y" * 1_000_000)
      else
        socket.send("#{context.request.method} #{message}")
      end
    end
    socket.on_binary { |bytes| socket.send(bytes) }
    socket.on_close do |code, _message|
      select
      when H2WS_CLOSE_EVENTS.send(code.to_s)
      else
      end
    end
  end
end

private class H2WSHelloController < Amber::Controller::Base
  def show : String
    response.content_type = "text/plain"
    "hello #{params[:id]}"
  end
end

# The pipeline every spec here serves: a GET route next to the socket
# routes (the echo socket above, and `UserSocket` with its channel).
private def h2ws_pipeline : Amber::Pipe::Pipeline
  register_h2ws_echo_socket
  register_h2ws_flood_socket
  register_h2ws_bigcast_socket
  register_h2ws_sink_socket
  register_h2ws_stall_socket
  register_h2ws_fiber_socket
  register_h2ws_flood_close_socket
  register_h2ws_napcast_socket
  register_h2ws_lone_close_socket
  Amber::Server.router.draw :h2ws_spec do
    get "/h2ws/hello/:id", H2WSHelloController, :show
    websocket "/h2ws/user", UserSocket
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build :h2ws_spec { }
  pipeline.prepare_pipelines
  pipeline
end

private def serving_h2ws(config : Amber::Configuration::HTTP2Config = Amber::Configuration::HTTP2Config.new,
                         handler : HTTP::Handler = h2ws_pipeline, &)
  server = Amber::HTTP2::DualProtocolServer.new(handler, config)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "h2ws spec server") { server.listen }
  begin
    yield server, address.port
  ensure
    server.close unless server.closed?
  end
end

# Serves every connection to a loopback port with a bare `ServeConnection`
# of the spec pipeline whose inline serve limit is *inline_serve_limit*,
# for the block, which gets the port. Each connection is also sent to
# *accepted_connections*, when given.
private def serving_h2ws_connections(inline_serve_limit : Time::Span = Amber::HTTP2::ServeConnection::INLINE_SERVE_LIMIT,
                                     accepted_connections : Channel(Amber::HTTP2::ServeConnection)? = nil, &)
  listener = TCPServer.new("127.0.0.1", 0)
  handler = h2ws_pipeline
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  spawn(name: "h2ws spec listener") do
    while socket = listener.accept?
      connection = Amber::HTTP2::ServeConnection.new(socket, handler, policy, inline_serve_limit: inline_serve_limit)
      accepted_connections.try &.send(connection)
      spawn(name: "h2ws spec connection") { connection.perform }
    end
  end
  begin
    yield listener.local_address.port
  ensure
    listener.close
  end
end

# The error `H2WSFailingSocket` raises: no `IO::Error`, as a TLS layer's
# own error need not be one.
private class H2WSReadFailure < Exception
end

# A server-side socket whose next read, once `#fails_next_read?` is set,
# raises `H2WSReadFailure` after the bytes arrived.
private class H2WSFailingSocket < IO
  property? fails_next_read = false

  def initialize(@socket : TCPSocket)
  end

  def read(slice : Bytes) : Int32
    count = @socket.read(slice)
    if fails_next_read?
      @fails_next_read = false
      raise H2WSReadFailure.new("the socket read failed")
    end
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

# Serves every connection to a loopback port with a bare `ServeConnection`
# of the spec pipeline over an `H2WSFailingSocket`, which it sends to
# *accepted_sockets*, for the block, which gets the port.
private def serving_failing_h2ws_connections(accepted_sockets : Channel(H2WSFailingSocket), &)
  listener = TCPServer.new("127.0.0.1", 0)
  handler = h2ws_pipeline
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  spawn(name: "h2ws spec failing listener") do
    while socket = listener.accept?
      failing_socket = H2WSFailingSocket.new(socket)
      accepted_sockets.send(failing_socket)
      connection = Amber::HTTP2::ServeConnection.new(failing_socket, handler, policy)
      spawn(name: "h2ws spec connection") { connection.perform }
    end
  end
  begin
    yield listener.local_address.port
  ensure
    listener.close
  end
end

private def h2c_websocket_client(port : Int32) : Amber::HTTP2::Client
  Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 10.seconds)
end

private def raw_h2c_client(port : Int32) : HTTP2TestClient
  socket = TCPSocket.new("127.0.0.1", port)
  socket.tcp_nodelay = true
  HTTP2TestClient.new(socket)
end

private def websocket_connect_fields(protocol : String = "websocket") : Array({String, String})
  [{":protocol", protocol}, {"sec-websocket-version", "13"}]
end

private def eventually(timeout : Time::Span = 5.seconds, &) : Bool
  deadline = Time.instant + timeout
  until yield
    return false if Time.instant > deadline
    sleep 5.milliseconds
  end
  true
end

# Returns how many fibers named *name* have not finished.
private def live_fiber_count(name : String) : Int32
  count = 0
  Fiber.unsafe_each { |fiber| count += 1 if fiber.name == name && !fiber.dead? }
  count
end

# Opens *count* h2c connections with one echo WebSocket each, carries a
# message each way on each, yields while they sit idle, then checks they
# still carry messages and closes them.
private def with_idle_h2ws_connections(count : Int32, &) : Nil
  serving_h2ws do |_server, port|
    forget_close_events
    list_of_clients = Array.new(count) { h2c_websocket_client(port) }
    list_of_sessions = list_of_clients.map_with_index do |client, index|
      session = client.open_websocket("/h2ws/echo")
      session.send("idle #{index}")
      session.receive.should eq "CONNECT idle #{index}"
      session
    end
    yield
    list_of_sessions.each_with_index do |session, index|
      session.send("again #{index}")
      session.receive.should eq "CONNECT again #{index}"
      session.close
    end
    list_of_clients.each(&.close)
  end
end

# Drops close events an earlier spec left behind.
private def forget_close_events : Nil
  loop do
    select
    when H2WS_CLOSE_EVENTS.receive
    else
      break
    end
  end
end

private def next_close_event : String
  select
  when event = H2WS_CLOSE_EVENTS.receive
    event
  when timeout(5.seconds)
    "no close event"
  end
end

# Lets a spec count the streams the client's HTTP/2 connection holds: none
# once every WebSocket and request on it is done, which is what lets the
# connection go idle.
class Amber::HTTP2::Client
  def spec_websocket_connection : Connection?
    @connection_lock.synchronize { @connection }
  end
end

class Amber::HTTP2::Client::Connection
  def spec_open_stream_count : Int32
    @lock.synchronize { @streams.size }
  end

  # Whether a stream waits for flow-control window to send more DATA.
  def spec_has_a_stream_waiting_to_send? : Bool
    @lock.synchronize { !@list_of_streams_waiting_to_send.empty? }
  end
end

# What the flood socket's 200 KB send did: "sent", or "raised" and the
# error's class.
private H2WS_FLOOD_EVENTS  = Channel(String).new(8)
private H2WS_FLOOD_STARTED = Channel(Time::Instant).new(1)

# Registers the socket route whose handler sends 200 KB from another fiber,
# as a broadcast does.
private def register_h2ws_flood_socket : Nil
  return if Amber::Server.router.socket_routes.any? { |socket_route| socket_route[:path] == "/h2ws/flood" }
  Amber::WebSockets::Server::Handler.new("/h2ws/flood") do |socket, _context|
    spawn(name: "h2ws flood sender") do
      begin
        payload = Bytes.new(200_000)
        # Timestamp the sender before it yields to the reader. A late read of
        # the first window must not start a second, independent delay.
        select
        when H2WS_FLOOD_STARTED.send(Time.instant)
        else
        end
        socket.send(payload)
        H2WS_FLOOD_EVENTS.send("sent")
      rescue error
        H2WS_FLOOD_EVENTS.send("raised #{error.class}: #{error.message}")
      end
    end
  end
end

# Answers every extended CONNECT with 200, sends *list_of_frames* as raw
# server WebSocket frames, and reports the close code the client answers
# with (-1 when its next frame is not a close). With *ends_after_frames*,
# it ends its side of the stream right after the frames instead.
private class H2WSRawFramesHandler
  include HTTP::Handler

  getter echoed_close_codes = Channel(Int32).new(1)

  def initialize(@list_of_frames : Array(Bytes), @ends_after_frames : Bool = false)
  end

  def call(context : HTTP::Server::Context) : Nil
    context.response.status = :ok
    context.response.upgrade do |io|
      @list_of_frames.each { |frame| io.write(frame) }
      io.flush
      next if @ends_after_frames
      protocol = HTTP::WebSocket::Protocol.new(io, sync_close: false)
      buffer = Bytes.new(125)
      frame_info = protocol.receive(buffer)
      code = frame_info.opcode.close? && frame_info.size >= 2 ? IO::ByteFormat::NetworkEndian.decode(UInt16, buffer[0, 2]).to_i : -1
      @echoed_close_codes.send(code)
    end
  end
end

# What the bigcast socket's 300 KB send did: "sent", or "raised" and the
# error.
private H2WS_BIGCAST_EVENTS = Channel(String).new(8)

# The sizes of the binary messages the sink socket received.
private H2WS_SINK_SIZES = Channel(Int32).new(64)

# Registers the socket route that sends 300 KB from another fiber (as a
# broadcast does) while the handler's own fiber waits in `run` for the
# client's next frame.
private def register_h2ws_bigcast_socket : Nil
  return if Amber::Server.router.socket_routes.any? { |socket_route| socket_route[:path] == "/h2ws/bigcast" }
  Amber::WebSockets::Server::Handler.new("/h2ws/bigcast") do |socket, _context|
    spawn(name: "h2ws bigcast sender") do
      sleep 300.milliseconds
      begin
        socket.send(Bytes.new(300_000))
        H2WS_BIGCAST_EVENTS.send("sent")
      rescue error : IO::Error
        H2WS_BIGCAST_EVENTS.send("raised #{error.class}: #{error.message}")
      end
    end
  end
end

# Registers the socket route that only reads, reporting each binary
# message's size.
private def register_h2ws_sink_socket : Nil
  return if Amber::Server.router.socket_routes.any? { |socket_route| socket_route[:path] == "/h2ws/sink" }
  Amber::WebSockets::Server::Handler.new("/h2ws/sink") do |socket, _context|
    socket.on_binary { |bytes| H2WS_SINK_SIZES.send(bytes.size) }
  end
end

# The name of the fiber each WebSocket on the fiber socket ran in.
private H2WS_FIBER_NAMES = Channel(String?).new(8)

# Registers the socket route that reports the fiber its handler runs in.
private def register_h2ws_fiber_socket : Nil
  return if Amber::Server.router.socket_routes.any? { |socket_route| socket_route[:path] == "/h2ws/fiber" }
  Amber::WebSockets::Server::Handler.new("/h2ws/fiber") do |_socket, _context|
    select
    when H2WS_FIBER_NAMES.send(Fiber.current.name)
    else
    end
  end
end

private def next_fiber_name : String?
  select
  when name = H2WS_FIBER_NAMES.receive
    name
  when timeout(5.seconds)
    "no WebSocket ran"
  end
end

# Lets the stall socket handler return.
private H2WS_STALL_RELEASE = Channel(Nil).new(1)

# Registers the socket route whose handler never reads: it waits for
# `H2WS_STALL_RELEASE` (or ten seconds), so the client spends its stream
# window and a large send waits for flow control.
private def register_h2ws_stall_socket : Nil
  return if Amber::Server.router.socket_routes.any? { |socket_route| socket_route[:path] == "/h2ws/stall" }
  Amber::WebSockets::Server::Handler.new("/h2ws/stall") do |_socket, _context|
    select
    when H2WS_STALL_RELEASE.receive
    when timeout(10.seconds)
    end
  end
end

# Lets the stall socket handler of the current spec return.
private def release_stall_socket : Nil
  select
  when H2WS_STALL_RELEASE.send(nil)
  else
  end
end

# Records the actual fiber at each server write. A direct sender may share
# the socket with the queued writer only in the accepting execution context.
# Retain counters and one fiber reference, independent of the payload size.
private class H2WSWriteLog
  @lock = Mutex.new
  @owner = Fiber.current
  @last_writer : Fiber? = nil
  @wrong_owner = false
  @overlap = false
  @writing = false

  # Completed socket bytes span 0 through UInt64::MAX. A seed lets the
  # boundary example reach the final byte without a large allocation.
  def initialize(@written : UInt64 = 0_u64)
  end

  # Counts the slice only after the write completes. A second writer
  # must leave the in-progress marker for the original writer to clear.
  def record(slice : Bytes, &) : Nil
    writer = Fiber.current
    @lock.synchronize do
      if @writing
        @overlap = true
        raise IO::Error.new("overlapping HTTP/2 server writes")
      end
      @writing = true
      @last_writer = writer
      # Crystal 1.22 also enables contexts by default. A fiber may move
      # between workers of the same context while the socket stays there.
      {% if Fiber.has_method?(:execution_context) %}
        @wrong_owner = true unless writer.execution_context.same?(@owner.execution_context)
      {% else %}
        @wrong_owner = true unless Thread.current.same?(@owning_thread)
      {% end %}
    end
    begin
      yield
      @lock.synchronize { @written += slice.size.to_u64 }
    ensure
      @lock.synchronize { @writing = false }
    end
  end

  {% unless Fiber.has_method?(:execution_context) %}
    @owning_thread = Thread.current
  {% end %}

  # A peer can read a write before the server records its bytes. Take
  # both observations under the same lock, leaving it free between polls.
  def checked_bytes(minimum : UInt64 = 0_u64, timeout : Time::Span = 2.seconds) : UInt64
    started = Time.instant
    loop do
      @lock.synchronize do
        @last_writer.should_not be_nil
        @wrong_owner.should be_false
        @overlap.should be_false
        return @written if !@writing && @written >= minimum
      end
      raise IO::Error.new("HTTP/2 server writes did not settle") if Time.instant - started >= timeout
      sleep 1.millisecond
    end
  end
end

private class H2WSWriterTrace < IO
  @writes = H2WSWriteLog.new

  def initialize(@socket : TCPSocket)
  end

  def read(slice : Bytes) : Int32
    @socket.read(slice)
  end

  def write(slice : Bytes) : Nil
    @writes.record(slice) { @socket.write(slice) }
  end

  def checked_bytes(minimum : UInt64 = 0_u64) : UInt64
    @writes.checked_bytes(minimum)
  end

  def flush : Nil
    @socket.flush
  end

  def close_write : Nil
    @socket.close_write
  end

  def close : Nil
    @socket.close
  end

  def closed? : Bool
    @socket.closed?
  end
end

private def tracing_h2ws_writes(&) : Nil
  listener = TCPServer.new("127.0.0.1", 0)
  handler = h2ws_pipeline
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  trace = Channel(H2WSWriterTrace).new(1)
  spawn(name: "traced h2ws listener") do
    if socket = listener.accept?
      listener.close
      socket.tcp_nodelay = true
      observed = H2WSWriterTrace.new(socket)
      trace.send(observed)
      Amber::HTTP2::ServeConnection.new(observed, handler, policy).perform
    end
  end
  client = h2c_websocket_client(listener.local_address.port)
  begin
    forget_close_events
    session = client.open_websocket("/h2ws/echo")
    observed = select
    when accepted = trace.receive
      accepted
    when timeout(5.seconds)
      fail "missing the server writer for the WebSocket"
    end
    yield client, session, observed
  ensure
    client.close
    listener.close unless listener.closed?
  end
end

# A server's (unmasked) close frame whose payload is *code* followed by
# *reason_bytesize* bytes of reason.
private def server_close_frame(code : Int32, reason_bytesize : Int32 = 0) : Bytes
  io = IO::Memory.new
  HTTP::WebSocket::Protocol.new(io).send(Bytes.new(2 + reason_bytesize) { |index| index == 0 ? (code >> 8).to_u8 : (index == 1 ? (code & 0xff).to_u8 : 0x79_u8) }, HTTP::WebSocket::Protocol::Opcode::CLOSE)
  io.to_slice
end

# The close code the client answers *list_of_frames* with.
private def answered_close_code(list_of_frames : Array(Bytes)) : Int32
  handler = H2WSRawFramesHandler.new(list_of_frames)
  code = 0
  serving_h2ws(handler: handler) do |_server, port|
    client = h2c_websocket_client(port)
    session = client.open_websocket("/h2ws/raw")
    receive_within(session).should eq "closed"
    session.receive?.should be_nil
    code = select
    when echoed = handler.echoed_close_codes.receive
      echoed
    when timeout(5.seconds)
      0
    end
    settled_stream_count(client).should eq 0_u8
    client.close
  end
  code
end

# Opens a WebSocket to a server that sends *list_of_frames*, which break
# the protocol: the first `receive?` raises `WebSocketProtocolError`, the
# next returns nil, and the stream is released. Returns the close code the
# client answered with.
private def close_code_after_protocol_error(list_of_frames : Array(Bytes),
                                            max_message_bytesize : Int64 = Amber::HTTP2::Client::DEFAULT_MAX_RESPONSE_BODY_BYTESIZE,
                                            failure : Symbol = :control) : Int32
  handler = H2WSRawFramesHandler.new(list_of_frames)
  code = 0
  serving_h2ws(handler: handler) do |_server, port|
    client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 10.seconds,
      max_response_body_bytesize: max_message_bytesize)
    session = client.open_websocket("/h2ws/raw")
    # Header-only refusals must terminate even if a regression starts
    # waiting for data that the peer never sends.
    completed = Channel(Nil).new(1)
    spawn do
      select
      when completed.receive
      when timeout(10_u8.seconds)
        session.abort
      end
    end
    error = begin
      expect_raises(Amber::HTTP2::Client::WebSocketProtocolError) { session.receive? }
    ensure
      completed.send(nil)
    end
    prefix = "The server broke the WebSocket protocol on stream #{session.stream_id}: "
    expected = case failure
               when :control
                 "#{prefix}WebSocket control frames must be final and at most 125 bytes"
               when :size
                 "The server sent a message over max_message_bytesize (#{max_message_bytesize} bytes) on stream #{session.stream_id}"
               when :reserved
                 "#{prefix}Unexpected reserved WebSocket bits"
               when :length
                 "#{prefix}Invalid WebSocket length"
               when :fragment
                 "#{prefix}Unexpected WebSocket data opcode during message assembly"
               when :text
                 "Invalid UTF-8 in WebSocket text on stream #{session.stream_id}"
               when :reason
                 "Invalid UTF-8 in WebSocket close reason on stream #{session.stream_id}"
               else
                 raise ArgumentError.new("Unknown WebSocket failure #{failure}")
               end
    error.message.should eq expected
    session.receive?.should be_nil
    code = select
    when echoed = handler.echoed_close_codes.receive
      echoed
    when timeout(5.seconds)
      0
    end
    settled_stream_count(client).should eq 0
    client.close
  end
  code
end

private def next_bigcast_event : String
  select
  when event = H2WS_BIGCAST_EVENTS.receive
    event
  when timeout(8.seconds)
    "sender still blocked after 8 s"
  end
end

# A client's masked WebSocket text frame carrying *text*.
private def masked_text_frame(text : String) : Bytes
  io = IO::Memory.new
  HTTP::WebSocket::Protocol.new(io, masked: true).send(text)
  io.to_slice
end

# A raw client that never sends WINDOW_UPDATE for a stream: it opens only
# the connection window, so a stream receives at most its initial window,
# *initial_window_size*. It answers PINGs, so the connection's PING check
# finds it alive.
private def stalled_h2c_client(port : Int32, initial_window_size : Int32 = 65_535) : HTTP2TestClient
  socket = TCPSocket.new("127.0.0.1", port)
  socket.tcp_nodelay = true
  client = HTTP2TestClient.new(socket, initial_window_size)
  client.opens_windows = false
  client.settings_received.receive
  client.send_window_update(0, 10_000_000)
  client
end

# Sends *text* to the server on *stream_id* as one WebSocket frame, leaving
# the stream open.
private def send_websocket_text(client : HTTP2TestClient, stream_id : Int32, text : String) : Nil
  client.write_frame(H2::DataFrame.new(stream_id.to_u32, masked_text_frame(text), end_stream: false))
end

# Returns the next message of *session* as text, "closed" once `receive?`
# returns nil, or "timed out" after *timeout*.
private def receive_within(session : Amber::HTTP2::Client::WebSocketSession, timeout : Time::Span = 5.seconds) : String
  outcome = Channel(String).new(1)
  spawn(name: "h2ws receive within") do
    message = session.receive?
    text = if message.nil?
             "closed"
           elsif message.is_a?(String)
             message
           else
             String.new(message)
           end
    outcome.send(text)
  end
  select
  when text = outcome.receive
    text
  when timeout(timeout)
    "timed out"
  end
end

# Runs one heartbeat of *client_socket*: `beat` is protected, so the call
# is made from inside `Amber::WebSockets`.
module Amber::WebSockets
  def self.spec_beat(client_socket : ClientSocket) : Nil
    client_socket.beat
  end
end

private def next_flood_event : String
  select
  when event = H2WS_FLOOD_EVENTS.receive
    event
  when timeout(6.seconds)
    "still blocked after 6 s"
  end
end

# Returns the open stream count of *client*'s connection, once it reaches 0
# or after two seconds.
private def settled_stream_count(client : Amber::HTTP2::Client) : Int32
  connection = client.spec_websocket_connection
  return -1 unless connection
  eventually(2.seconds) { connection.spec_open_stream_count == 0 }
  connection.spec_open_stream_count
end

# Bounds the wait for the time the sender started its write.
private def next_flood_start : Time::Instant
  select
  when started_at = H2WS_FLOOD_STARTED.receive
    started_at
  when timeout(5.seconds)
    raise "Timed out waiting for the HTTP/2 flood sender"
  end
end

# The write timeout the tunnel flow control examples set
# (`HTTP2Config#ping_timeout`). Credit comes at most halfway through it, so
# the bound on when the credit was sent has the wait itself to spare on a
# loaded runner.
private H2WS_FLOW_CONTROL_WRITE_TIMEOUT = 1.second

# Drops flood events an earlier spec left behind.
private def forget_flood_events : Nil
  loop do
    select
    when H2WS_FLOOD_STARTED.receive
    when H2WS_FLOOD_EVENTS.receive
    else
      break
    end
  end
end

# What the flood-close socket saw close, by close code.
private H2WS_FLOOD_CLOSES = Channel(String).new(8)

# Registers the socket route that sends 200 KB from another fiber (as a
# broadcast does) while its handler waits in `run`, and reports its close
# (the reproduction of amber#1537 review 1, MAJOR 1).
private def register_h2ws_flood_close_socket : Nil
  return if Amber::Server.router.socket_routes.any? { |socket_route| socket_route[:path] == "/h2ws/flood-close" }
  Amber::WebSockets::Server::Handler.new("/h2ws/flood-close") do |socket, _context|
    spawn(name: "h2ws flood-close sender") do
      begin
        socket.send(Bytes.new(200_000))
      rescue error
      end
    end
    socket.on_close do |code, _message|
      select
      when H2WS_FLOOD_CLOSES.send(code.to_s)
      else
      end
    end
  end
end

# Returns the next close code the flood-close socket saw, or a note once
# *timeout* passes.
private def next_flood_close(timeout : Time::Span) : String
  select
  when code = H2WS_FLOOD_CLOSES.receive
    code
  when timeout(timeout)
    "handler still running #{timeout} later"
  end
end

# When the napcast socket's 300 KB send finished.
private H2WS_NAPCAST_SENT = Channel(Time::Instant).new(1)

# Registers the socket route that sends 300 KB from another fiber, 300 ms
# after it opens, and whose handler works for 2 seconds on "nap".
private def register_h2ws_napcast_socket : Nil
  return if Amber::Server.router.socket_routes.any? { |socket_route| socket_route[:path] == "/h2ws/napcast" }
  Amber::WebSockets::Server::Handler.new("/h2ws/napcast") do |socket, _context|
    spawn(name: "h2ws napcast sender") do
      sleep 300.milliseconds
      begin
        socket.send(Bytes.new(300_000))
        select
        when H2WS_NAPCAST_SENT.send(Time.instant)
        else
        end
      rescue error : IO::Error
      end
    end
    socket.on_message do |message|
      sleep 2.seconds if message == "nap"
    end
  end
end

# What the lone-close socket saw close, by close code: a channel of its
# own, so no other spec's late close is taken for it.
private H2WS_LONE_CLOSES = Channel(String).new(8)

# Registers the socket route that echoes text as the echo socket does and
# reports its close.
private def register_h2ws_lone_close_socket : Nil
  return if Amber::Server.router.socket_routes.any? { |socket_route| socket_route[:path] == "/h2ws/lone-close" }
  Amber::WebSockets::Server::Handler.new("/h2ws/lone-close") do |socket, context|
    socket.on_message { |message| socket.send("#{context.request.method} #{message}") }
    socket.on_close do |code, _message|
      select
      when H2WS_LONE_CLOSES.send(code.to_s)
      else
      end
    end
  end
end

# Returns the next close code the lone-close socket saw, or a note once
# *timeout* passes.
private def next_lone_close(timeout : Time::Span = 5.seconds) : String
  select
  when code = H2WS_LONE_CLOSES.receive
    code
  when timeout(timeout)
    "no close event"
  end
end

# Waits until the stalled *client*'s WebSocket on the lone-close route is
# open and its handler is back in its own socket read; returns the stream
# id.
private def open_lone_echo_websocket(client : HTTP2TestClient) : Int32
  stream_id = client.send_request("CONNECT", "/h2ws/lone-close", websocket_connect_fields, sends_body_later: true)
  send_websocket_text(client, stream_id, "hi")
  # "CONNECT hi" in a 2-byte frame header.
  eventually { client.received_data_bytesize.get >= 12 }.should be_true
  sleep 50.milliseconds
  stream_id
end

describe H2WSWriteLog do
  it "refuses an active writer even when the completed byte threshold is met" do
    trace = H2WSWriteLog.new
    trace.@writing.should be_false
    trace.@written.should eq 0_u64
    trace.record(Bytes[1]) do
      trace.@writing.should be_true
      started = Time.instant
      error = expect_raises(IO::Error) { trace.checked_bytes(0_u64, 10.milliseconds) }
      error.message.should eq "HTTP/2 server writes did not settle"
      (Time.instant - started).should be >= 10.milliseconds
      trace.@writing.should be_true
      trace.@written.should eq 0_u64
    end
    trace.@writing.should be_false
    trace.checked_bytes(1_u64).should eq 1_u64
  end

  it "waits for the missing byte even when the writer is idle" do
    trace = H2WSWriteLog.new
    trace.record(Bytes[1]) { nil }
    trace.checked_bytes(1_u64).should eq 1_u64
    started = Time.instant
    error = expect_raises(IO::Error) { trace.checked_bytes(2_u64, 10.milliseconds) }
    error.message.should eq "HTTP/2 server writes did not settle"
    (Time.instant - started).should be >= 10.milliseconds
    trace.@writing.should be_false
    trace.checked_bytes(1_u64).should eq 1_u64
    trace.record(Bytes[2]) do
      trace.@writing.should be_true
      trace.@written.should eq 1_u64
    end
    trace.@writing.should be_false
    trace.checked_bytes(2_u64).should eq 2_u64
  end

  context "at the boundary: the last completed byte" do
    it "keeps the maximum total and releases the writer on overflow" do
      trace = H2WSWriteLog.new(UInt64::MAX - 1_u64)
      trace.@writing.should be_false
      trace.record(Bytes[1]) do
        trace.@writing.should be_true
        trace.@written.should eq UInt64::MAX - 1_u64
      end
      trace.@writing.should be_false
      trace.checked_bytes.should eq UInt64::MAX
      error = expect_raises(OverflowError) do
        trace.record(Bytes[2]) do
          trace.@writing.should be_true
          trace.@written.should eq UInt64::MAX
        end
      end
      error.message.should eq "Arithmetic overflow"
      trace.@writing.should be_false
      trace.checked_bytes.should eq UInt64::MAX
      trace.record(Bytes.empty) { trace.@writing.should be_true }
      trace.checked_bytes.should eq UInt64::MAX
    end
  end

  it "clears an interrupted write and counts only the next completed slice" do
    trace = H2WSWriteLog.new
    trace.@writing.should be_false
    trace.@written.should eq 0_u64
    error = expect_raises(IO::Error) do
      trace.record(Bytes[1, 2]) do
        trace.@writing.should be_true
        trace.@written.should eq 0_u64
        raise IO::Error.new("write failed")
      end
    end
    error.message.should eq "write failed"
    trace.@writing.should be_false
    trace.@written.should eq 0_u64
    trace.record(Bytes[3]) { trace.@writing.should be_true }
    trace.checked_bytes.should eq 1_u64
  end

  it "records the competing writer while the first write is held" do
    trace = H2WSWriteLog.new
    outcome = Channel(String).new(1)
    trace.@overlap.should be_false
    trace.record(Bytes[1]) do
      trace.@writing.should be_true
      spawn(name: "h2ws competing writer") do
        begin
          trace.record(Bytes[2, 3]) { nil }
          outcome.send("second write entered")
        rescue error : IO::Error
          outcome.send(error.message || "missing write error")
        end
      end
      select
      when result = outcome.receive
        result.should eq "overlapping HTTP/2 server writes"
      when timeout(5.seconds)
        fail "the competing writer did not report its result"
      end
      trace.@overlap.should be_true
      trace.@writing.should be_true
      trace.@written.should eq 0_u64
    end
    trace.@writing.should be_false
    trace.@overlap.should be_true
    trace.@written.should eq 1_u64
    trace.record(Bytes[4]) { nil }
    trace.@overlap.should be_true
    trace.@written.should eq 2_u64
  end

  {% if Fiber.has_method?(:execution_context) %}
    it "retains a wrong-context violation after the owner writes again" do
      trace = H2WSWriteLog.new
      trace.record(Bytes[1]) { nil }
      trace.checked_bytes.should eq 1_u64
      observed = Channel(Bool).new(1)
      other = Fiber::ExecutionContext::Isolated.new("HTTP/2 trace control") do
        trace.record(Bytes[2, 3]) do
          observed.send(trace.@writing && trace.@wrong_owner && trace.@written == 1_u64)
        end
      end
      select
      when detected = observed.receive
        detected.should be_true
      when timeout(5.seconds)
        fail "the isolated writer did not report its state"
      end
      other.wait
      trace.@writing.should be_false
      trace.@wrong_owner.should be_true
      trace.@overlap.should be_false
      trace.@written.should eq 3_u64
      trace.record(Bytes[4]) { nil }
      trace.@wrong_owner.should be_true
      trace.@written.should eq 4_u64
    end
  {% end %}
end

describe "WebSockets over HTTP/2 (RFC 8441)" do
  describe "the extended CONNECT fields (RFC 8441 sections 4 and 5)" do
    context "at the boundary: a complete request with version 13" do
      { {"websocket", false}, {"websocket", true}, {"WebSocket", true} }.each do |protocol, sends_origin|
        it "returns 200 for #{protocol} #{sends_origin ? "with the same Origin" : "without Origin"}" do
          serving_h2ws do |_server, port|
            client = raw_h2c_client(port)
            begin
              fields = websocket_connect_fields(protocol)
              fields << {"origin", "http://localhost"} if sends_origin
              stream_id = client.send_request("CONNECT", "/h2ws/echo", fields, sends_body_later: true)
              result = client.stream(stream_id)
              eventually { result.status == 200 }.should be_true
              result.reset_code.should be_nil
              result.header("sec-websocket-accept").should be_nil
            ensure
              client.close
            end
          end
        end
      end
    end

    context "just past the boundary: a missing path or a duplicate protocol" do
      {false, true}.each do |sends_path|
        it "resets only the stream with #{sends_path ? "two protocol fields" : "no path"}" do
          serving_h2ws do |_server, port|
            client = raw_h2c_client(port)
            begin
              fields = websocket_connect_fields
              if sends_path
                fields = [{":protocol", "websocket"}, {":protocol", "websocket"}, {"sec-websocket-version", "13"}]
              end
              stream_id = client.send_request("CONNECT", "/h2ws/echo", fields, sends_body_later: true, sends_path: sends_path)
              client.response(stream_id).reset_code.should eq H2::ErrorCode::ProtocolError.value
              next_stream = client.send_request("GET", "/h2ws/hello/2")
              client.response(next_stream).body_text.should eq "hello 2"
            ensure
              client.close
            end
          end
        end
      end
    end

    context "just past the boundary: an extended CONNECT without :scheme or :authority" do
      {":scheme", ":authority"}.each do |left_out|
        it "resets only the stream when #{left_out} is missing (RFC 8441 section 4)" do
          serving_h2ws do |_server, port|
            client = raw_h2c_client(port)
            begin
              stream_id = client.send_request("CONNECT", "/h2ws/echo", websocket_connect_fields, sends_body_later: true,
                sends_scheme: left_out != ":scheme", sends_authority: left_out != ":authority")
              client.response(stream_id).reset_code.should eq H2::ErrorCode::ProtocolError.value
              next_stream = client.send_request("GET", "/h2ws/hello/2")
              client.response(next_stream).body_text.should eq "hello 2"
            ensure
              client.close
            end
          end
        end
      end
    end

    context "just past the boundary: an unsupported or missing version" do
      {"12", "14", "", nil}.each do |version|
        it "answers #{version.inspect} with 426 and the supported version" do
          serving_h2ws do |_server, port|
            client = raw_h2c_client(port)
            begin
              fields = [{":protocol", "websocket"}]
              fields << {"sec-websocket-version", version} if version
              stream_id = client.send_request("CONNECT", "/h2ws/echo", fields, sends_body_later: true)
              result = client.stream(stream_id)
              eventually { result.status == 426 }.should be_true
              result.header("sec-websocket-version").should eq "13"
            ensure
              client.close
            end
          end
        end
      end

      it "refuses a cross-site origin with 403 despite version 13" do
        serving_h2ws do |_server, port|
          client = raw_h2c_client(port)
          begin
            fields = websocket_connect_fields
            fields << {"origin", "http://other.example"}
            stream_id = client.send_request("CONNECT", "/h2ws/echo", fields, sends_body_later: true)
            eventually { client.stream(stream_id).status == 403 }.should be_true
          ensure
            client.close
          end
        end
      end
    end
  end

  describe "tunnel flow control (RFC 8441 section 5)" do
    context "at the boundary: credit arrives before the 1 s write timeout" do
      {250_u16, 500_u16}.each do |delay|
        it "resumes a blocked send after #{delay} ms" do
          config = Amber::Configuration::HTTP2Config.new
          config.ping_timeout_seconds = H2WS_FLOW_CONTROL_WRITE_TIMEOUT.total_seconds
          serving_h2ws(config) do |_server, port|
            forget_flood_events
            client = stalled_h2c_client(port)
            begin
              stream_id = client.send_request("CONNECT", "/h2ws/flood", websocket_connect_fields, sends_body_later: true)
              started_at = next_flood_start
              eventually { client.received_data_bytesize.get == 65_535 }.should be_true
              # A single long sleep can wake alongside the 1 s deadline
              # on macOS. Poll the sender clock in the same 5 ms increments
              # used for the first window, then check when credit was flushed.
              eventually { Time.instant - started_at >= delay.milliseconds }.should be_true
              client.received_data_bytesize.get.should eq 65_535
              client.stream(stream_id).reset_code.should be_nil
              client.send_window_update(stream_id, 200_000)
              elapsed = Time.instant - started_at
              elapsed.should be >= delay.milliseconds
              elapsed.should be < H2WS_FLOW_CONTROL_WRITE_TIMEOUT # the write timeout setting, twice the longest delay
              next_flood_event.should eq "sent"
              # One unmasked binary frame has a 10-byte header at this size.
              eventually { client.received_data_bytesize.get == 200_010 }.should be_true
              client.stream(stream_id).reset_code.should be_nil
            ensure
              client.close
            end
          end
        end
      end
    end

    context "just past the boundary: the full 1 s elapses without credit" do
      it "ends the writer with StreamClosedError and resets only its stream" do
        config = Amber::Configuration::HTTP2Config.new
        config.ping_timeout_seconds = H2WS_FLOW_CONTROL_WRITE_TIMEOUT.total_seconds
        serving_h2ws(config) do |_server, port|
          forget_flood_events
          client = stalled_h2c_client(port)
          begin
            stream_id = client.send_request("CONNECT", "/h2ws/flood", websocket_connect_fields, sends_body_later: true)
            eventually { client.received_data_bytesize.get == 65_535 }.should be_true
            next_flood_event.should eq "raised Amber::HTTP2::StreamClosedError: HTTP/2 stream #{stream_id} took no bytes for #{H2WS_FLOW_CONTROL_WRITE_TIMEOUT}"
            eventually { client.stream(stream_id).reset_code == H2::ErrorCode::Cancel.value }.should be_true
          ensure
            client.close
          end
        end
      end
    end
  end

  describe "the server" do
    it "advertises SETTINGS_ENABLE_CONNECT_PROTOCOL 1, and not when extended_connect is off" do
      serving_h2ws do |_server, port|
        client = raw_h2c_client(port)
        client.settings_received.receive
        client.list_of_peer_settings.should contain H2::Setting.new(H2::SettingId::EnableConnectProtocol, 1_u32)
        client.close
      end
      config = Amber::Configuration::HTTP2Config.new
      config.allows_extended_connect = false
      serving_h2ws(config) do |_server, port|
        client = raw_h2c_client(port)
        client.settings_received.receive
        client.list_of_peer_settings.map(&.id).should_not contain H2::SettingId::EnableConnectProtocol
        client.close
      end
    end

    it "answers an extended CONNECT with 200 and runs the socket route's handler" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/echo")
        session.response_headers["Sec-WebSocket-Accept"]?.should be_nil
        session.send("ping")
        session.receive.should eq "CONNECT ping"
        session.send(Bytes[1, 2, 3])
        session.receive.should eq Bytes[1, 2, 3]
        session.close
        session.receive?.should be_nil
        next_close_event.should eq "NormalClosure"
        client.close
      end
    end

    it "resets an extended CONNECT with PROTOCOL_ERROR when extended_connect is off" do
      config = Amber::Configuration::HTTP2Config.new
      config.allows_extended_connect = false
      serving_h2ws(config) do |_server, port|
        raw_client = raw_h2c_client(port)
        stream_id = raw_client.send_request("CONNECT", "/h2ws/echo", websocket_connect_fields, sends_body_later: true)
        raw_client.response(stream_id).reset_code.should eq H2::ErrorCode::ProtocolError.value
        raw_client.close

        client = h2c_websocket_client(port)
        expect_raises(Amber::HTTP2::Client::ExtendedConnectUnavailableError, /SETTINGS_ENABLE_CONNECT_PROTOCOL/) do
          client.open_websocket("/h2ws/echo")
        end
        # The connection still serves requests.
        client.get("/h2ws/hello/7").body.should eq "hello 7"
        client.close
      end
    end

    it "resets a request that carries :protocol on a method other than CONNECT" do
      serving_h2ws do |_server, port|
        raw_client = raw_h2c_client(port)
        stream_id = raw_client.send_request("GET", "/h2ws/hello/1", websocket_connect_fields)
        raw_client.response(stream_id).reset_code.should eq H2::ErrorCode::ProtocolError.value
        # A plain GET on the same connection is answered.
        stream_id = raw_client.send_request("GET", "/h2ws/hello/2")
        raw_client.response(stream_id).body_text.should eq "hello 2"
        raw_client.close
      end
    end

    it "serves a WebSocket alone on its connection in the connection's own fiber, not in a handler fiber" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/fiber")
        fiber_name = next_fiber_name
        fiber_name.should_not eq "no WebSocket ran"
        fiber_name.should_not eq "amber.http2.stream"
        session.close
        client.close
      end
    end

    it "keeps no reader fiber besides the handler for a lone idle WebSocket" do
      with_idle_h2ws_connections(3) do
        # The handler reads the socket itself: no stream or reader fiber.
        eventually { live_fiber_count("amber.http2.stream") == 0 && live_fiber_count("amber.http2.reader") == 0 }.should be_true
      end
    end

    it "hands reading back to a lone WebSocket once its send no longer waits for window" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/echo")
        # The 1 MiB echo waits for window, so a reader fiber takes over.
        message = Bytes.new(1_048_576) { |index| (index % 251).to_u8 }
        session.send(message)
        session.receive.should eq message
        # The next read finds the handler waiting and hands reading back.
        session.send("after")
        session.receive.should eq "CONNECT after"
        eventually { live_fiber_count("amber.http2.reader") == 0 }.should be_true
        session.send("again")
        session.receive.should eq "CONNECT again"
        session.close
        session.receive?.should be_nil
        next_close_event.should eq "NormalClosure"
        # The connection's fiber reads on once the WebSocket is over.
        next_session = client.open_websocket("/h2ws/echo")
        next_session.send("next")
        next_session.receive.should eq "CONNECT next"
        next_session.close
        next_session.receive?.should be_nil
        next_close_event.should eq "NormalClosure"
        client.close
      end
    end

    it "ends the connection when a lone WebSocket's own socket read raises an error that is no IO::Error" do
      accepted_sockets = Channel(H2WSFailingSocket).new(1)
      serving_failing_h2ws_connections(accepted_sockets) do |port|
        raw_client = raw_h2c_client(port)
        stream_id = raw_client.send_request("CONNECT", "/h2ws/echo", websocket_connect_fields, sends_body_later: true)
        send_websocket_text(raw_client, stream_id, "hi")
        # "CONNECT hi" in a 2-byte frame header: the handler is back in
        # its own socket read.
        eventually { raw_client.received_data_bytesize.get >= 12 }.should be_true
        accepted_sockets.receive.fails_next_read = true
        raw_client.write_frame(H2::PingFrame.new(9_u64))
        raw_client.wait_until_closed(3.seconds).should be_true
        eventually { live_fiber_count("amber.http2.reader") == 0 }.should be_true
      end
    end

    it "wakes a lone WebSocket's handler when reading comes back on a read with no tunnel data" do
      # A long inline serve limit: no watchdog hand-off rescues a handler
      # that was given reading back and not woken.
      serving_h2ws_connections(inline_serve_limit: 60.seconds) do |port|
        raw_client = stalled_h2c_client(port, initial_window_size: 16)
        stream_id = raw_client.send_request("CONNECT", "/h2ws/echo", websocket_connect_fields, sends_body_later: true)
        # The 30-byte echo outgrows the 16-byte stream window: the
        # handler's send waits, and a reader fiber takes over.
        send_websocket_text(raw_client, stream_id, "x" * 20)
        eventually { raw_client.received_data_bytesize.get >= 16 }.should be_true
        eventually { live_fiber_count("amber.http2.reader") == 1 }.should be_true
        raw_client.send_window_update(stream_id, 1_000_000)
        eventually { raw_client.received_data_bytesize.get >= 30 }.should be_true
        received_bytesize = raw_client.received_data_bytesize.get
        # The handler now waits for its tunnel. A PING carries no tunnel
        # data; the read that brings it in hands reading back.
        sleep 20.milliseconds
        raw_client.write_frame(H2::PingFrame.new(7_u64))
        eventually { live_fiber_count("amber.http2.reader") == 0 }.should be_true
        # The handler reads the socket again: the next message is echoed.
        send_websocket_text(raw_client, stream_id, "after")
        eventually(2.seconds) { raw_client.received_data_bytesize.get >= received_bytesize + 15 }.should be_true
        raw_client.stream(stream_id).reset_code.should be_nil
        raw_client.close
      end
    end

    it "reads on within the inline serve limit while a lone WebSocket's handler works after its own read" do
      serving_h2ws_connections(inline_serve_limit: 50.milliseconds) do |port|
        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/echo")
        session.send("warm")
        session.receive.should eq "CONNECT warm"
        # The watchdog's look at the first inline serve has passed; its next
        # one is a PING timeout away.
        sleep 300.milliseconds
        # The handler reads "nap" in its own socket read, then works for
        # 2 seconds: the connection must hand reading off within the limit.
        session.send("nap")
        sleep 100.milliseconds
        started_at = Time.instant
        client.get("/h2ws/hello/7").body.should eq "hello 7"
        (Time.instant - started_at).should be < 1.second
        session.receive.should eq "awake"
        session.close
        client.close
      end
    end

    it "reads on within the inline serve limit while a lone WebSocket's handler works on what came with reading back" do
      serving_h2ws_connections(inline_serve_limit: 50.milliseconds) do |port|
        raw_client = stalled_h2c_client(port, initial_window_size: 16)
        stream_id = raw_client.send_request("CONNECT", "/h2ws/echo", websocket_connect_fields, sends_body_later: true)
        # The 30-byte echo outgrows the 16-byte stream window: the handler's
        # send waits, and a reader fiber takes over.
        send_websocket_text(raw_client, stream_id, "x" * 20)
        eventually { raw_client.received_data_bytesize.get >= 16 }.should be_true
        eventually { live_fiber_count("amber.http2.reader") == 1 }.should be_true
        raw_client.send_window_update(stream_id, 1_000_000)
        eventually { raw_client.received_data_bytesize.get >= 30 }.should be_true
        # The handler now waits for its tunnel, and the watchdog's look at the
        # reader fiber's start has passed. The read that brings "nap" hands
        # reading back, and the handler works for 2 seconds on it.
        sleep 300.milliseconds
        send_websocket_text(raw_client, stream_id, "nap")
        sleep 100.milliseconds
        started_at = Time.instant
        get_id = raw_client.send_request("GET", "/h2ws/hello/7")
        raw_client.response(get_id, 5.seconds).body_text.should eq "hello 7"
        (Time.instant - started_at).should be < 1.second
        raw_client.stream(stream_id).reset_code.should be_nil
        raw_client.close
      end
    end

    it "reads on while a lone WebSocket's handler works after its own read while a send from another fiber waits for window" do
      # A long inline serve limit: only the hand-off for the waiting sender
      # brings the WINDOW_UPDATE in while the handler works.
      serving_h2ws_connections(inline_serve_limit: 60.seconds) do |port|
        loop do
          select
          when H2WS_NAPCAST_SENT.receive
          else
            break
          end
        end
        raw_client = stalled_h2c_client(port)
        stream_id = raw_client.send_request("CONNECT", "/h2ws/napcast", websocket_connect_fields, sends_body_later: true)
        # The send spends the 64 KiB stream window and waits for more.
        eventually { raw_client.received_data_bytesize.get >= 65_535 }.should be_true
        sleep 50.milliseconds
        # The handler reads "nap" in its own socket read, then works for 2 s.
        send_websocket_text(raw_client, stream_id, "nap")
        sleep 200.milliseconds
        raw_client.send_window_update(stream_id, 1_000_000)
        window_opened_at = Time.instant
        sent_at = select
        when instant = H2WS_NAPCAST_SENT.receive
          instant
        when timeout(5.seconds)
          window_opened_at + 5.seconds
        end
        (sent_at - window_opened_at).should be < 1.second
        raw_client.stream(stream_id).reset_code.should be_nil
        raw_client.close
      end
    end

    it "keeps no writer fiber per idle WebSocket connection" do
      with_idle_h2ws_connections(3) do
        # A writer fiber lives only while frames wait to be written.
        eventually { live_fiber_count("amber.http2.writer") == 0 }.should be_true
      end
    end

    it "checks the deadlines of every idle WebSocket connection from one watchdog fiber" do
      with_idle_h2ws_connections(3) do
        live_fiber_count("amber.http2.watchdog").should eq 1
      end
    end

    it "serves a WebSocket whose extended CONNECT and ended body arrive in one read in the connection's own fiber" do
      serving_h2ws do |_server, port|
        raw_client = raw_h2c_client(port)
        raw_client.settings_received.receive
        # A whole request alone on its connection, a CONNECT included, is
        # served by the reader.
        raw_client.send_request_with_body_at_once("CONNECT", "/h2ws/fiber", websocket_connect_fields, Bytes.empty)
        fiber_name = next_fiber_name
        fiber_name.should_not eq "no WebSocket ran"
        fiber_name.should_not eq "amber.http2.stream"
        raw_client.close
      end
    end

    it "answers 404 for a path with no socket route" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        error = expect_raises(Amber::HTTP2::Client::WebSocketRefusedError, "The server refused the WebSocket with 404") { client.open_websocket("/h2ws/missing") }
        error.status.should eq HTTP::Status::NOT_FOUND
        client.close
      end
    end

    it "carries a 1 MiB message each way under flow control (64 KiB stream windows)" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/echo")
        message = Bytes.new(1_048_576) { |index| (index % 251).to_u8 }
        session.send(message)
        session.receive.should eq message
        session.close
        session.receive?.should be_nil
        next_close_event.should eq "NormalClosure"
        client.close
      end
    end

    it "traces completed server writes when it carries a 1 MiB message each way under flow control (64 KiB stream windows)" do
      tracing_h2ws_writes do |client, session, trace|
        original = client.spec_websocket_connection || fail "missing the original WebSocket connection"
        before = trace.checked_bytes
        message = Bytes.new(1_048_576) { |index| (index % 251).to_u8 }
        session.closed?.should be_false
        session.send(message)
        session.closed?.should be_false
        session.receive.should eq message
        session.closed?.should be_false
        session.close
        session.receive?.should be_nil
        next_close_event.should eq "NormalClosure"
        session.closed?.should be_true
        settled_stream_count(client).should eq 0
        before_get = trace.checked_bytes(before + 1_048_576_u64 + 1_u64)
        before_get.should be > before + 1_048_576_u64
        client.get("/h2ws/hello/3").body.should eq "hello 3"
        original.same?(client.spec_websocket_connection).should be_true
        trace.checked_bytes(before_get + 1_u64).should be > before_get
      end
    end

    it "closes cleanly when the server closes the WebSocket" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/echo")
        session.send("close-me")
        session.receive?.should be_nil
        session.closed?.should be_true
        next_close_event.should eq "GoingAway"
        # The stream is released; the connection goes on.
        client.get("/h2ws/hello/3").body.should eq "hello 3"
        client.close
      end
    end

    it "ends the handler when the client resets the stream" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/echo")
        session.send("before")
        session.receive.should eq "CONNECT before"
        session.abort
        next_close_event.should eq "AbnormalClosure"
        client.get("/h2ws/hello/4").body.should eq "hello 4"
        client.close
      end
    end

    it "carries several WebSockets and GETs on one connection" do
      serving_h2ws do |server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        list_of_sessions = Array.new(5) { client.open_websocket("/h2ws/echo") }
        list_of_sessions.map(&.stream_id).uniq.size.should eq 5
        results = Channel(Bool).new(25)
        list_of_sessions.each_with_index do |session, index|
          spawn do
            ok = (1..3).all? do |round|
              session.send("s#{index}r#{round}")
              session.receive == "CONNECT s#{index}r#{round}"
            end
            results.send(ok)
          end
        end
        20.times do |index|
          spawn { results.send(client.get("/h2ws/hello/#{index}").body == "hello #{index}") }
        end
        Array.new(25) { results.receive }.all?.should be_true
        server.http2_connection_count.should eq 1
        list_of_sessions.each do |session|
          session.close
          session.receive?.should be_nil
        end
        5.times { next_close_event.should eq "NormalClosure" }
        client.close
      end
    end

    it "reaches a ClientSocket's channel: a join, then a broadcast arrives" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/user")
        session.send({event: "join", topic: "user_room:8441"}.to_json)
        list_of_messages = Channel(String).new(8)
        spawn(name: "h2ws receiver") do
          while message = session.receive?
            list_of_messages.send(message.is_a?(String) ? message : String.new(message))
          end
        end
        # The broadcast reaches only joined sockets; repeat until the join lands.
        received = nil
        eventually do
          UserSocket.broadcast("message", "user_room:8441", "msg:new", {"message" => "over h2"})
          select
          when message = list_of_messages.receive
            received = message
            true
          when timeout(200.milliseconds)
            false
          end
        end.should be_true
        received.to_s.should contain "over h2"
        session.close
        client.close
      end
    end

    # The HTTP/2 twin of spec/amber/websockets/server_spec.cr: the extended
    # CONNECT goes through the same `Handler`, so its socket is a
    # `Connection` too, and text reaches `on_text_bytes` as bytes.
    it "hands the socket a Connection, whose text bytes reach on_text_bytes" do
      unless Amber::Server.router.socket_routes.any? { |socket_route| socket_route[:path] == "/h2ws/bytes" }
        Amber::WebSockets::Server.create_endpoint("/h2ws/bytes", BytesReadingSocket)
      end
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/bytes")
        client_socket = registered_server_socket(BytesReadingSocket)
        client_socket.socket.is_a?(Amber::WebSockets::Connection).should be_true
        session.send("über h2 ✓")
        wait_until { client_socket.list_of_text_byte_messages.size >= 1 }
        client_socket.list_of_text_byte_messages.should eq ["über h2 ✓"]
        session.close
        session.receive?.should be_nil
        wait_until { Amber::WebSockets::ClientSockets.client_sockets.empty? }
        client.close
      end
    ensure
      Amber::WebSockets::ClientSockets.clear_disconnected_connections
    end
  end

  # HTTP/2 twins of the HTTP/1.1 constraint specs in
  # spec/amber/pipes/security_headers_spec.cr: an extended CONNECT is held
  # to what a GET handshake is held to.
  describe "route constraints" do
    it "holds a handshake to the constraint of an HTTP route on the same path" do
      Amber::WebSockets::Server.create_endpoint("/h2ws/guarded", UserSocket)
      pipeline = Amber::Pipe::Pipeline.new
      pipeline.build :web do
        plug Amber::Pipe::SecurityHeaders.new
      end
      pipeline.build :h2ws_guarded do
        plug Amber::Pipe::Logger.new
      end
      Amber::Server.router.draw :h2ws_guarded do
        constraint Amber::Router::Constraints::Header.new("X-H2WS-Spec", "yes") do
          get "/h2ws/guarded", HelloController, :index
        end
      end
      pipeline.prepare_pipelines

      serving_h2ws(handler: pipeline) do |_server, port|
        raw_client = raw_h2c_client(port)
        stream_id = raw_client.send_request("CONNECT", "/h2ws/guarded", websocket_connect_fields, sends_body_later: true)
        refused = raw_client.response(stream_id)
        refused.status.should eq 404
        refused.header("x-frame-options").should eq "DENY"
        raw_client.close

        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/guarded", HTTP::Headers{"X-H2WS-Spec" => "yes"})
        session.close
        session.receive?.should be_nil
        client.close
      end
    end

    it "holds a socket-only handshake to the constraint block it was declared in" do
      pipeline = Amber::Pipe::Pipeline.new
      pipeline.build :web do
        plug Amber::Pipe::SecurityHeaders.new
      end
      Amber::Server.router.draw :web do
        constraint Amber::Router::Constraints::Header.new("X-H2WS-Spec", "yes") do
          websocket "/h2ws/declared-guarded", UserSocket
        end
      end
      pipeline.prepare_pipelines

      serving_h2ws(handler: pipeline) do |_server, port|
        raw_client = raw_h2c_client(port)
        stream_id = raw_client.send_request("CONNECT", "/h2ws/declared-guarded", websocket_connect_fields, sends_body_later: true)
        refused = raw_client.response(stream_id)
        refused.status.should eq 404
        refused.header("x-frame-options").should eq "DENY"
        raw_client.close

        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/declared-guarded", HTTP::Headers{"X-H2WS-Spec" => "yes"})
        session.close
        session.receive?.should be_nil
        client.close
      end
    end
  end

  describe "a client that never opens its stream window" do
    it "ends a server send within the write timeout and resets the stream" do
      config = Amber::Configuration::HTTP2Config.new
      config.ping_timeout_seconds = 1.0
      serving_h2ws(config) do |_server, port|
        forget_flood_events
        raw_client = stalled_h2c_client(port)
        stream_id = raw_client.send_request("CONNECT", "/h2ws/flood", websocket_connect_fields, sends_body_later: true)
        next_flood_event.should eq "raised Amber::HTTP2::StreamClosedError: HTTP/2 stream #{stream_id} took no bytes for #{1_u8.second}"
        eventually { raw_client.stream(stream_id).reset_code == H2::ErrorCode::Cancel.value }.should be_true
        raw_client.close
      end
    end

    it "keeps broadcasting to the other subscribers of the topic" do
      config = Amber::Configuration::HTTP2Config.new
      config.ping_timeout_seconds = 1.0
      topic = "user_room:stalled_window"
      join = {event: "join", topic: topic}.to_json
      serving_h2ws(config) do |_server, port|
        raw_client = stalled_h2c_client(port)
        stream_id = raw_client.send_request("CONNECT", "/h2ws/user", websocket_connect_fields, sends_body_later: true)
        send_websocket_text(raw_client, stream_id, join)
        eventually { Amber::WebSockets::ClientSockets.get_subscribers_for_topic(topic).size == 1 }.should be_true

        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/user")
        session.send(join)
        eventually { Amber::WebSockets::ClientSockets.get_subscribers_for_topic(topic).size == 2 }.should be_true

        # More than the stalled client's 64 KiB stream window.
        payload = "x" * 100_000
        broadcast_done = Channel(Nil).new(1)
        spawn(name: "h2ws stalled broadcast") do
          UserSocket.broadcast("message", topic, "msg:new", {"message" => payload})
          broadcast_done.send(nil)
        end
        has_returned = select
        when broadcast_done.receive
          true
        when timeout(6.seconds)
          false
        end
        has_returned.should be_true

        received = ""
        eventually(6.seconds) do
          text = receive_within(session, 6.seconds)
          received = text
          text.includes?("msg:new") || text == "closed" || text == "timed out"
        end
        received.should contain "msg:new"
        session.close
        client.close
        raw_client.close
      end
    end

    it "lets the heartbeat disconnect it" do
      config = Amber::Configuration::HTTP2Config.new
      config.ping_timeout_seconds = 1.0
      serving_h2ws(config) do |_server, port|
        list_of_known_ids = Amber::WebSockets::ClientSockets.client_sockets.keys
        # A stream window of 0: not one byte of DATA reaches the client.
        raw_client = stalled_h2c_client(port, initial_window_size: 0)
        raw_client.send_request("CONNECT", "/h2ws/user", websocket_connect_fields, sends_body_later: true)
        eventually { (Amber::WebSockets::ClientSockets.client_sockets.keys - list_of_known_ids).size == 1 }.should be_true
        socket_id = (Amber::WebSockets::ClientSockets.client_sockets.keys - list_of_known_ids).first
        client_socket = Amber::WebSockets::ClientSockets.client_sockets[socket_id]

        beat_done = Channel(Nil).new(1)
        spawn(name: "h2ws stalled heartbeat") do
          Amber::WebSockets.spec_beat(client_socket)
          beat_done.send(nil)
        end
        has_returned = select
        when beat_done.receive
          true
        when timeout(6.seconds)
          false
        end
        has_returned.should be_true
        Amber::WebSockets::ClientSockets.client_sockets.has_key?(socket_id).should be_false
        raw_client.close
      ensure
        Amber::WebSockets::ClientSockets.clear_disconnected_connections
      end
    end
  end

  describe "a lone WebSocket whose stream the server ends while its handler reads the socket" do
    # amber#1537 review 1, MAJOR 1: the handler's read must not outlast the
    # server's end of its stream.
    it "ends the handler soon after a send from another fiber resets its stream, while the client stays silent" do
      config = Amber::Configuration::HTTP2Config.new
      config.ping_timeout_seconds = 1.0
      serving_h2ws(config) do |_server, port|
        raw_client = stalled_h2c_client(port)
        raw_client.answers_pings = false
        stream_id = raw_client.send_request("CONNECT", "/h2ws/flood-close", websocket_connect_fields, sends_body_later: true)
        eventually(4.seconds) { raw_client.stream(stream_id).reset_code == H2::ErrorCode::Cancel.value }.should be_true
        next_flood_close(3.seconds).should eq "AbnormalClosure"
        raw_client.close
      end
    end

    it "keeps the connection's other streams when a send resets a WebSocket that is no longer alone" do
      config = Amber::Configuration::HTTP2Config.new
      config.ping_timeout_seconds = 1.0
      serving_h2ws(config) do |_server, port|
        raw_client = stalled_h2c_client(port)
        flood_id = raw_client.send_request("CONNECT", "/h2ws/flood-close", websocket_connect_fields, sends_body_later: true)
        eventually { raw_client.received_data_bytesize.get >= 65_535 }.should be_true
        echo_id = raw_client.send_request("CONNECT", "/h2ws/echo", websocket_connect_fields, sends_body_later: true)
        eventually(4.seconds) { raw_client.stream(flood_id).reset_code == H2::ErrorCode::Cancel.value }.should be_true
        next_flood_close(3.seconds).should eq "AbnormalClosure"
        received_bytesize = raw_client.received_data_bytesize.get
        send_websocket_text(raw_client, echo_id, "still here")
        # "CONNECT still here" in a 2-byte frame header.
        eventually(2.seconds) { raw_client.received_data_bytesize.get >= received_bytesize + 20 }.should be_true
        raw_client.stream(echo_id).reset_code.should be_nil
        raw_client.list_of_goaways.should be_empty
        raw_client.close
      end
    end

    it "ends the handler at once when the server aborts the connection, while the client keeps its socket open" do
      accepted_connections = Channel(Amber::HTTP2::ServeConnection).new(1)
      serving_h2ws_connections(accepted_connections: accepted_connections) do |port|
        raw_client = stalled_h2c_client(port)
        raw_client.closes_when_server_closes = false
        connection = SpecSignal.receive_or_fail(accepted_connections, "the server's HTTP/2 connection")
        open_lone_echo_websocket(raw_client)
        aborted_at = Time.instant
        connection.abort
        next_lone_close.should eq "AbnormalClosure"
        (Time.instant - aborted_at).should be < 500.milliseconds
        raw_client.close
      end
    end

    it "ends the handler at once when a deadline expires, while the client keeps its socket open" do
      config = Amber::Configuration::HTTP2Config.new
      config.ping_timeout_seconds = 1.0
      serving_h2ws(config) do |_server, port|
        raw_client = stalled_h2c_client(port)
        raw_client.closes_when_server_closes = false
        raw_client.answers_pings = false
        open_lone_echo_websocket(raw_client)
        # The liveness PING goes unanswered: the PING timeout expires.
        goaway = select
        when frame = raw_client.goaway_received.receive
          frame
        when timeout(5.seconds)
          nil
        end
        goaway.should_not be_nil
        expired_at = Time.instant
        next_lone_close.should eq "AbnormalClosure"
        (Time.instant - expired_at).should be < 500.milliseconds
        raw_client.close
      end
    end
  end

  describe "a graceful drain" do
    it "sends each open WebSocket a 1001 close at once, then ends its stream" do
      serving_h2ws do |server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/echo")
        session.send("before the drain")
        session.receive.should eq "CONNECT before the drain"

        server.close
        # drain_timeout is 30 s; the close arrives long before it.
        receive_within(session, 5.seconds).should eq "closed"
        next_close_event.should eq "GoingAway"
        settled_stream_count(client).should eq 0
        client.close
      end
    end
  end

  describe "the client" do
    it "releases the stream after a client-initiated close, and the connection goes idle" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/echo")
        session.send("hi")
        session.receive.should eq "CONNECT hi"
        session.close
        session.receive?.should be_nil
        settled_stream_count(client).should eq 0
        client.close
      end
    end

    it "releases the stream after a server-initiated close" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/echo")
        session.send("close-me")
        session.receive?.should be_nil
        settled_stream_count(client).should eq 0
        client.close
      end
    end

    it "releases the stream when close is called again after the close handshake" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/echo")
        session.close
        session.close
        session.receive?.should be_nil
        session.close
        settled_stream_count(client).should eq 0
        client.close
      end
    end

    it "decodes a close frame that arrives between the fragments of a message on its own" do
      # The first fragment of a text message, then a close frame (1001).
      handler = H2WSRawFramesHandler.new([Bytes[0x01, 0x03, 0x68, 0x65, 0x6c], Bytes[0x88, 0x02, 0x03, 0xe9]])
      serving_h2ws(handler: handler) do |_server, port|
        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/interleaved")
        session.receive?.should be_nil
        echoed_code = select
        when code = handler.echoed_close_codes.receive
          code
        when timeout(5.seconds)
          0
        end
        echoed_code.should eq 1001
        client.close
      end
    end

    it "raises WebSocketProtocolError for a close frame over 125 bytes, after a 1002 close, and releases the stream" do
      # 200 bytes arrive in one read; 1 MB in many, the first not final.
      close_code_after_protocol_error([server_close_frame(1000, 198)]).should eq 1002
      close_code_after_protocol_error([server_close_frame(1000, 1_000_000)]).should eq 1002
    end

    it "raises WebSocketProtocolError for a 200-byte ping, after a 1002 close, and releases the stream" do
      ping_frame = Bytes.new(4 + 200, 0x70_u8)
      ping_frame[0] = 0x89
      ping_frame[1] = 126
      ping_frame[2] = 0
      ping_frame[3] = 200
      close_code_after_protocol_error([ping_frame]).should eq 1002
    end

    it "raises WebSocketProtocolError for a fragmented ping (FIN clear), after a 1002 close, and releases the stream" do
      close_code_after_protocol_error([Bytes[0x09, 0x01, 0x41]]).should eq 1002
    end

    it "raises WebSocketProtocolError for a message over max_message_bytesize, after a 1009 close, and releases the stream" do
      text_frame = Bytes.new(4 + 2_000, 0x61_u8)
      text_frame[0] = 0x81
      text_frame[1] = 126
      text_frame[2] = (2_000 >> 8).to_u8
      text_frame[3] = (2_000 & 0xff).to_u8
      close_code_after_protocol_error([text_frame], max_message_bytesize: 1_000_i64, failure: :size).should eq 1009
    end

    it "returns nil and releases the stream when the server ends its side inside a frame header's 16-bit or 64-bit length" do
      # A binary frame header cut off after one byte of its 2-byte, then of
      # its 8-byte, extended payload length.
      {Bytes[0x82, 0x7E, 0x01], Bytes[0x82, 0x7F, 0x00, 0x00, 0x01]}.each do |cut_off_header|
        handler = H2WSRawFramesHandler.new([cut_off_header], ends_after_frames: true)
        serving_h2ws(handler: handler) do |_server, port|
          client = h2c_websocket_client(port)
          session = client.open_websocket("/h2ws/raw")
          session.receive?.should be_nil
          session.receive?.should be_nil
          settled_stream_count(client).should eq 0
          client.close
        end
      end
    end

    it "raises WebSocketProtocolError and closes with 1002 when the server sends a 1 MB close" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/echo")
        session.send("big-close")
        expect_raises(Amber::HTTP2::Client::WebSocketProtocolError, "The server broke the WebSocket protocol on stream #{session.stream_id}: WebSocket control frames must be final and at most 125 bytes") { session.receive? }
        session.receive?.should be_nil
        next_close_event.should eq "ProtocolError"
        settled_stream_count(client).should eq 0
        client.close
      end
    end

    it "traces completed server writes when it raises WebSocketProtocolError and closes with 1002 when the server sends a 1 MB close" do
      tracing_h2ws_writes do |client, session, trace|
        original = client.spec_websocket_connection || fail "missing the original WebSocket connection"
        before = trace.checked_bytes
        stream_id = session.stream_id
        stream = original.@lock.synchronize { original.@core.@streams[stream_id] }
        original.@lock.synchronize { stream.received_content_bytes }.should eq 0_u64
        session.closed?.should be_false
        session.send("big-close")
        message = "The server broke the WebSocket protocol on stream #{session.stream_id}: WebSocket control frames must be final and at most 125 bytes"
        error = expect_raises(Amber::HTTP2::Client::WebSocketProtocolError) { session.receive? }
        error.message.should eq message
        session.closed?.should be_true
        session.receive?.should be_nil
        next_close_event.should eq "ProtocolError"
        settled_stream_count(client).should eq 0
        before_get = trace.checked_bytes(before + 10_u64 + 2_u64 + 1_000_000_u64)
        before_get.should be >= before + 1_000_012_u64
        # Mica counts DATA payload only. Read the closed stream before
        # another GET can reuse it. The unmasked Close consists of a
        # ten-byte extended header, two status bytes and the reason. The
        # server then answers the client's 1002 with an empty two-byte
        # Close before it ends the stream.
        original.@lock.synchronize do
          stream.id.should eq stream_id
          stream.received_content_bytes.to_u64.should eq 10_u64 + 2_u64 + 1_000_000_u64 + 2_u64
        end
        client.get("/h2ws/hello/3").body.should eq "hello 3"
        original.same?(client.spec_websocket_connection).should be_true
        trace.checked_bytes(before_get + 1_u64).should be > before_get
      end
    end

    it "answers a close code the protocol forbids sending with 1002, and echoes a valid one" do
      {0, 999, 1004, 1005, 1006, 1015, 1016, 2999, 5000}.each do |forbidden_code|
        answered_close_code([server_close_frame(forbidden_code)]).should eq 1002
      end
      {1000, 1001, 1003, 1007, 1014, 3000, 4999}.each do |valid_code|
        answered_close_code([server_close_frame(valid_code)]).should eq valid_code
      end
    end

    it "completes a 300 KB send while another fiber waits in receive?" do
      serving_h2ws do |_server, port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 3.seconds)
        session = client.open_websocket("/h2ws/sink")
        spawn(name: "h2ws idle receiver") do
          session.receive?
        rescue IO::Error
        end
        sleep 300.milliseconds
        outcome = begin
          session.send(Bytes.new(300_000))
          "sent"
        rescue error : IO::Error
          "raised #{error.class}: #{error.message}"
        end
        arrived = select
        when size = H2WS_SINK_SIZES.receive
          "#{size} bytes"
        when timeout(5.seconds)
          "nothing"
        end
        client.close
        {outcome, arrived}.should eq({"sent", "300000 bytes"})
      end
    end
    it "ends a receive? waiting in another fiber as soon as the session is aborted" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/sink")
        outcome = Channel(String).new(1)
        spawn(name: "h2ws aborted receiver") do
          message = session.receive?
          outcome.send(message.nil? ? "nil" : "a message")
        rescue error : IO::Error
          outcome.send("raised #{error.class}")
        end
        sleep 300.milliseconds
        session.abort
        receiver = select
        when value = outcome.receive
          value
        when timeout(1.second)
          "still waiting 1 s after abort"
        end
        receiver.should eq "nil"
        expect_raises(IO::Error, "The WebSocket is closed") { session.send("after abort") }
        settled_stream_count(client).should eq 0
        client.close
      end
    end

    it "returns from abort at once while a send waits for flow-control window, and the send fails" do
      serving_h2ws do |_server, port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 8.seconds)
        session = client.open_websocket("/h2ws/stall")
        sender_outcome = Channel(String).new(1)
        spawn(name: "h2ws stalled sender") do
          session.send(Bytes.new(50_000_000))
          sender_outcome.send("sent")
        rescue error : IO::Error
          sender_outcome.send(error.class.name)
        end
        begin
          # The send spends the 64 KiB stream window, then waits.
          connection = client.spec_websocket_connection || fail "the WebSocket has no HTTP/2 connection"
          eventually { connection.spec_has_a_stream_waiting_to_send? } || fail "the send never waited for flow-control window"
          started_at = Time.instant
          session.abort
          abort_duration = Time.instant - started_at
          sender = select
          when value = sender_outcome.receive
            value
          when timeout(1.second)
            "sender still waiting 1 s after abort"
          end
        ensure
          release_stall_socket
          client.close
        end
        {abort_duration < 500.milliseconds, sender}.should eq({true, "Amber::HTTP2::Client::StreamClosedError"})
      end
    end

    # Stdlib checks the mask bit of a received frame from Crystal 1.22.0
    # on; 1.20 and 1.21 unmask a server frame and return it as a message.
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      it "raises WebSocketProtocolError for a masked server frame, after a 1002 close, and releases the stream" do
        # A masked text frame "hi": a server never masks (RFC 6455 section 5.1).
        handler = H2WSRawFramesHandler.new([Bytes[0x81, 0x82, 0x01, 0x02, 0x03, 0x04, 0x69 ^ 0x01, 0x69 ^ 0x02]])
        serving_h2ws(handler: handler) do |_server, port|
          client = h2c_websocket_client(port)
          session = client.open_websocket("/h2ws/raw")
          expect_raises(Amber::HTTP2::Client::WebSocketProtocolError, "The server broke the WebSocket protocol on stream #{session.stream_id}: Protocol error: expected unmasked frame") { session.receive? }
          session.receive?.should be_nil
          echoed_code = select
          when code = handler.echoed_close_codes.receive
            code
          when timeout(5.seconds)
            0
          end
          echoed_code.should eq 1002
          settled_stream_count(client).should eq 0
          client.close
        end
      end
    {% end %}

    it "raises WebSocketProtocolError for a reserved opcode, after a 1002 close, and releases the stream" do
      # Opcode 0x3 is reserved for further non-control frames.
      handler = H2WSRawFramesHandler.new([Bytes[0x83, 0x00]])
      serving_h2ws(handler: handler) do |_server, port|
        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/raw")
        expect_raises(Amber::HTTP2::Client::WebSocketProtocolError, "The server broke the WebSocket protocol on stream #{session.stream_id}: Reserved WebSocket opcode 3") { session.receive? }
        session.receive?.should be_nil
        echoed_code = select
        when code = handler.echoed_close_codes.receive
          code
        when timeout(5.seconds)
          0
        end
        echoed_code.should eq 1002
        settled_stream_count(client).should eq 0
        client.close
      end
    end
  end

  describe "a send from another fiber while the handler waits in run" do
    it "completes once the client opens the stream window, without a reset" do
      config = Amber::Configuration::HTTP2Config.new
      config.ping_timeout_seconds = 2.0
      serving_h2ws(config) do |_server, port|
        raw_client = stalled_h2c_client(port)
        stream_id = raw_client.send_request("CONNECT", "/h2ws/bigcast", websocket_connect_fields, sends_body_later: true)
        # The 300 KB send spends the 64 KiB stream window, then waits.
        eventually { raw_client.received_data_bytesize.get >= 65_535 }.should be_true
        # One WINDOW_UPDATE credits the rest.
        raw_client.send_window_update(stream_id, 10_000_000)
        next_bigcast_event.should eq "sent"
        eventually { raw_client.received_data_bytesize.get >= 300_000 }.should be_true
        raw_client.stream(stream_id).reset_code.should be_nil
        # The handler was in its socket read while the sender waited, so
        # its read brought the WINDOW_UPDATE in: no reader fiber started,
        # and two fibers never read the socket at once.
        live_fiber_count("amber.http2.reader").should eq 0
        raw_client.close
      end
    end

    it "reaches an Amber client that reads it" do
      config = Amber::Configuration::HTTP2Config.new
      config.ping_timeout_seconds = 2.0
      serving_h2ws(config) do |_server, port|
        client = h2c_websocket_client(port)
        session = client.open_websocket("/h2ws/bigcast")
        received = Channel(Int32).new(1)
        spawn(name: "h2ws bigcast receiver") do
          message = session.receive?
          received.send(message.is_a?(Bytes) ? message.size : -1)
        end
        size = select
        when value = received.receive
          value
        when timeout(8.seconds)
          0
        end
        size.should eq 300_000
        next_bigcast_event.should eq "sent"
        client.close
      end
    end
  end
end

# Keeps the response of an extended CONNECT and, from inside the tunnel its
# upgrade opened, tries every way the kept response could reach the stream
# (design S4a); reports each outcome, then writes "tunnel open" to the
# tunnel.
private class H2KeptResponseTunnelHandler
  include HTTP::Handler

  getter list_of_outcomes = Channel(Array(String)).new(1)

  def call(context : HTTP::Server::Context) : Nil
    kept = context.response
    kept.status = :ok
    kept.upgrade do |io|
      list_of_outcomes = [] of String
      list_of_outcomes << outcome { kept.print "from the kept response"; kept.flush }
      list_of_outcomes << outcome { kept.output.write "from the kept output".to_slice }
      list_of_outcomes << outcome { kept.upgrade { |_io| } }
      list_of_outcomes << outcome { kept.respond_with_status(:internal_server_error) }
      kept_stream_response = kept.as(Amber::HTTP2::StreamResponse)
      list_of_outcomes << outcome { kept_stream_response.reset_stream_with_internal_error }
      @list_of_outcomes.send(list_of_outcomes)
      io.write "tunnel open".to_slice
      io.flush
    end
  end

  private def outcome(&) : String
    yield
    "wrote"
  rescue error : IO::Error
    error.class.name
  end
end

# Answers an extended CONNECT with 200 while a fiber it started is still
# writing the response's body, held back by a stream window the client never
# opens, and asks for an upgrade anyway (design S5a).
private class H2UpgradeWithWriteInFlightHandler
  include HTTP::Handler

  getter has_upgrade_handler_run = Channel(Nil).new(1)
  getter writer_outcome = Channel(String).new(1)

  def call(context : HTTP::Server::Context) : Nil
    response = context.response.as(Amber::HTTP2::StreamResponse)
    response.status = :ok
    spawn(name: "h2ws writer in flight") do
      response.write(Bytes.new(200_000, 0x61_u8))
      @writer_outcome.send("wrote")
    rescue HTTP::Server::ClientError
      # The reset ended the write: its wait raised StreamClosedError,
      # which the output reports as a client error.
      @writer_outcome.send("raised")
    end
    deadline = Time.instant + 5.seconds
    until response.writes_in_flight? || Time.instant > deadline
      sleep 1.millisecond
    end
    has_upgrade_handler_run = @has_upgrade_handler_run
    response.upgrade_handler = ->(_io : IO) do
      has_upgrade_handler_run.send(nil)
      nil
    end
  end
end

describe "The response of an extended CONNECT once its tunnel opens" do
  it "is retired before the tunnel opens: a kept response or output writes nowhere and resets no stream (design S4a)" do
    handler = H2KeptResponseTunnelHandler.new
    serving_h2ws(handler: handler) do |_server, port|
      raw_client = raw_h2c_client(port)
      stream_id = raw_client.send_request("CONNECT", "/h2ws/kept", websocket_connect_fields, sends_body_later: true)
      list_of_outcomes = select
      when outcomes = handler.list_of_outcomes.receive
        outcomes
      when timeout(5.seconds)
        [] of String
      end
      list_of_outcomes.should eq ["IO::Error", "IO::Error", "IO::Error", "IO::Error", "Amber::HTTP2::StreamClosedError"]
      result = raw_client.response(stream_id)
      result.status.should eq 200
      result.reset_code.should be_nil
      result.body_text.should eq "tunnel open"
      raw_client.close
    end
  end

  it "resets the stream instead of opening the tunnel while a write of the response is in flight (design S5a)" do
    handler = H2UpgradeWithWriteInFlightHandler.new
    serving_h2ws(handler: handler) do |_server, port|
      client = stalled_h2c_client(port)
      stream_id = client.send_request("CONNECT", "/h2ws/in-flight", websocket_connect_fields, sends_body_later: true)
      result = client.response(stream_id)
      result.reset_code.should eq H2::ErrorCode::InternalError.value
      writer_outcome = select
      when outcome = handler.writer_outcome.receive
        outcome
      when timeout(5.seconds)
        "still waiting"
      end
      writer_outcome.should eq "raised"
      has_run = select
      when handler.has_upgrade_handler_run.receive
        true
      when timeout(200.milliseconds)
        false
      end
      has_run.should be_false
      client.close
    end
  end
end

module Amber::HTTP2
  describe ServeConnection do
    describe "#give_back_response_before_tunnel" do
      it "keeps no response output on a connection once its stream became a WebSocket tunnel" do
        accepted_connections = Channel(ServeConnection).new(1)
        serving_h2ws_connections(accepted_connections: accepted_connections) do |port|
          client = h2c_websocket_client(port)
          session = client.open_websocket("/h2ws/echo")
          connection = SpecSignal.receive_or_fail(accepted_connections, "the server's HTTP/2 connection")
          session.send("lease")
          session.receive.should eq "CONNECT lease"
          # The 32 KiB output went back to the server's pool at the hand-off
          # (HTTP/1.1 frees its own before the upgrade handler runs).
          connection.spare_output.should be_nil
          connection.@response_pool.idle_count.should eq 1
          session.close
          client.close
        end
      end
    end

    describe "#start_inline_tunnel_clock" do
      it "queues no watchdog check when a lone WebSocket's handler reads the socket, and the sweep drops the connection once the handler waits" do
        accepted_connections = Channel(ServeConnection).new(1)
        serving_h2ws_connections(inline_serve_limit: 50.milliseconds, accepted_connections: accepted_connections) do |port|
          client = h2c_websocket_client(port)
          session = client.open_websocket("/h2ws/echo")
          connection = SpecSignal.receive_or_fail(accepted_connections, "the server's HTTP/2 connection")
          session.send("warm")
          session.receive.should eq "CONNECT warm"
          # The watchdog's looks at the first inline serve have passed; its
          # next one is a PING timeout (20 s) away, and the sweep has let go.
          settled = eventually do
            next_due_at = connection.watchdog_due_at
            !next_due_at.nil? && next_due_at - Time.instant > 10.seconds &&
              !InlineTunnelSweep::INSTANCE.lists_at_work?(connection)
          end
          settled || fail "the watchdog never moved its next look a PING timeout away"
          due_at = connection.watchdog_due_at.should_not be_nil
          3.times do |index|
            session.send("read #{index}")
            session.receive.should eq "CONNECT read #{index}"
            sleep 60.milliseconds
          end
          # Each read stamped the handler's clock and queued no check of the
          # connection; the sweep dropped it once its handler waited again.
          connection.watchdog_due_at.should eq due_at
          eventually { !InlineTunnelSweep::INSTANCE.lists_at_work?(connection) }.should be_true
          eventually { !InlineTunnelSweep::INSTANCE.queued? }.should be_true
          session.close
          client.close
        end
      end
    end
  end
end

private class H2WSFragmentPingProbe
  include HTTP::Handler
  getter pong = Channel(String).new(1)
  getter resume = Channel(Nil).new(1)
  property? exceeds_allowance = false
  getter close_payload = Channel(Bytes).new(1)

  def call(context : HTTP::Server::Context) : Nil
    context.response.status = :ok
    context.response.upgrade do |io|
      protocol = HTTP::WebSocket::Protocol.new(io, sync_close: false)
      protocol.send("start".to_slice, HTTP::WebSocket::Protocol::Opcode::TEXT, HTTP::WebSocket::Protocol::Flags::None)
      protocol.ping("between")
      buffer = Bytes.new(125_u8)
      packet = protocol.receive(buffer)
      next unless packet.opcode.pong? && packet.final
      pong.send(String.new(buffer[0, packet.size]))
      select
      when resume.receive
        if exceeds_allowance?
          # Only the final continuation header. A client waiting for its
          # four payload bytes cannot send the required Close in time.
          io.write(Bytes[0x80, 4])
          io.flush
          closing = protocol.receive(buffer)
          close_payload.send(buffer[0, closing.size].dup) if closing.opcode.close? && closing.final
          next
        end
        protocol.send("end".to_slice, HTTP::WebSocket::Protocol::Opcode::CONTINUATION)
        protocol.send("nextfull")
        protocol.send(Bytes[0xff, 0x00], HTTP::WebSocket::Protocol::Opcode::BINARY)
      when timeout(5_u8.seconds)
      end
    end
  end
end

private class H2WSPingProbe
  include HTTP::Handler
  getter pong = Channel(String).new(1)

  def initialize(@payload : String)
  end

  def call(context : HTTP::Server::Context) : Nil
    context.response.status = :ok
    context.response.upgrade do |io|
      protocol = HTTP::WebSocket::Protocol.new(io, sync_close: false)
      protocol.ping(@payload)
      buffer = Bytes.new(125)
      packet = protocol.receive(buffer)
      if packet.opcode.pong? && packet.final
        pong.send(String.new(buffer[0, packet.size]))
        protocol.send("open")
      end
    end
  end
end

# Records the actual client control frames after unmasking them. A text
# response acknowledges a Ping before the client starts its next operation.
private class H2WSClientControlProbe
  include HTTP::Handler
  getter pings = [] of String
  getter closes = [] of String

  def call(context : HTTP::Server::Context) : Nil
    context.response.status = :ok
    context.response.upgrade do |io|
      protocol = HTTP::WebSocket::Protocol.new(io, sync_close: false)
      bytes = Bytes.new(125_u8)
      loop do
        packet = protocol.receive(bytes)
        break unless packet.final
        payload = bytes[0, packet.size]
        if packet.opcode.ping?
          pings << String.new(payload)
          protocol.send("received")
        elsif packet.opcode.close?
          code = IO::ByteFormat::NetworkEndian.decode(UInt16, payload)
          closes << "#{code} #{String.new(payload + 2)}"
          protocol.close(HTTP::WebSocket::CloseCode::NormalClosure)
          break
        else
          break
        end
      end
    end
  end
end

describe Amber::HTTP2::Client do
  describe "#open_websocket" do
    it "rejects the first positive payload at a zero-byte cap" do
      close_code_after_protocol_error([Bytes[0x81, 1]], 0_i64, :size).should eq 1009
    end

    context "at the boundary: zero and the largest configured message allowance" do
      {0_i64, Int64::MAX}.each do |limit|
        it "accepts a message within #{limit} bytes and releases the stream" do
          text = limit == 0 ? "" : "x"
          frame = IO::Memory.new
          HTTP::WebSocket::Protocol.new(frame).send(text)
          handler = H2WSRawFramesHandler.new([frame.to_slice], ends_after_frames: true)
          serving_h2ws(handler: handler) do |_server, port|
            client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, max_response_body_bytesize: limit)
            begin
              session = client.open_websocket("/h2ws/raw")
              session.max_message_bytesize.should eq limit
              session.receive?.should eq text
              session.receive?.should be_nil
              settled_stream_count(client).should eq 0_u8
            ensure
              client.close
            end
          end
        end
      end
    end

    context "just past the boundary: a negative configured message allowance" do
      it "refuses before dialing and permits the same client to retry" do
        handler = H2WSRawFramesHandler.new([Bytes[0x81, 1, 97]], ends_after_frames: true)
        serving_h2ws(handler: handler) do |_server, port|
          client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true)
          begin
            client.protocol.should be_nil
            failure = expect_raises(ArgumentError) { client.max_response_body_bytesize = -1_i64 }
            failure.message.should eq "max_response_body_bytesize must be nonnegative"
            client.max_response_body_bytesize.should eq Amber::HTTP2::Client::DEFAULT_MAX_RESPONSE_BODY_BYTESIZE.to_u64
            client.protocol.should be_nil
            client.spec_websocket_connection.should be_nil
            client.max_response_body_bytesize = 1_i64
            session = client.open_websocket("/h2ws/raw")
            session.receive?.should eq "a"
            session.receive?.should be_nil
            settled_stream_count(client).should eq 0_u8
          ensure
            client.close
          end
        end
      end
    end
  end
end

describe Amber::HTTP2::Client::WebSocketSession do
  describe ".validate_message_limit" do
    it "permits a single byte" do
      Amber::HTTP2::Client::WebSocketSession.validate_message_limit(1_i64).should be_nil
    end

    context "at the boundary: the full client setting range" do
      it "accepts zero and Int64::MAX without allocating a message" do
        Amber::HTTP2::Client::WebSocketSession.validate_message_limit(0_i64).should be_nil
        Amber::HTTP2::Client::WebSocketSession.validate_message_limit(Int64::MAX).should be_nil
      end
    end

    context "just past the boundary: a negative allowance" do
      it "refuses before converting the signed configuration" do
        failure = expect_raises(ArgumentError) do
          Amber::HTTP2::Client::WebSocketSession.validate_message_limit(-1_i64)
        end
        failure.message.should eq "WebSocket message limit must be nonnegative, got -1"
      end
    end
  end

  describe "#ping" do
    it "sends an empty control and keeps the session usable" do
      handler = H2WSClientControlProbe.new
      serving_h2ws(handler: handler) do |_server, port|
        client = h2c_websocket_client(port)
        begin
          session = client.open_websocket("/h2ws/client-controls")
          session.ping
          session.receive?.should eq "received"
          handler.pings.should eq [""]
          session.close
          session.receive?.should be_nil
          handler.closes.should eq ["1000 "]
          settled_stream_count(client).should eq 0_u8
        ensure
          client.close
        end
      end
    end

    context "at the boundary: 125 ping bytes" do
      it "preserves the final complete multibyte character" do
        handler = H2WSClientControlProbe.new
        serving_h2ws(handler: handler) do |_server, port|
          client = h2c_websocket_client(port)
          begin
            session = client.open_websocket("/h2ws/client-controls")
            payload = "x" * 123 + "é"
            session.ping(payload)
            session.receive?.should eq "received"
            handler.pings.should eq [payload]
            session.close
            session.receive?.should be_nil
            settled_stream_count(client).should eq 0_u8
          ensure
            client.close
          end
        end
      end
    end

    context "just past the boundary: 126 ping bytes" do
      it "rejects without writing and accepts the next ping" do
        handler = H2WSClientControlProbe.new
        serving_h2ws(handler: handler) do |_server, port|
          client = h2c_websocket_client(port)
          begin
            session = client.open_websocket("/h2ws/client-controls")
            failure = expect_raises(ArgumentError) { session.ping("x" * 124 + "é") }
            failure.message.should eq "WebSocket Ping payload exceeds 125 bytes"
            session.closed?.should be_false
            handler.pings.should be_empty
            session.ping("retry")
            session.receive?.should eq "received"
            handler.pings.should eq ["retry"]
            session.close
            session.receive?.should be_nil
            settled_stream_count(client).should eq 0_u8
          ensure
            client.close
          end
        end
      end
    end
  end

  describe "#close" do
    it "sends the normal code exactly once" do
      handler = H2WSClientControlProbe.new
      serving_h2ws(handler: handler) do |_server, port|
        client = h2c_websocket_client(port)
        begin
          session = client.open_websocket("/h2ws/client-controls")
          session.close
          session.close
          session.receive?.should be_nil
          handler.closes.should eq ["1000 "]
          settled_stream_count(client).should eq 0_u8
        ensure
          client.close
        end
      end
    end

    context "at the boundary: 123 reason bytes and a two-byte code" do
      it "sends every reason byte with the highest application code" do
        handler = H2WSClientControlProbe.new
        serving_h2ws(handler: handler) do |_server, port|
          client = h2c_websocket_client(port)
          begin
            session = client.open_websocket("/h2ws/client-controls")
            reason = "x" * 121 + "é"
            session.close(HTTP::WebSocket::CloseCode.new(4999), reason)
            session.closed?.should be_true
            session.receive?.should be_nil
            handler.closes.should eq ["4999 #{reason}"]
            settled_stream_count(client).should eq 0_u8
          ensure
            client.close
          end
        end
      end
    end

    context "just past the boundary: an invalid code or 124 reason bytes" do
      {999, 1004, 1005, 1006, 1015, 1016, 2999, 5000}.each do |code|
        it "keeps the session open when a close with #{code} is refused" do
          handler = H2WSClientControlProbe.new
          serving_h2ws(handler: handler) do |_server, port|
            client = h2c_websocket_client(port)
            begin
              session = client.open_websocket("/h2ws/client-controls")
              session.closed?.should be_false
              failure = expect_raises(ArgumentError) do
                session.close(HTTP::WebSocket::CloseCode.new(code))
              end
              # The standard enum constructor refuses 5000 before dispatch.
              expected = code == 5000 ? "Invalid HTTP::WebSocket::CloseCode: 5000" : "Invalid WebSocket close code #{code}"
              failure.message.should eq expected
              session.closed?.should be_false
              handler.closes.should be_empty
              session.ping("retry")
              session.receive?.should eq "received"
              handler.pings.should eq ["retry"]
              session.close
              session.receive?.should be_nil
              handler.closes.should eq ["1000 "]
              settled_stream_count(client).should eq 0_u8
            ensure
              client.close
            end
          end
        end
      end

      it "leaves the tunnel open for a valid retry" do
        handler = H2WSClientControlProbe.new
        serving_h2ws(handler: handler) do |_server, port|
          client = h2c_websocket_client(port)
          begin
            session = client.open_websocket("/h2ws/client-controls")
            failure = expect_raises(ArgumentError) { session.close(HTTP::WebSocket::CloseCode::AbnormalClosure) }
            failure.message.should eq "Invalid WebSocket close code 1006"
            session.closed?.should be_false
            failure = expect_raises(ArgumentError) { session.close(HTTP::WebSocket::CloseCode::NormalClosure, "x" * 122 + "é") }
            failure.message.should eq "WebSocket close reason exceeds 123 bytes"
            session.closed?.should be_false
            handler.closes.should be_empty
            session.ping("still open")
            session.receive?.should eq "received"
            handler.pings.should eq ["still open"]
            session.close(HTTP::WebSocket::CloseCode::NormalClosure, "retry")
            session.receive?.should be_nil
            handler.closes.should eq ["1000 retry"]
            settled_stream_count(client).should eq 0_u8
          ensure
            client.close
          end
        end
      end
    end
  end

  describe "#receive?" do
    it "delivers one text message and releases the stream at EOF" do
      handler = H2WSRawFramesHandler.new([Bytes[0x81, 1, 97]], ends_after_frames: true)
      serving_h2ws(handler: handler) do |_server, port|
        client = h2c_websocket_client(port)
        begin
          session = client.open_websocket("/h2ws/raw")
          session.receive?.should eq "a"
          session.receive?.should be_nil
          settled_stream_count(client).should eq 0
        ensure
          client.close
        end
      end
    end
    context "at the boundary: a complete message" do
      it "uses the remaining byte and resets the allowance for a second message" do
        frames = [Bytes[0x01, 2, 97, 98], Bytes[0x80, 1, 99], Bytes[0x81, 3, 100, 101, 102]]
        handler = H2WSRawFramesHandler.new(frames, ends_after_frames: true)
        serving_h2ws(handler: handler) do |_server, port|
          client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 10.seconds, max_response_body_bytesize: 3_i64)
          begin
            session = client.open_websocket("/h2ws/raw")
            session.receive?.should eq "abc"
            session.receive?.should eq "def"
            session.receive?.should be_nil
            settled_stream_count(client).should eq 0_u8
          ensure
            client.close
          end
        end
      end

      it "pongs while a message is pending, completes it once and switches to binary" do
        handler = H2WSFragmentPingProbe.new
        serving_h2ws(handler: handler) do |_server, port|
          client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 10.seconds, max_response_body_bytesize: 8_i64)
          begin
            session = client.open_websocket("/h2ws/interleave")
            completed = Channel(String).new(1)
            reader = spawn { completed.send(receive_within(session)) }
            pong = select
            when value = handler.pong.receive
              value
            when timeout(5_u8.seconds)
              "missing pong"
            end
            pong.should eq "between"
            reader.dead?.should be_false
            handler.resume.send(nil)
            select
            when text = completed.receive
              text.should eq "startend"
            when timeout(5_u8.seconds)
              fail "the continued message did not finish"
            end
            session.receive?.should eq "nextfull"
            session.receive?.should eq Bytes[0xff, 0x00]
            session.receive?.should be_nil
            settled_stream_count(client).should eq 0_u8
          ensure
            client.close
          end
        end
      end

      it "keeps an empty data message available across a nonempty Pong at zero credit" do
        frames = [Bytes[0x01, 0], Bytes[0x8a, 1, 112], Bytes[0x80, 0]]
        handler = H2WSRawFramesHandler.new(frames, ends_after_frames: true)
        serving_h2ws(handler: handler) do |_server, port|
          client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 10.seconds, max_response_body_bytesize: 0_i64)
          begin
            session = client.open_websocket("/h2ws/raw")
            session.receive?.should eq ""
            session.receive?.should be_nil
            settled_stream_count(client).should eq 0_u8
          ensure
            client.close
          end
        end
      end

      it "receives the first complete 64-bit frame length and releases its stream" do
        text = "x" * 65_536
        wire = IO::Memory.new
        HTTP::WebSocket::Protocol.new(wire).send(text)
        wire.to_slice[1].should eq 127_u8
        handler = H2WSRawFramesHandler.new([wire.to_slice], ends_after_frames: true)
        serving_h2ws(handler: handler) do |_server, port|
          client = h2c_websocket_client(port)
          begin
            session = client.open_websocket("/h2ws/raw")
            session.receive?.should eq text
            session.receive?.should be_nil
            settled_stream_count(client).should eq 0_u8
          ensure
            client.close
          end
        end
      end

      {0_u16, 1000_u16}.each do |size|
        it "accepts #{size} text bytes within the 1000-byte cap" do
          text = "x" * size
          wire = IO::Memory.new
          HTTP::WebSocket::Protocol.new(wire).send(text)
          handler = H2WSRawFramesHandler.new([wire.to_slice], ends_after_frames: true)
          serving_h2ws(handler: handler) do |_server, port|
            client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 10.seconds, max_response_body_bytesize: 1000_i64)
            begin
              session = client.open_websocket("/h2ws/raw")
              session.receive?.should eq text
              session.receive?.should be_nil
              settled_stream_count(client).should eq 0
            ensure
              client.close
            end
          end
        end
      end

      it "assembles 1000 bytes with a split UTF-8 character" do
        wire = IO::Memory.new
        writer = HTTP::WebSocket::Protocol.new(wire)
        writer.send(("x" * 998 + "\xc3").to_slice, HTTP::WebSocket::Protocol::Opcode::TEXT, HTTP::WebSocket::Protocol::Flags::None)
        writer.send(Bytes[0xa9], HTTP::WebSocket::Protocol::Opcode::CONTINUATION)
        handler = H2WSRawFramesHandler.new([wire.to_slice], ends_after_frames: true)
        serving_h2ws(handler: handler) do |_server, port|
          client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 10.seconds, max_response_body_bytesize: 1000_i64)
          begin
            session = client.open_websocket("/h2ws/raw")
            session.receive?.should eq("x" * 998 + "é")
            session.receive?.should be_nil
            settled_stream_count(client).should eq 0
          ensure
            client.close
          end
        end
      end

      it "answers empty and two-byte close frames with 1000" do
        answered_close_code([Bytes[0x88, 0]]).should eq 1000
        answered_close_code([Bytes[0x88, 2, 3, 232]]).should eq 1000
      end

      {0_u8, 125_u8}.each do |size|
        it "echoes every byte of a #{size}-byte control ping before closing" do
          payload = "p" * size
          handler = H2WSPingProbe.new(payload)
          serving_h2ws(handler: handler) do |_server, port|
            client = h2c_websocket_client(port)
            begin
              session = client.open_websocket("/h2ws/ping-probe")
              session.receive?.should eq "open"
              handler.pong.receive.should eq payload
              session.receive?.should be_nil
              settled_stream_count(client).should eq 0
            ensure
              client.close
            end
          end
        end
      end
    end

    context "just past the boundary: the client ends an invalid stream" do
      it "keeps three bytes available across a Ping and rejects a four-byte continuation header" do
        handler = H2WSFragmentPingProbe.new
        handler.exceeds_allowance = true
        serving_h2ws(handler: handler) do |_server, port|
          client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 10.seconds, max_response_body_bytesize: 8_i64)
          begin
            session = client.open_websocket("/h2ws/interleave")
            handler.resume.send(nil)
            completed = Channel(Nil).new(1)
            spawn do
              select
              when completed.receive
              when timeout(10_u8.seconds)
                session.abort
              end
            end
            error = begin
              expect_raises(Amber::HTTP2::Client::WebSocketProtocolError) { session.receive? }
            ensure
              completed.send(nil)
            end
            error.message.should eq "The server sent a message over max_message_bytesize (8 bytes) on stream #{session.stream_id}"
            select
            when pong = handler.pong.receive
              pong.should eq "between"
            when timeout(5_u8.seconds)
              fail "missing interleaved Pong"
            end
            select
            when payload = handler.close_payload.receive
              payload.should eq Bytes[3, 241]
            when timeout(5_u8.seconds)
              fail "missing 1009 close"
            end
            session.receive?.should be_nil
            settled_stream_count(client).should eq 0_u8
          ensure
            client.close
          end
        end
      end

      it "rejects a continuation header before waiting for the excess payload" do
        frames = [Bytes[0x01, 2, 97, 98], Bytes[0x80, 2]]
        close_code_after_protocol_error(frames, 3_i64, :size).should eq 1009
      end

      it "distinguishes a complete 63-bit declaration above the cap from a forbidden high bit" do
        maximum = Bytes[0x82, 127, 0x7f, 255, 255, 255, 255, 255, 255, 255]
        high_bit = Bytes[0x82, 127, 0x80, 0, 0, 0, 0, 0, 0, 0]
        close_code_after_protocol_error([maximum], 1000_i64, :size).should eq 1009
        close_code_after_protocol_error([high_bit], 1000_i64, :length).should eq 1002
      end

      it "reports the exact stream and the invalid UTF-8 failure" do
        handler = H2WSRawFramesHandler.new([Bytes[0x81, 1, 255]])
        serving_h2ws(handler: handler) do |_server, port|
          client = h2c_websocket_client(port)
          begin
            session = client.open_websocket("/h2ws/raw")
            error = expect_raises(Amber::HTTP2::Client::WebSocketProtocolError) do
              session.receive?
            end
            error.message.should eq "Invalid UTF-8 in WebSocket text on stream #{session.stream_id}"
            session.receive?.should be_nil
            settled_stream_count(client).should eq 0
          ensure
            client.close
          end
        end
      end

      it "rejects a one-byte close body and a 126-byte ping with 1002" do
        answered_close_code([Bytes[0x88, 1, 3]]).should eq 1002
        wire = IO::Memory.new
        HTTP::WebSocket::Protocol.new(wire).ping("x" * 126)
        close_code_after_protocol_error([wire.to_slice]).should eq 1002
      end

      it "refuses 1001 bytes as one frame or two fragments" do
        wire = IO::Memory.new
        writer = HTTP::WebSocket::Protocol.new(wire)
        writer.send("x" * 1001)
        close_code_after_protocol_error([wire.to_slice], 1000_i64, :size).should eq 1009
        wire.clear
        writer.send(("x" * 1000).to_slice, HTTP::WebSocket::Protocol::Opcode::TEXT, HTTP::WebSocket::Protocol::Flags::None)
        writer.send("x".to_slice, HTTP::WebSocket::Protocol::Opcode::CONTINUATION)
        close_code_after_protocol_error([wire.to_slice], 1000_i64, :size).should eq 1009
      end

      it "refuses reserved bits, nested messages and a stray continuation" do
        {0xc1_u8, 0xa1_u8, 0x91_u8, 0x80_u8}.each do |first|
          failure = first == 0x80_u8 ? :fragment : :reserved
          close_code_after_protocol_error([Bytes[first, 0]], failure: failure).should eq 1002
        end
        {0x81_u8, 0x82_u8}.each do |second|
          close_code_after_protocol_error([Bytes[1, 1, 97, second, 0]], failure: :fragment).should eq 1002
        end
      end

      it "ends invalid text and close reasons with 1007" do
        close_code_after_protocol_error([Bytes[0x81, 1, 255]], failure: :text).should eq 1007
        close_code_after_protocol_error([Bytes[0x88, 3, 3, 232, 255]], failure: :reason).should eq 1007
      end
    end
  end
end

describe Amber::HTTP2::Client do
  describe "#open_websocket" do
    it "passes the configured response budget to an RFC 8441 session" do
      handler = H2WSRawFramesHandler.new([Bytes[0x81, 0x00]], ends_after_frames: true)
      serving_h2ws(handler: handler) do |_server, port|
        client = h2c_websocket_client(port)
        begin
          client.max_response_body_bytesize = 0_i64
          session = client.open_websocket("/h2ws/raw")
          session.receive.should eq ""
          session.receive?.should be_nil
        ensure
          client.close
        end
      end
    end

    context "at the boundary: one byte in a one-byte message budget" do
      it "delivers the complete text" do
        handler = H2WSRawFramesHandler.new([Bytes[0x81, 0x01, 0x61]], ends_after_frames: true)
        serving_h2ws(handler: handler) do |_server, port|
          client = h2c_websocket_client(port)
          begin
            client.max_response_body_bytesize = 1_i64
            session = client.open_websocket("/h2ws/raw")
            session.receive.should eq "a"
            session.receive?.should be_nil
          ensure
            client.close
          end
        end
      end
    end

    context "just past the boundary: two bytes in a one-byte message budget" do
      it "reports the exact limit and closes the stream with 1009" do
        handler = H2WSRawFramesHandler.new([Bytes[0x81, 0x02, 0x61, 0x62]])
        serving_h2ws(handler: handler) do |_server, port|
          client = h2c_websocket_client(port)
          begin
            client.max_response_body_bytesize = 1_i64
            session = client.open_websocket("/h2ws/raw")
            error = expect_raises(Amber::HTTP2::Client::WebSocketProtocolError) { session.receive? }
            error.message.should eq "The server sent a message over max_message_bytesize (1 bytes) on stream #{session.stream_id}"
            select
            when code = handler.echoed_close_codes.receive
              code.should eq 1009
            when timeout(5.seconds)
              fail "missing the 1009 close for a two-byte message"
            end
            settled_stream_count(client).should eq 0
          ensure
            client.close
          end
        end
      end
    end
  end
end

describe "a reserved opcode over HTTP/2 (RFC 6455 section 5.2)" do
  it "closes the tunnel with 1002 at a reserved opcode, and reads no further" do
    serving_h2ws do |_server, port|
      raw_client = raw_h2c_client(port)
      forget_close_events
      stream_id = raw_client.send_request("CONNECT", "/h2ws/echo", websocket_connect_fields, sends_body_later: true)
      # A binary "b", a frame of the reserved opcode 3, then a text frame.
      frames = IO::Memory.new
      frames.write(Bytes[0x82, 0x81, 0, 0, 0, 0, 0x62, 0x83, 0x80, 0, 0, 0, 0])
      frames.write(masked_text_frame("unread"))
      raw_client.write_frame(H2::DataFrame.new(stream_id.to_u32, frames.to_slice, end_stream: false))

      # The echo of "b", then the close frame, and no echo of the text.
      raw_client.response(stream_id).body.to_slice.should eq Bytes[0x82, 0x01, 0x62, 0x88, 0x02, 0x03, 0xea]
      next_close_event.should eq "ProtocolError"
      raw_client.close
    end
  end
end
