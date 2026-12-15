require "../../spec_helper"
require "../../support/http2_test_client"

ExampleDeadline.cover_this_file

# Reading a connection on which the inline tunnel's handler reads the socket
# itself, when one of its reads opens another stream and a hand-off starts a
# reader fiber while the read is still under way. The connection runs on
# four threads (a parallel execution context), and gates hold the fiber that
# read at the one point each example is about, so the interleaving under
# test happens on every run:
#
# * the new stream's handler starts once, though a second reader may walk
#   the new streams as soon as the hand-off (`ServeConnection#receive`);
# * the stream that opened is read and served while the tunnel's handler
#   works, from the hand-off in the read itself (`#take_inline_tunnel_view`);
# * a fiber the upgrade block started, reading when the block returns,
#   keeps the right to read: two fibers never read the socket at once
#   (`#serve_inline`);
# * a reader that takes over while its predecessor is still in its read
#   reads into a buffer already sized for it (`#read_socket`, h2c).

private BESIDE_TUNNEL_LISTENER_FIBER_NAME = "beside tunnel spec connection"

# A server-side socket that records, for each read once it returned, the
# size of the slice it was offered and the count it read, and the most
# reads under way at once.
private class BesideTunnelWatchedSocket < IO
  @lock = Mutex.new
  @list_of_reads = [] of {Int32, Int32}
  @reads_under_way = Atomic(Int32).new(0)
  @most_reads_under_way = Atomic(Int32).new(0)

  def initialize(@socket : TCPSocket)
  end

  def read(slice : Bytes) : Int32
    under_way = @reads_under_way.add(1) + 1
    @most_reads_under_way.max(under_way)
    count = begin
      @socket.read(slice)
    ensure
      @reads_under_way.sub(1)
    end
    @lock.synchronize { @list_of_reads << {slice.size, count} }
    count
  end

  def write(slice : Bytes) : Nil
    @socket.write(slice)
  end

  def flush : Nil
    @socket.flush
  end

  getter close_write_started = Channel(Nil).new(1)
  # Signals once the socket closed.
  getter close_finished = Channel(Nil).new(1)
  getter fail_receive = Atomic(Bool).new(false)

  # The connection writer only waits for reader_stopped after a half-close.
  def close_write : Nil
    @socket.close_write
    @close_write_started.send(nil)
  end

  def close : Nil
    @socket.close
    select
    when @close_finished.send(nil)
    else
    end
  end

  def closed? : Bool
    @socket.closed?
  end

  # The reads that returned, in order: {offered bytesize, count}.
  def list_of_reads : Array({Int32, Int32})
    @lock.synchronize { @list_of_reads.dup }
  end

  def most_reads_under_way : Int32
    @most_reads_under_way.get
  end
end

# The handler of these examples, by path:
# - CONNECT /drain: reads the tunnel until it ends.
# - CONNECT /spawned: a fiber it starts reads the tunnel once and reports
#   the count; the block returns once the spec lets it.
# - POST: reads the body and answers "ok <bytesize>".
# - anything else (a GET): answers "ok".
private class BesideTunnelHandler
  include HTTP::Handler

  getter block_may_return = Channel(Nil).new(1)
  getter receive_failure = Channel(ArgumentError).new(1)
  getter spawned_read_count = Channel(Int32).new(1)
  getter post_served_count = Atomic(Int32).new(0)

  def call(context : HTTP::Server::Context) : Nil
    request = context.request
    if request.method == "CONNECT"
      context.response.status = :ok
      path = request.path
      context.response.upgrade do |io|
        if path == "/spawned"
          read_once_in_a_spawned_fiber(io)
        else
          drain(io)
        end
      end
    elsif request.method == "POST" && (body = request.body)
      bytesize = body.gets_to_end.bytesize
      context.response.print "ok #{bytesize}"
      context.response.flush
      @post_served_count.add(1)
    else
      context.response.print "ok"
    end
  end

  private def read_once_in_a_spawned_fiber(io : IO) : Nil
    spawn(name: "beside tunnel spec body reader") do
      count = begin
        io.read(Bytes.new(4_096))
      rescue error : ArgumentError
        @receive_failure.send(error)
        next
      rescue IO::Error
        -1
      end
      @spawned_read_count.send(count)
    end
    @block_may_return.receive
  end

  private def drain(io : IO) : Nil
    leftover = Bytes.new(4_096)
    while io.read(leftover) > 0
    end
  rescue IO::Error
  end
