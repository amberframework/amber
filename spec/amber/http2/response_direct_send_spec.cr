require "../../spec_helper"
require "../../support/http2_test_client"

# A lone stream's response leaves by the direct send
# (`ServeConnection#send_response`): its HEADERS frame and the DATA frame's
# header in one socket write, then the payload straight from the
# response's buffer in the next. Every other case (another stream open, a
# writer holding the right to write, frames queued, a spent window, a
# payload past one frame, a drain) queues the bytes for the writer as
# before, which writes whole frames.
#
# Nothing here reopens `ServeConnection`: the server's socket is wrapped
# and records each write, and a direct send is recognized by its first
# write, which ends with a DATA frame header whose payload comes in the
# next write (the queued path writes whole frames).

private alias H2 = ::Mica::HTTP2

module ResponseDirectSendSpec
  HELLO_BODY         = "hello world"
  LARGE_BODY_SIZE    = 20_000
  RACE_ROUND_COUNT   =    400
  PARALLEL_ROUND_MAX =    300

  # Lets the handler of "/hold" write its response.
  class_getter held_request_release = Channel(Nil).new(1)
  # What the handler of "/late" was told when it wrote after its response
  # ended.
  class_getter late_write_errors = Channel(Exception?).new(1)

  {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
    class_getter parallel_context : Fiber::ExecutionContext::Parallel do
      Fiber::ExecutionContext::Parallel.new("response-direct-send-race", 4)
    end
  {% end %}

  # Serves:
  # - "/hold": waits for `held_request_release`, then answers `HELLO_BODY`;
  # - "/large": `LARGE_BODY_SIZE` bytes, past one DATA frame;
  # - "/late": `HELLO_BODY`, ended at once, then a write on its stream
  #   whose error goes to `late_write_errors`;
  # - "/empty": 204 with no body, so its HEADERS frame ends the stream;
  # - any other path: `HELLO_BODY`.
  class Handler
    include HTTP::Handler

    def call(context : HTTP::Server::Context)
      path = context.request.path
      ResponseDirectSendSpec.held_request_release.receive if path == "/hold"
      if path == "/large"
        context.response.write(Bytes.new(LARGE_BODY_SIZE, 'l'.ord.to_u8))
      elsif path == "/late"
        write_after_the_response_ended(context)
      elsif path == "/empty"
        context.response.status = :no_content
      else
        context.response.print(HELLO_BODY)
      end
    end

    # Ends the response (its bytes go out directly, with END_STREAM), then
    # sends more bytes on its stream, as a fiber the handler started might
    # after the handler returned.
    private def write_after_the_response_ended(context : HTTP::Server::Context) : Nil
      response = context.response.as?(Amber::HTTP2::StreamResponse) || raise "not an HTTP/2 response"
      response.print(HELLO_BODY)
      response.close
      error = nil
      begin
        response.stream.send_response_body("late".to_slice, false)
      rescue late_error
        error = late_error
      end
      ResponseDirectSendSpec.late_write_errors.send(error)
    end
  end

  # One frame in a socket write: its type, flags, stream id, the payload
  # size its header declares and how much of that payload the write holds.
  record WrittenFrame, type : UInt8, flags : UInt8, stream_id : Int32, declared_bytesize : Int32, present_bytesize : Int32

  # Splits *bytes*, one socket write, into the frames it starts; the last
  # may be cut short (a direct send's head).
  def self.list_of_written_frames(bytes : Bytes) : Array(WrittenFrame)
    list_of_frames = [] of WrittenFrame
    offset = 0
    while offset + H2::FRAME_HEADER_SIZE <= bytes.size
      declared_bytesize = (bytes[offset].to_i << 16) | (bytes[offset + 1].to_i << 8) | bytes[offset + 2].to_i
      stream_id = IO::ByteFormat::BigEndian.decode(UInt32, bytes[offset + 5, 4]).to_i32 & 0x7FFF_FFFF
      present_bytesize = Math.min(declared_bytesize, bytes.size - offset - H2::FRAME_HEADER_SIZE)
      list_of_frames << WrittenFrame.new(bytes[offset + 3], bytes[offset + 4], stream_id, declared_bytesize, present_bytesize)
      offset += H2::FRAME_HEADER_SIZE + declared_bytesize
    end
    list_of_frames
  end

  # Returns true when *bytes* is the head of a direct response send: whole
  # frames, then a DATA frame header with no payload in this write.
  def self.starts_direct_response_send?(bytes : Bytes) : Bool
    list_of_frames = list_of_written_frames(bytes)
    last_frame = list_of_frames.last?
    return false unless last_frame
    last_frame.type == H2::FrameType::Data.value && last_frame.declared_bytesize > 0 && last_frame.present_bytesize == 0 &&
      list_of_frames.sum { |frame| H2::FRAME_HEADER_SIZE + frame.present_bytesize } == bytes.size
  end

  # A server socket that records every write.
  class ObservedSocket < IO
    @list_of_writes = [] of Bytes
    @writes_lock = Mutex.new

    def initialize(@socket : TCPSocket)
    end

    def list_of_writes : Array(Bytes)
      @writes_lock.synchronize { @list_of_writes.dup }
    end

    def direct_response_send_count : Int32
      list_of_writes.count { |bytes| ResponseDirectSendSpec.starts_direct_response_send?(bytes) }
    end

    # Returns the write that holds the HEADERS frame of *stream_id*.
    def write_with_headers_of(stream_id : Int32) : Bytes?
      list_of_writes.find do |bytes|
        ResponseDirectSendSpec.list_of_written_frames(bytes).any? do |frame|
          frame.type == H2::FrameType::Headers.value && frame.stream_id == stream_id
        end
      end
    end

    def read(slice : Bytes) : Int32
      @socket.read(slice)
    end

    def write(slice : Bytes) : Nil
      @writes_lock.synchronize { @list_of_writes << slice.dup }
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

  # Lets the other fibers run before every write.
  class YieldingSocket < ObservedSocket
    def write(slice : Bytes) : Nil
      Fiber.yield
      super
    end
  end

  # Holds its next write, once `#hold_next_write` was called, after telling
  # `#write_held`, until `#release_held_write`.
  class GatedSocket < ObservedSocket
    getter write_held = Channel(Bytes).new(1)
    @is_holding_next_write = Atomic(Bool).new(false)
    @write_released = Channel(Nil).new(1)

    def hold_next_write : Nil
      @is_holding_next_write.set(true)
    end

    def release_held_write : Nil
      @write_released.send(nil)
    end

    # Lets a write still held at the end of an example go, so its fiber
    # and its connection finish.
    def let_any_held_write_go : Nil
      select
      when @write_released.send(nil)
      else
      end
    end

    def write(slice : Bytes) : Nil
      if @is_holding_next_write.swap(false)
        @write_held.send(slice.dup)
        @write_released.receive
      end
      super
    end
  end

  # Serves each connection to a loopback port with a bare `ServeConnection`
  # of `Handler` over the socket *wrap* makes, and yields the port and a
  # channel of each accepted socket and connection.
  def self.serving(wrap : TCPSocket -> ObservedSocket, inline_serve_limit : Time::Span = Amber::HTTP2::ServeConnection::INLINE_SERVE_LIMIT, &)
    listener = TCPServer.new("127.0.0.1", 0)
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    handler = Handler.new
    accepted = Channel({ObservedSocket, Amber::HTTP2::ServeConnection}).new(16)
    spawn(name: "response direct send listener") do
      while socket = listener.accept?
        server_socket = wrap.call(socket)
        connection = Amber::HTTP2::ServeConnection.new(server_socket, handler, policy, inline_serve_limit: inline_serve_limit)
        accepted.send({server_socket, connection})
        spawn(name: "response direct send connection") { connection.perform }
      end
    end
    begin
      yield listener.local_address.port, accepted
    ensure
      listener.close
    end
  end

  def self.observed(socket : TCPSocket) : ObservedSocket
    ObservedSocket.new(socket)
  end

  def self.wait_until(timeout : Time::Span = 5.seconds, & : -> Bool) : Bool
    deadline = Time.instant + timeout
    until yield
      return false if Time.instant > deadline
      sleep 1.millisecond
    end
    true
  end

  # Sends a GET for *path* and checks its whole response arrived.
  def self.get_and_check(client : HTTP2TestClient, path : String = "/hello", body_bytesize : Int32 = HELLO_BODY.bytesize) : Int32
    stream_id = client.send_request("GET", path)
    result = client.response(stream_id)
    result.status.should eq 200
    result.has_ended?.should be_true
    result.body.size.should eq body_bytesize
    stream_id
  end

  # Opens a client on *port* and settles its connection with one GET (the
  # first response goes out with the server's SETTINGS acknowledgment, so
  # it is queued); yields the client and closes it however the block ends,
  # so no server reader fiber outlives the example.
  def self.with_settled_client(port : Int32, initial_window_size : Int32 = 65_535, &)
    client = HTTP2TestClient.new(TCPSocket.new("127.0.0.1", port), initial_window_size: initial_window_size)
    begin
      get_and_check(client)
      yield client
    ensure
      client.close
    end
  end

  # Opens a settled connection whose client then neither opens windows nor
  # sends anything unasked, and yields the client, the gated socket and the
  # connection; the server's next write can then be held.
  def self.with_gated_connection(&)
    # A long inline serve limit keeps the watchdog from starting a writer.
    serving(->(socket : TCPSocket) { GatedSocket.new(socket).as(ObservedSocket) }, 1.hour) do |port, accepted|
      with_settled_client(port) do |client|
        observed_socket, connection = accepted.receive
        gated_socket = observed_socket.as?(GatedSocket) || fail("the socket is not gated")
        client.opens_windows = false
        begin
          yield client, gated_socket, connection
        ensure
          gated_socket.let_any_held_write_go
        end
      end
    end
  end

  # Holds the PING acknowledgment the writer fiber writes, so a writer
  # holds the right to write with nothing left in the core.
  def self.hold_writer_on_ping_acknowledgment(client : HTTP2TestClient, gated_socket : GatedSocket) : Nil
    gated_socket.hold_next_write
    client.write_frame(H2::PingFrame.new(1_u64, ack: false))
    held_write = Bytes.empty
    select
    when held_write = gated_socket.write_held.receive
    when timeout(5.seconds)
      fail "the PING acknowledgment was never written"
    end
    list_of_written_frames(held_write).map(&.type).should eq [H2::FrameType::Ping.value]
  end

  # Sends *round_count* GETs one after another while a fiber of the
  # client's sends PINGs at its own pace, so acknowledgments queue while
  # responses go out directly and the other way around; checks each
  # response and that every PING was acknowledged.
  def self.race_responses_against_pings(port : Int32, round_count : Int32) : Nil
    with_settled_client(port) do |client|
      pinger_done = Channel(Nil).new(1)
      spawn(name: "response direct send pinger") do
        round_count.times do |index|
          client.write_frame(H2::PingFrame.new(index.to_u64, ack: false))
          index.even? ? Fiber.yield : sleep(100.microseconds)
        end
        pinger_done.send(nil)
      end
      round_count.times do
        stream_id = client.send_request("GET", "/hello")
        result = client.response(stream_id)
        result.has_ended?.should be_true
        result.body.to_s.should eq HELLO_BODY
      end
      pinger_done.receive
      wait_until(10.seconds) { client.ping_acknowledgment_count.get >= round_count }
      client.ping_acknowledgment_count.get.should eq round_count
    end
  end

  {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
    def self.in_parallel_context(&block : ->) : Nil
      finished = Channel(Exception?).new(1)
      parallel_context.spawn(name: "response direct send parallel") do
        block.call
        finished.send(nil)
      rescue error
        finished.send(error)
      end
      if error = finished.receive
        raise error
      end
    end
  {% end %}
end

describe Amber::HTTP2::ServeConnection do
  describe "#send_response" do
    it "writes a lone stream's HEADERS and DATA directly, the payload in a write of its own" do
      ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
        ResponseDirectSendSpec.with_settled_client(port) do |client|
          observed_socket, _connection = accepted.receive
          sends_before = observed_socket.direct_response_send_count
          list_of_stream_ids = Array.new(20) { ResponseDirectSendSpec.get_and_check(client) }
          observed_socket.direct_response_send_count.should eq sends_before + 20

          list_of_writes = observed_socket.list_of_writes
          list_of_stream_ids.each do |stream_id|
            head_index = list_of_writes.index do |bytes|
              ResponseDirectSendSpec.starts_direct_response_send?(bytes) &&
                ResponseDirectSendSpec.list_of_written_frames(bytes).last.stream_id == stream_id
            end || fail("no direct send for stream #{stream_id}")
            list_of_frames = ResponseDirectSendSpec.list_of_written_frames(list_of_writes[head_index])
            # HEADERS, then the DATA frame with END_STREAM, then its payload.
            list_of_frames.map(&.type).should eq [H2::FrameType::Headers.value, H2::FrameType::Data.value]
            list_of_frames.map(&.stream_id).should eq [stream_id, stream_id]
            (list_of_frames.last.flags & H2::Flags::END_STREAM).should eq H2::Flags::END_STREAM
            list_of_frames.last.declared_bytesize.should eq ResponseDirectSendSpec::HELLO_BODY.bytesize
            String.new(list_of_writes[head_index + 1]).should eq ResponseDirectSendSpec::HELLO_BODY
          end
        end
      end
    end

    it "queues the response while another stream is open on the connection" do
      ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
        ResponseDirectSendSpec.with_settled_client(port) do |client|
          observed_socket, _connection = accepted.receive
          sends_before = observed_socket.direct_response_send_count
          held_id = client.send_request("GET", "/hold")
          ResponseDirectSendSpec.get_and_check(client)
          observed_socket.direct_response_send_count.should eq sends_before

          # Alone again, the held stream's response goes out directly.
          ResponseDirectSendSpec.held_request_release.send(nil)
          client.response(held_id).body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
          observed_socket.direct_response_send_count.should eq sends_before + 1
        end
      end
    end

    it "queues the response while a writer holds the right to write" do
      ResponseDirectSendSpec.with_gated_connection do |client, gated_socket, connection|
        sends_before = gated_socket.direct_response_send_count
        ResponseDirectSendSpec.hold_writer_on_ping_acknowledgment(client, gated_socket)
        stream_id = client.send_request("GET", "/hello")
        # The handler queued its frames and found the right held.
        ResponseDirectSendSpec.wait_until { connection.@is_write_pending.get }.should be_true
        gated_socket.release_held_write
        client.response(stream_id).body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
        gated_socket.direct_response_send_count.should eq sends_before
      end
    end

    it "queues the response behind control frames already queued, in order" do
      ResponseDirectSendSpec.with_gated_connection do |client, gated_socket, connection|
        sends_before = gated_socket.direct_response_send_count
        ResponseDirectSendSpec.hold_writer_on_ping_acknowledgment(client, gated_socket)
        client.write_frame(H2::PingFrame.new(2_u64, ack: false))
        ResponseDirectSendSpec.wait_until { connection.@core.outbound_bytes > 0 }.should be_true
        stream_id = client.send_request("GET", "/hello")
        ResponseDirectSendSpec.wait_until { connection.@core.outbound_bytes > H2::FRAME_HEADER_SIZE + 8 }.should be_true
        gated_socket.release_held_write
        client.response(stream_id).body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
        ResponseDirectSendSpec.wait_until { client.ping_acknowledgment_count.get == 2 }.should be_true
        gated_socket.direct_response_send_count.should eq sends_before

        write = gated_socket.write_with_headers_of(stream_id) || fail("no HEADERS for stream #{stream_id}")
        ResponseDirectSendSpec.list_of_written_frames(write).map(&.type).should eq [
          H2::FrameType::Ping.value, H2::FrameType::Headers.value, H2::FrameType::Data.value,
        ]
      end
    end

    it "queues a response that does not fit the stream's send window" do
      ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
        ResponseDirectSendSpec.with_settled_client(port, initial_window_size: 5) do |client|
          observed_socket, _connection = accepted.receive
          stream_id = ResponseDirectSendSpec.get_and_check(client)
          # The queued path writes the HEADERS frame with the first DATA
          # frame the window allows. (A later remainder that fits the
          # reopened window may go out directly.)
          write = observed_socket.write_with_headers_of(stream_id) || fail("no HEADERS for stream #{stream_id}")
          list_of_frames = ResponseDirectSendSpec.list_of_written_frames(write)
          list_of_frames.map(&.type).should eq [H2::FrameType::Headers.value, H2::FrameType::Data.value]
          list_of_frames.last.declared_bytesize.should eq 5
        end
      end
    end

    it "queues a response past one DATA frame" do
      ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
        ResponseDirectSendSpec.with_settled_client(port) do |client|
          observed_socket, _connection = accepted.receive
          sends_before = observed_socket.direct_response_send_count
          stream_id = ResponseDirectSendSpec.get_and_check(client, "/large", ResponseDirectSendSpec::LARGE_BODY_SIZE)
          observed_socket.direct_response_send_count.should eq sends_before
          write = observed_socket.write_with_headers_of(stream_id) || fail("no HEADERS for stream #{stream_id}")
          ResponseDirectSendSpec.list_of_written_frames(write).map(&.type).should eq [
            H2::FrameType::Headers.value, H2::FrameType::Data.value, H2::FrameType::Data.value,
          ]
        end
      end
    end

    it "queues the response while the connection drains" do
      ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
        ResponseDirectSendSpec.with_settled_client(port) do |client|
          observed_socket, connection = accepted.receive
          sends_before = observed_socket.direct_response_send_count
          held_id = client.send_request("GET", "/hold")
          ResponseDirectSendSpec.wait_until { connection.@streams.size == 1 }.should be_true
          connection.start_drain
          ResponseDirectSendSpec.held_request_release.send(nil)
          client.response(held_id).body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
          observed_socket.direct_response_send_count.should eq sends_before
        end
      end
    end

    it "writes a frame queued while a direct response send held the right to write once it gives the right up" do
      ResponseDirectSendSpec.with_gated_connection do |client, gated_socket, connection|
        sends_before = gated_socket.direct_response_send_count
        gated_socket.hold_next_write
        # A request body still to come: the handler runs in a fiber of its
        # own, so the reader goes on reading while the direct send is held.
        stream_id = client.send_request("POST", "/hello", sends_body_later: true)
        held_write = Bytes.empty
        select
        when held_write = gated_socket.write_held.receive
        when timeout(5.seconds)
          fail "the response was never written"
        end
        ResponseDirectSendSpec.starts_direct_response_send?(held_write).should be_true
        # The direct sender holds the right to write, and nothing wants a
        # writer yet.
        connection.@is_writing.get.should be_true
        connection.@is_write_pending.get.should be_false
        client.write_frame(H2::PingFrame.new(7_u64, ack: false))
        ResponseDirectSendSpec.wait_until { connection.@is_write_pending.get }.should be_true
        gated_socket.release_held_write

        # Nothing else happens on the connection: only the direct sender's
        # release can write the acknowledgment.
        ResponseDirectSendSpec.wait_until { client.ping_acknowledgment_count.get == 1 }.should be_true
        client.response(stream_id).body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
        gated_socket.direct_response_send_count.should eq sends_before + 1
      end
    end

    it "writes a body-less response's HEADERS directly, not through the queued writer" do
      ResponseDirectSendSpec.with_gated_connection do |client, gated_socket, connection|
        gated_socket.hold_next_write
        stream_id = client.send_request("GET", "/empty")
        held_write = Bytes.empty
        select
        when held_write = gated_socket.write_held.receive
        when timeout(5.seconds)
          fail "the response was never written"
        end
        list_of_frames = ResponseDirectSendSpec.list_of_written_frames(held_write)
        list_of_frames.map(&.type).should eq [H2::FrameType::Headers.value]
        list_of_frames.first.stream_id.should eq stream_id
        (list_of_frames.first.flags & H2::Flags::END_STREAM).should eq H2::Flags::END_STREAM
        # The sender holds the right to write, and the queued writer's copy
        # of the core's bytes was never taken.
        connection.@is_writing.get.should be_true
        connection.@outbound_copy.empty?.should be_true
        gated_socket.release_held_write
        result = client.response(stream_id)
        result.status.should eq 204
        result.has_ended?.should be_true
        ResponseDirectSendSpec.wait_until { !connection.@is_writing.get }.should be_true
      end
    end

    it "refuses bytes sent after a direct send ended the response" do
      ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
        ResponseDirectSendSpec.with_settled_client(port) do |client|
          observed_socket, _connection = accepted.receive
          sends_before = observed_socket.direct_response_send_count
          stream_id = client.send_request("GET", "/late")
          client.response(stream_id).body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
          observed_socket.direct_response_send_count.should eq sends_before + 1
          # Without the guard the late write waits for window forever.
          error = nil
          select
          when error = ResponseDirectSendSpec.late_write_errors.receive
          when timeout(5.seconds)
            fail "the late write never returned"
          end
          error || fail("the late write raised nothing")
          error.should be_a(Amber::HTTP2::StreamClosedError)
          error.message.should eq "HTTP/2 stream #{stream_id} has already ended its response"
        end
      end
    end

    it "delivers every response and PING acknowledgment while PINGs race the direct sends" do
      ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
        ResponseDirectSendSpec.race_responses_against_pings(port, ResponseDirectSendSpec::RACE_ROUND_COUNT)
        accepted.receive[0].direct_response_send_count.should be > 0
      end
    end

    it "delivers every response and PING acknowledgment when each socket write lets other fibers run first" do
      wrap = ->(socket : TCPSocket) { ResponseDirectSendSpec::YieldingSocket.new(socket).as(ResponseDirectSendSpec::ObservedSocket) }
      ResponseDirectSendSpec.serving(wrap) do |port, accepted|
        ResponseDirectSendSpec.race_responses_against_pings(port, ResponseDirectSendSpec::RACE_ROUND_COUNT)
        accepted.receive[0].direct_response_send_count.should be > 0
      end
    end

    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      it "delivers every response and PING acknowledgment with the connection on four threads" do
        ResponseDirectSendSpec.in_parallel_context do
          ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
            ResponseDirectSendSpec.race_responses_against_pings(port, ResponseDirectSendSpec::PARALLEL_ROUND_MAX)
            accepted.receive[0].direct_response_send_count.should be > 0
          end
        end
      end
    {% end %}
  end
end