end

# Counts each stream's `Stream#serve` calls on one connection, and holds
# that connection's reader fiber at its first `Stream#was_reset?` call for
# one stream, until the stream's handler has started or
# `BesideTunnelServeGate::HOLD_LIMIT` passed. The reader starts a new
# stream's handler right after that call, so a second reader that also
# starts it does so while the first is held.
private class BesideTunnelServeGate
  HOLD_LIMIT = 300.milliseconds

  @is_armed = Atomic(Bool).new(false)
  @lock = Mutex.new
  @connection : Amber::HTTP2::ServeConnection? = nil
  @fiber : Fiber? = nil
  @held_stream_id = 0
  @has_held = false
  @serve_count_by_stream_id = {} of Int32 => Int32
  getter reached = Channel(Nil).new(1)

  def arm(connection : Amber::HTTP2::ServeConnection, fiber : Fiber, held_stream_id : Int32) : Nil
    @lock.synchronize do
      @connection = connection
      @fiber = fiber
      @held_stream_id = held_stream_id
      @has_held = false
      @serve_count_by_stream_id.clear
    end
    @is_armed.set(true, :release)
  end

  def disarm : Nil
    @is_armed.set(false, :release)
    @lock.synchronize do
      @connection = nil
      @fiber = nil
    end
  end

  def count_serve(connection : Amber::HTTP2::ServeConnection, stream_id : Int32) : Nil
    return unless @is_armed.get(:acquire)
    @lock.synchronize do
      next unless @connection.same?(connection)
      @serve_count_by_stream_id[stream_id] = serve_count_unlocked(stream_id) + 1
    end
  end

  def serve_count(stream_id : Int32) : Int32
    @lock.synchronize { serve_count_unlocked(stream_id) }
  end

  def hold_if_armed(connection : Amber::HTTP2::ServeConnection, stream_id : Int32) : Nil
    return unless @is_armed.get(:acquire)
    must_hold = @lock.synchronize do
      matches = @connection.same?(connection) && @held_stream_id == stream_id && Fiber.current.same?(@fiber) && !@has_held
      @has_held = true if matches
      matches
    end
    return unless must_hold
    @reached.send(nil)
    deadline = Time.instant + HOLD_LIMIT
    until serve_count(stream_id) > 0 || Time.instant >= deadline
      sleep 2.milliseconds
    end
  end

  private def serve_count_unlocked(stream_id : Int32) : Int32
    @serve_count_by_stream_id[stream_id]? || 0
  end
end

private BESIDE_TUNNEL_SERVE_GATE = BesideTunnelServeGate.new

# Holds one connection's fiber right after its `ServeConnection#receive`
# returned, still inside its socket read, for a read of at least
# *least_bytesize* bytes (in one fiber, or in any when the fiber is nil): until the condition the spec gave holds, or
# `HOLD_LIMIT` passed. Records whether the condition released it.
private class BesideTunnelReceiveGate
  HOLD_LIMIT = 3.seconds

  @is_armed = Atomic(Bool).new(false)
  @lock = Mutex.new
  @connection : Amber::HTTP2::ServeConnection? = nil
  @fiber : Fiber? = nil
  @least_bytesize = 0
  @condition : Proc(Bool)? = nil
  getter reached = Channel(Nil).new(1)
  getter released = Channel(Bool).new(1)

  def arm(connection : Amber::HTTP2::ServeConnection, fiber : Fiber?, least_bytesize : Int32, &condition : -> Bool) : Nil
    @lock.synchronize do
      @connection = connection
      @fiber = fiber
      @least_bytesize = least_bytesize
      @condition = condition
    end
    @is_armed.set(true, :release)
  end

  def hold_if_armed(connection : Amber::HTTP2::ServeConnection, bytesize : Int32) : Nil
    return unless @is_armed.get(:acquire)
    condition = @lock.synchronize do
      armed_fiber = @fiber
      next nil unless @connection.same?(connection) && (armed_fiber.nil? || Fiber.current.same?(armed_fiber)) && bytesize >= @least_bytesize
      # Holds once.
      @is_armed.set(false, :release)
      @connection = nil
      @condition
    end
    return unless condition
    @reached.send(nil)
    deadline = Time.instant + HOLD_LIMIT
    until (is_met = condition.call) || Time.instant >= deadline
      sleep 2.milliseconds
    end
    @released.send(is_met)
  end
end

private BESIDE_TUNNEL_RECEIVE_GATE = BesideTunnelReceiveGate.new

# Every HTTP/2 spec compiles into one binary, so these reopens are in all of
# them; they do nothing until a spec arms a gate for its own connection.
class Amber::HTTP2::Stream
  def serve(handler : ::HTTP::Handler) : Nil
    BESIDE_TUNNEL_SERVE_GATE.count_serve(@connection, id)
    previous_def
  end

  def was_reset?
    BESIDE_TUNNEL_SERVE_GATE.hold_if_armed(@connection, id)
    previous_def
  end
end

class Amber::HTTP2::ServeConnection
  private def receive(bytes : Bytes, borrowed_buffer : Bytes? = nil) : Stream?
    # Fail at the core boundary after a real socket read, while the peer
    # stays connected. Only the watched connection can enable this case.
    socket = @socket
    if socket.is_a?(BesideTunnelWatchedSocket) && socket.fail_receive.get
      raise ArgumentError.new("orphaned tunnel frame refused by the core")
    end
    stream = previous_def
    BESIDE_TUNNEL_RECEIVE_GATE.hold_if_armed(self, bytes.size)
    stream
  end
end

private def beside_tunnel_eventually(timeout : Time::Span = 5.seconds, &) : Bool
  deadline = Time.instant + timeout
  until yield
    return false if Time.instant >= deadline
    sleep 2.milliseconds
  end
  true
end

# The longest the teardown after the peer's FIN or a failing read may take:
# half the linger bound of a close in good order (`HTTP2Config#ping_timeout`,
# the policy's write timeout), so a teardown that waits that bound out fails,
# while a loaded runner has seconds to spare.
private BESIDE_TUNNEL_TEARDOWN_LIMIT = Amber::Configuration::HTTP2Config.new.ping_timeout / 2

# What remains of a shared deadline, never negative, so several waits
# together stay within one budget.
private def beside_tunnel_time_left(deadline : Time::Instant) : Time::Span
  left = deadline - Time.instant
  left > Time::Span.zero ? left : Time::Span.zero
end

private def receive_beside_tunnel_signal(channel : Channel(T), what : String, timeout : Time::Span = 5.seconds) : T forall T
  select
  when value = channel.receive
    value
  when timeout(timeout)
    fail "timed out waiting for #{what}"
  end
end

private def beside_tunnel_data_frame(stream_id : Int32, bytesize : Int32) : Bytes
  Mica::HTTP2::DataFrame.new(stream_id.to_u32, Bytes.new(bytesize, 0x64_u8), end_stream: false).to_slice(max_frame_size: 16_384)
end

private def open_beside_tunnel(client : HTTP2TestClient, path : String) : Int32
  stream_id = client.send_request("CONNECT", path, [{":protocol", "websocket"}, {"sec-websocket-version", "13"}], sends_body_later: true)
  beside_tunnel_eventually { client.stream(stream_id).list_of_headers.any? }.should be_true
  stream_id
end

private def tunnel_handler_reads_socket?(connection : Amber::HTTP2::ServeConnection) : Bool
  connection.@lock.synchronize { connection.@is_tunnel_reading_socket }
end

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  module BesideTunnelSpec
    # Four threads for the connections of these examples, made once.
    # Execution contexts arrived in Crystal 1.22; on the lowest Crystal
    # shard.yml declares, these examples are left out, as the other
    # parallel examples are.
    class_getter parallel_context : Fiber::ExecutionContext::Parallel do
      Fiber::ExecutionContext::Parallel.new("beside-tunnel", 4)
    end
  end

  describe "Amber::HTTP2::ServeConnection reading beside its inline tunnel (four threads)" do
    # RFC 9113 §5. A stalled send resets its own stream. Hold the
    # tunnel reader immediately after it admits the other stream.
    it "keeps the POST opened by the tunnel read alive across a stall reset" do
      handler = BesideTunnelHandler.new
      serving_beside_tunnel(handler) do |client, connection, socket, reader_fiber|
        client.opens_windows = false
        tunnel_id = open_beside_tunnel(client, "/drain")
        beside_tunnel_eventually { tunnel_handler_reads_socket?(connection) }.should be_true
        tunnel = connection.@lock.synchronize { connection.@streams[tunnel_id] }
        tunnel.send_response_body(Bytes.new(65_535, 0x61_u8), ends_stream: false)
        beside_tunnel_eventually { client.stream(tunnel_id).body.size == 65_535 }.should be_true
        post_id, frame = client.encode_request("POST", "/post", sends_body_later: true)
        BESIDE_TUNNEL_RECEIVE_GATE.arm(connection, reader_fiber, frame.size) do
          connection.@lock.synchronize { tunnel.was_reset? }
        end
        client.write_bytes(frame)
        receive_beside_tunnel_signal(BESIDE_TUNNEL_RECEIVE_GATE.reached, "the read that opened the POST")
        socket.list_of_reads.last[1].should eq frame.size
        tunnel_handler_reads_socket?(connection).should be_false
        connection.@lock.synchronize { connection.@streams.size }.should eq 2
        timeout = 50.milliseconds
        expect_raises(Amber::HTTP2::StreamClosedError, "HTTP/2 stream #{tunnel_id} took no bytes for #{timeout}") do
          tunnel.send_response_body("x".to_slice, ends_stream: false, stall_timeout: timeout)
        end
        receive_beside_tunnel_signal(BESIDE_TUNNEL_RECEIVE_GATE.released, "the stall reset").should be_true
        client.response(tunnel_id).reset_code.should eq Mica::HTTP2::ErrorCode::Cancel.value
        client.stream(tunnel_id).body.size.should eq 65_535
        client.send_window_update(0, 65_535)
        client.send_body(post_id, "x".to_slice)
        result = client.response(post_id)
        result.reset_code.should be_nil
        result.status.should eq 200
        result.body_text.should eq "ok 1"
        handler.post_served_count.get.should eq 1
        client.list_of_goaways.should be_empty
        client.response(client.send_request("GET", "/after")).status.should eq 200
      end
    end

    it "starts a stream's handler once when the tunnel handler's read that opened it hands reading off" do
      handler = BesideTunnelHandler.new
      serving_beside_tunnel(handler) do |client, connection, _socket, reader_fiber|
        tunnel_id = open_beside_tunnel(client, "/drain")
        beside_tunnel_eventually { tunnel_handler_reads_socket?(connection) }.should be_true
        # One read brings the tunnel's DATA and a GET: the read takes the
        # tunnel's view and, with two streams open, hands reading off.
        first_id, first_frame = client.encode_request("GET", "/first")
        BESIDE_TUNNEL_SERVE_GATE.arm(connection, reader_fiber, first_id)
        client.write_bytes(beside_tunnel_data_frame(tunnel_id, 100) + first_frame)
        receive_beside_tunnel_signal(BESIDE_TUNNEL_SERVE_GATE.reached, "the tunnel handler's read to start the GET's handler")
        # While that read is held, the new reader reads another GET.
        second_id = client.send_request("GET", "/second")
        client.response(first_id).status.should eq 200
        client.response(second_id).status.should eq 200
        # A second handler of the first GET would start right after the
        # held read goes on.
        sleep BesideTunnelServeGate::HOLD_LIMIT
        {BESIDE_TUNNEL_SERVE_GATE.serve_count(first_id), BESIDE_TUNNEL_SERVE_GATE.serve_count(second_id)}.should eq({1, 1})
      end
    end

    it "reads and serves a stream that opened in the tunnel handler's own read before the handler takes its bytes" do
      handler = BesideTunnelHandler.new
      serving_beside_tunnel(handler) do |client, connection, _socket, reader_fiber|
        tunnel_id = open_beside_tunnel(client, "/drain")
        beside_tunnel_eventually { tunnel_handler_reads_socket?(connection) }.should be_true
        post_id, post_frame = client.encode_request("POST", "/post", sends_body_later: true)
        # The tunnel's handler is held in its read until the POST was served:
        # only a reader that the read itself started can read the POST's body.
        BESIDE_TUNNEL_RECEIVE_GATE.arm(connection, reader_fiber, 1) { handler.post_served_count.get > 0 }
        client.write_bytes(beside_tunnel_data_frame(tunnel_id, 100) + post_frame)
        receive_beside_tunnel_signal(BESIDE_TUNNEL_RECEIVE_GATE.reached, "the tunnel handler's read")
        client.send_body(post_id, "hello".to_slice)
        receive_beside_tunnel_signal(BESIDE_TUNNEL_RECEIVE_GATE.released, "the tunnel handler's read to go on").should be_true
        client.response(post_id).body_text.should eq "ok 5"
      end
    end

    it "reads, after a hand-off during a full read, into a buffer already grown for the next read (h2c)" do
      handler = BesideTunnelHandler.new
      serving_beside_tunnel(handler, inline_serve_limit: 1.millisecond) do |client, connection, socket, _reader_fiber|
        client.response(client.send_request("GET", "/warm")).status.should eq 200
        # One write of two GETs with padded headers: the first read fills the
        # small read buffer with the whole first GET (served inline) and
        # part of the second. The watchdog hands reading off while the
        # reader is still in that read.
        first_id, first_frame = client.encode_request("GET", "/first", [{"x-pad", "a" * 3_000}])
        second_id, second_frame = client.encode_request("GET", "/second", [{"x-pad", "b" * 3_000}])
        # The reader waits in its next read, not counted until it returns.
        sleep 50.milliseconds
        read_count_before = socket.list_of_reads.size
        # Whichever fiber reads now (the watchdog hands reading off often).
        BESIDE_TUNNEL_RECEIVE_GATE.arm(connection, nil, Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE) do
          socket.list_of_reads.size >= read_count_before + 2
        end
        client.write_bytes(first_frame + second_frame)
        # Consume both signals so a later POST waits for its own read.
        receive_beside_tunnel_signal(BESIDE_TUNNEL_RECEIVE_GATE.reached, "the full read")
        receive_beside_tunnel_signal(BESIDE_TUNNEL_RECEIVE_GATE.released, "the full read to go on").should be_true
        client.response(first_id).status.should eq 200
        client.response(second_id).status.should eq 200
        full_read, next_read = socket.list_of_reads[read_count_before, 2]
        full_read.should eq({Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE, Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE})
        # Offered the grown buffer: the full read sized it before its bytes
        # reached the core.
        next_read[0].should eq Amber::HTTP2::ReadBuffer::LARGE_BYTESIZE
      end
    end
  end
{% end %}

# Serves one h2c connection on a loopback port with a bare
# `ServeConnection` on the selected scheduler, reading through
# `BesideTunnelWatchedSocket`; yields the raw client, the connection, the
# socket and the fiber that runs `#perform` (its first reader).
# *performed*, when given, gets a signal once `#perform` returned.
private def serving_beside_tunnel(handler : HTTP::Handler, inline_serve_limit : Time::Span = 30.seconds, *, parallel : Bool = true,
                                  performed : Channel(Nil)? = nil, &)
  listener = TCPServer.new("127.0.0.1", 0)
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  accepted = Channel({Amber::HTTP2::ServeConnection, BesideTunnelWatchedSocket, Fiber}).new(1)
  serve = -> do
    if tcp_socket = listener.accept?
      socket = BesideTunnelWatchedSocket.new(tcp_socket)
      connection = Amber::HTTP2::ServeConnection.new(socket, handler, policy, inline_serve_limit: inline_serve_limit)
      accepted.send({connection, socket, Fiber.current})
      connection.perform
      performed.try &.send(nil)
    end
  end
  {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
    if parallel
      BesideTunnelSpec.parallel_context.spawn(name: BESIDE_TUNNEL_LISTENER_FIBER_NAME) { serve.call }
    else
      spawn(name: BESIDE_TUNNEL_LISTENER_FIBER_NAME) { serve.call }
    end
  {% else %}
    spawn(name: BESIDE_TUNNEL_LISTENER_FIBER_NAME) { serve.call }
  {% end %}
  client_socket = TCPSocket.new("127.0.0.1", listener.local_address.port)
  client_socket.tcp_nodelay = true
  client = HTTP2TestClient.new(client_socket)
  connection, socket, reader_fiber = receive_beside_tunnel_signal(accepted, "the connection")
  begin
    yield client, connection, socket, reader_fiber
  ensure
    BESIDE_TUNNEL_SERVE_GATE.disarm
    client.close
    listener.close
  end
end

describe Amber::HTTP2::ServeConnection do
  describe "#perform" do
    it "finishes a regular tunnel read on its original reader at EOF" do
      performed = Channel(Nil).new(1)
      serving_beside_tunnel(BesideTunnelHandler.new, parallel: false, performed: performed) do |client, connection, socket, _reader|
        open_beside_tunnel(client, "/drain")
        beside_tunnel_eventually { tunnel_handler_reads_socket?(connection) }.should be_true
        generation = connection.@lock.synchronize { connection.@reader_generation.to_u32 }
        client.close
        receive_beside_tunnel_signal(performed, "#perform to return on its original reader", BESIDE_TUNNEL_TEARDOWN_LIMIT)
        connection.@lock.synchronize { connection.@reader_generation.to_u32 }.should eq generation
        socket.most_reads_under_way.should eq 1
      end
    end

    context "just past the boundary: an orphaned socket read ends at EOF" do
      {false, true}.each do |parallel|
        it "finishes perform without a replacement reader (parallel requested #{parallel})" do
          handler = BesideTunnelHandler.new
          performed = Channel(Nil).new(1)
          serving_beside_tunnel(handler, parallel: parallel, performed: performed) do |client, connection, socket, reader_fiber|
            open_beside_tunnel(client, "/spawned")
            beside_tunnel_eventually { tunnel_handler_reads_socket?(connection) }.should be_true
            generation = connection.@lock.synchronize { connection.@reader_generation.to_u32 }
            handler.block_may_return.send(nil)
            beside_tunnel_eventually do
              connection.@lock.synchronize { connection.@inline_tunnel.nil? && connection.@is_tunnel_reading_socket }
            end.should be_true
            connection.@lock.synchronize { connection.@reader_generation.to_u32 }.should eq generation + 1_u32
            reader_fiber.dead?.should be_false
            reads_before = socket.list_of_reads.size.to_u32
            retained = connection.@read_buffer.@bytes
            retained.size.should eq Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE
            # Send FIN and keep reading the server's final frames. A full
            # close with unread frames can reset TCP before the writer
            # reaches its lingering half-close on Linux.
            peer = client.@io.as?(TCPSocket) || fail "expected an h2c TCP peer"
            client.closes_when_server_closes = false
            # One budget from FIN to the end of #perform, shared by every wait.
            deadline = Time.instant + BESIDE_TUNNEL_TEARDOWN_LIMIT
            peer.close_write
            receive_beside_tunnel_signal(socket.close_write_started, "the writer to half-close", beside_tunnel_time_left(deadline))
            client.wait_until_closed(beside_tunnel_time_left(deadline)).should be_true
            receive_beside_tunnel_signal(socket.close_finished, "the socket to close", beside_tunnel_time_left(deadline))
            receive_beside_tunnel_signal(performed, "#perform to return", beside_tunnel_time_left(deadline))
            connection.@lock.synchronize { connection.@has_read_to_end }.should be_true
            connection.@lock.synchronize { connection.@stream_served_inline }.should be_nil
            connection.@lock.synchronize { connection.@reader_generation.to_u32 }.should eq generation + 1_u32
            socket.most_reads_under_way.should eq 1
            list_of_reads = socket.list_of_reads
            list_of_reads.size.to_u32.should eq reads_before + 1_u32
            list_of_reads.last[1].should eq 0
            connection.@read_buffer.@bytes.to_unsafe.should eq retained.to_unsafe
            connection.@read_buffer.@bytes.size.should eq Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE
            connection.@lent_read_buffer.should be_nil
            connection.@list_of_bodies_holding_lent_bytes.should be_empty
          end
        end
      end
    end

    context "just past the boundary: the core raises after the handler returns" do
      it "ends both waiters while the peer is still connected" do
        handler = BesideTunnelHandler.new
        performed = Channel(Nil).new(1)
        serving_beside_tunnel(handler, performed: performed) do |client, connection, socket, _reader|
          tunnel_id = open_beside_tunnel(client, "/spawned")
          beside_tunnel_eventually { tunnel_handler_reads_socket?(connection) }.should be_true
          before = connection.@lock.synchronize { connection.@reader_generation.to_u32 }
          handler.block_may_return.send(nil)
          beside_tunnel_eventually do
            connection.@lock.synchronize { connection.@inline_tunnel.nil? && connection.@is_tunnel_reading_socket }
          end.should be_true
          orphan = connection.@lock.synchronize { connection.@reader_generation.to_u32 }
          orphan.should eq before + 1_u32
          reads_before = socket.list_of_reads.size.to_u32
          socket.fail_receive.set(true)
          # One budget from the failing read to the end of #perform.
          deadline = Time.instant + BESIDE_TUNNEL_TEARDOWN_LIMIT
          client.write_bytes(beside_tunnel_data_frame(tunnel_id, 1))
          error = receive_beside_tunnel_signal(handler.receive_failure, "the core exception", beside_tunnel_time_left(deadline))
          error.message.should eq "orphaned tunnel frame refused by the core"
          receive_beside_tunnel_signal(socket.close_write_started, "the writer to half-close", beside_tunnel_time_left(deadline))
          receive_beside_tunnel_signal(socket.close_finished, "the socket to close", beside_tunnel_time_left(deadline))
          receive_beside_tunnel_signal(performed, "#perform to return", beside_tunnel_time_left(deadline))
          connection.@lock.synchronize { connection.@reader_generation.to_u32 }.should eq orphan
          connection.@has_read_to_end.should be_true
          connection.@stream_served_inline.should be_nil
          socket.list_of_reads.size.to_u32.should eq reads_before + 1_u32
          socket.most_reads_under_way.should eq 1
          connection.@lent_read_buffer.should be_nil
          connection.@list_of_bodies_holding_lent_bytes.should be_empty
        end
      end
    end

    context "at the boundary: an orphaned socket read brings DATA" do
      it "leaves reading to a fiber the upgrade block started while it reads, so two fibers never read at once" do
        handler = BesideTunnelHandler.new
        serving_beside_tunnel(handler) do |client, connection, socket, _reader_fiber|
          tunnel_id = open_beside_tunnel(client, "/spawned")
          # The spawned fiber reads the socket itself for the tunnel's body.
          beside_tunnel_eventually { tunnel_handler_reads_socket?(connection) }.should be_true
          handler.block_may_return.send(nil)
          beside_tunnel_eventually { connection.@lock.synchronize { connection.@inline_tunnel.nil? } }.should be_true
          # Time for a reader that went on reading to reach the socket.
          sleep 100.milliseconds
          socket.most_reads_under_way.should eq 1
          orphan_generation = connection.@lock.synchronize { connection.@reader_generation.to_u32 }
          client.write_bytes(beside_tunnel_data_frame(tunnel_id, 100))
          # Its read ends with these bytes; the tunnel's handler has finished,
          # so its body then raises, as a body read after the handler does.
          receive_beside_tunnel_signal(handler.spawned_read_count, "the spawned fiber's read")
          connection.@lock.synchronize { connection.@reader_generation.to_u32 }.should eq orphan_generation + 1_u32
          # Reading goes on in a reader fiber.
          client.response(client.send_request("GET", "/after")).status.should eq 200
          socket.most_reads_under_way.should eq 1
        end
      end

      # Exercise continued service independently of the generation assertion.
      # A missing handoff must reach the GET before the deadline expires.
      it "serves a GET on the same connection after the orphaned read delivers DATA" do
        handler = BesideTunnelHandler.new
        serving_beside_tunnel(handler) do |client, connection, socket, _reader_fiber|
          tunnel_id = open_beside_tunnel(client, "/spawned")
          beside_tunnel_eventually { tunnel_handler_reads_socket?(connection) }.should be_true
          handler.block_may_return.send(nil)
          beside_tunnel_eventually do
            connection.@lock.synchronize { connection.@inline_tunnel.nil? && connection.@is_tunnel_reading_socket }
          end.should be_true
          client.write_bytes(beside_tunnel_data_frame(tunnel_id, 100))
          receive_beside_tunnel_signal(handler.spawned_read_count, "the spawned fiber's read")

          after_id = client.send_request("GET", "/after")
          response = begin
            client.response(after_id, 1.second)
          rescue error : HTTP2TestClient::Timeout
            error.message.should eq "stream #{after_id} did not finish within #{1.second}"
            fail "the GET after orphaned DATA timed out"
          end
          response.status.should eq 200
          response.body_text.should eq "ok"
          socket.most_reads_under_way.should eq 1
        end
      end
    end
  end
end
