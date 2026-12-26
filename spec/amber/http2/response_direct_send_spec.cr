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
  # Past `DIRECT_SEND_MAX_LEADING_BYTESIZE` (1 KiB) once HPACK-encoded:
  # the values repeat a character whose Huffman code is longer than a
  # byte, so the encoder sends them as they are.
  LARGE_HEADER_VALUE_SIZE = 1_200
  # The request body "/unread-and-hold" leaves unread.
  UNREAD_BODY_SIZE = 256
  # The 8-byte PING a spec queues in the core as another fiber would.
  QUEUED_PING_OPAQUE = "m3m3m3m3"

  # Coordinate the two writes on either side of the queue threshold.
  class_getter queue_step = Channel(Nil).new(1)
  class_getter queue_release = Channel(Nil).new(1)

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

  # Lets the handler of "/unread-and-hold" return once it ended its response.
  class_getter closed_response_release = Channel(Nil).new(1)

  # Holds one handler between the response close and its exception,
  # or before the response when the peer is going to reset the stream.
  class CreditHandler
    include HTTP::Handler

    getter held = Channel(Amber::HTTP2::Stream).new(1)
    getter release = Channel(Nil).new(1)

    def call(context : HTTP::Server::Context) : Nil
      if context.request.method == "GET"
        context.response.print(HELLO_BODY)
        return
      end
      response = context.response.as?(Amber::HTTP2::StreamResponse) || raise "missing HTTP/2 response"
      stream = response.stream
      body = stream.request_body || raise "missing POST body"
      ResponseDirectSendSpec.wait_until { body.@has_ended } || raise "missing END_STREAM"
      if context.request.path == "/unread-and-raise"
        response.print(HELLO_BODY)
        response.close
      end
      @held.send(stream)
      select
      when @release.receive
      when timeout(5.seconds)
        raise "missing handler release"
      end
      raise "handler failed after END_STREAM" if response.closed?
    end
  end

  # Serves:
  # - "/hold": waits for `held_request_release`, then answers `HELLO_BODY`;
  # - "/large": `LARGE_BODY_SIZE` bytes, past one DATA frame;
  # - "/late": `HELLO_BODY`, ended at once, then a write on its stream
  #   whose error goes to `late_write_errors`;
  # - "/empty": 204 with no body, so its HEADERS frame ends the stream;
  # - "/unread-and-raise" waits for the unread body, ends the response
  #   with `HELLO_BODY` and then raises to trigger the handler reset.
  # - "/unread-and-hold": waits for the whole request body without reading
  #   it, answers `HELLO_BODY`, ends the response, then waits for
  #   `closed_response_release`;
  # - "/large-header" and "/large-header-empty": `HELLO_BODY`, or a 204
  #   with no body, under a header of `LARGE_HEADER_VALUE_SIZE` bytes, so
  #   the header block is past the direct send head;
  # - "/tagged/TAG": `HELLO_BODY` with the response header `x-tag: TAG`;
  # - any other path: `HELLO_BODY`.
  class Handler
    include HTTP::Handler

    def call(context : HTTP::Server::Context)
      path = context.request.path
      ResponseDirectSendSpec.held_request_release.receive if path == "/hold"
      case path
      when "/queue-threshold"
        context.response.write(Bytes.new(262_143, 0x61_u8))
        context.response.flush
        ResponseDirectSendSpec.queue_step.send(nil)
        ResponseDirectSendSpec.queue_release.receive
        context.response.write("b".to_slice)
        context.response.flush
        ResponseDirectSendSpec.queue_step.send(nil)
        context.response.write("c".to_slice)
        context.response.flush
      when "/large"
        context.response.write(Bytes.new(LARGE_BODY_SIZE, 'l'.ord.to_u8))
      when "/late"
        write_after_the_response_ended(context)
      when "/empty"
        context.response.status = :no_content
      when "/unread-and-raise"
        end_response_leaving_the_body_unread(context)
        raise "handler failed after END_STREAM"
      when "/unread-and-hold"
        end_response_leaving_the_body_unread(context)
        ResponseDirectSendSpec.closed_response_release.receive
      when "/large-header"
        context.response.headers["x-filler"] = "~" * LARGE_HEADER_VALUE_SIZE
        context.response.print(HELLO_BODY)
      when "/large-header-empty"
        context.response.headers["x-filler"] = "^" * LARGE_HEADER_VALUE_SIZE
        context.response.status = :no_content
      else
        if tag = path.lchop?("/tagged/")
          context.response.headers["x-tag"] = tag
        end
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

    # Waits until the client has sent the whole request body (so the
    # response's END_STREAM closes the stream), reading none of it, then
    # answers and ends the response.
    private def end_response_leaving_the_body_unread(context : HTTP::Server::Context) : Nil
      response = context.response.as?(Amber::HTTP2::StreamResponse) || raise "not an HTTP/2 response"
      body = response.stream.request_body || raise "the request has no body"
      ResponseDirectSendSpec.wait_until { body.@has_ended } || raise "the request body never ended"
      response.print(HELLO_BODY)
      response.close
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
      if index = index_of_write_with(H2::FrameType::Headers, stream_id)
        list_of_writes[index]
      end
    end

    # Returns the index, among the writes, of the first write from *from*
    # on that holds a frame of *type* on *stream_id*.
    def index_of_write_with(type : H2::FrameType, stream_id : Int32, from : Int32 = 0) : Int32?
      list_of_writes.index(from) do |bytes|
        ResponseDirectSendSpec.list_of_written_frames(bytes).any? do |frame|
          frame.type == type.value && frame.stream_id == stream_id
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
  def self.serving(wrap : TCPSocket -> ObservedSocket, inline_serve_limit : Time::Span = Amber::HTTP2::ServeConnection::INLINE_SERVE_LIMIT,
                   config : Amber::Configuration::HTTP2Config = Amber::Configuration::HTTP2Config.new,
                   handler : HTTP::Handler = Handler.new, &) : Nil
    listener = TCPServer.new("127.0.0.1", 0)
    policy = Amber::HTTP2::ConnectionPolicy.new(config)
    accepted = Channel({ObservedSocket, Amber::HTTP2::ServeConnection}).new(16)
    spawn(name: "response direct send listener") do
      while socket = listener.accept?
        # As Amber's own listeners do: a direct send's payload is a write
        # of its own, which would otherwise wait for the client's delayed
        # acknowledgment of the head (about 40 ms on Linux).
        socket.tcp_nodelay = true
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
    socket = TCPSocket.new("127.0.0.1", port)
    socket.tcp_nodelay = true
    client = HTTP2TestClient.new(socket, initial_window_size: initial_window_size)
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

  # Returns the write the gated socket holds, failing after five seconds.
  def self.receive_held_write(gated_socket : GatedSocket) : Bytes
    select
    when held_write = gated_socket.write_held.receive
      held_write
    when timeout(5.seconds)
      fail "no write was held"
    end
  end

  # Holds the next server write, sends a POST whose body is still to come
  # (its handler runs in a fiber of its own, so the reader goes on
  # reading), and returns its stream id once its response's direct send
  # is held.
  def self.hold_direct_send_of_post(client : HTTP2TestClient, gated_socket : GatedSocket, path : String) : Int32
    gated_socket.hold_next_write
    stream_id = client.send_request("POST", path, sends_body_later: true)
    held_write = receive_held_write(gated_socket)
    starts_direct_response_send?(held_write).should be_true
    list_of_written_frames(held_write).map(&.stream_id).uniq.should eq [stream_id]
    stream_id
  end

  # The credit the core holds back until half the connection window is
  # pending (`Mica::HTTP2::Connection#credit_connection`).
  def self.pending_connection_credit(connection : Amber::HTTP2::ServeConnection) : Int64
    connection.@lock.synchronize { connection.@core.@connection_pending_credit }
  end

  # Fills the core's table of closed streams whose request bytes nobody
  # acknowledged, so the next stream to close with unread bytes evicts the
  # oldest entry, which holds *oldest_bytesize* bytes. Even ids belong to
  # no stream a client opens.
  def self.fill_closed_stream_table(connection : Amber::HTTP2::ServeConnection, oldest_bytesize : Int64) : Nil
    connection.@lock.synchronize do
      closed_unacknowledged = connection.@core.@closed_unacknowledged
      closed_unacknowledged.should be_empty
      H2::Connection::CLOSED_STREAMS_KEPT.times do |index|
        closed_unacknowledged[(index + 1) * 2] = index == 0 ? oldest_bytesize : 1_i64
      end
    end
  end

  # Returns true when the connection has no stream, no writer and nothing
  # queued.
  def self.idle?(connection : Amber::HTTP2::ServeConnection) : Bool
    connection.@lock.synchronize do
      connection.@streams.empty? && !connection.@is_writing.get && connection.@core.outbound_bytes == 0
    end
  end

  # Returns true when a write from *from* on holds a frame of *type* on
  # stream 0.
  def self.wrote_connection_frame?(socket : ObservedSocket, type : H2::FrameType, from : Int32) : Bool
    !socket.index_of_write_with(type, 0, from).nil?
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
  describe "#finish_stream" do
    context "at the boundary: an empty DATA frame or a full one-byte receive window" do
      {0_u8, 1_u8}.each do |count|
        # RFC 9113 §8.1.1. Exercise matching lengths and the omitted field
        # separately. Both must reach the same reset and credit transition.
        {false, true}.each do |declares_length|
          it "credits #{count} bytes once when a completed response is reset by the handler (declares length = #{declares_length})" do
            fields = declares_length ? [{"content-length", count.to_s}] : [] of {String, String}
            config = Amber::Configuration::HTTP2Config.new
            config.initial_window_size = 1
            handler = ResponseDirectSendSpec::CreditHandler.new
            ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket), config: config, handler: handler) do |port, accepted|
              ResponseDirectSendSpec.with_settled_client(port) do |client|
                _, connection = accepted.receive
                stream_id = client.send_request_with_body_at_once("POST", "/unread-and-raise", fields, Bytes.new(count.to_i32, 0x78_u8))
                stream = select
                when held = handler.held.receive
                  held
                when timeout(5.seconds)
                  fail "handler did not finish the response"
                end
                begin
                  stream.id.should eq stream_id
                  stream.has_ended_response?.should be_true
                  stream.was_reset?.should be_false
                  ResponseDirectSendSpec.pending_connection_credit(connection).should eq 0
                  retained = connection.@lock.synchronize { connection.@core.@closed_unacknowledged[stream_id]? }
                  if count == 0_u8
                    retained.should be_nil
                  else
                    retained.should eq count
                  end
                ensure
                  handler.release.send(nil)
                end
                client.response(stream_id).status.should eq 200
                ResponseDirectSendSpec.wait_until do
                  connection.@lock.synchronize { stream.was_reset? && stream.@list_of_request_headers.nil? }
                end.should be_true
                ResponseDirectSendSpec.get_and_check(client)
                ResponseDirectSendSpec.pending_connection_credit(connection).should eq count
                connection.@lock.synchronize { connection.@core.@closed_unacknowledged.empty? }.should be_true
                connection.@lock.synchronize { connection.@discarded_bytesize_by_stream_id.has_key?(stream_id) }.should be_false
              end
            end
          end
        end
      end
    end

    context "just past the boundary: two DATA bytes in a one-byte stream window (RFC 9113 §6.9.1)" do
      it "sends RST_STREAM FLOW_CONTROL_ERROR before a response" do
        config = Amber::Configuration::HTTP2Config.new
        config.initial_window_size = 1
        ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket), config: config) do |port, _accepted|
          ResponseDirectSendSpec.with_settled_client(port) do |client|
            stream_id = client.send_request_with_body_at_once("POST", "/unread-and-raise", [] of {String, String}, "xy".to_slice)
            result = client.response(stream_id)
            result.reset_code.should eq H2::ErrorCode::FlowControlError.value
            result.header(":status").should be_nil
            ResponseDirectSendSpec.get_and_check(client)
          end
        end
      end
    end

    it "preserves the one byte Mica already credited when the peer reset the open stream" do
      handler = ResponseDirectSendSpec::CreditHandler.new
      ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket), handler: handler) do |port, accepted|
        ResponseDirectSendSpec.with_settled_client(port) do |client|
          _, connection = accepted.receive
          stream_id = client.send_request_with_body_at_once("POST", "/peer-reset", [] of {String, String}, "x".to_slice)
          stream = select
          when held = handler.held.receive
            held
          when timeout(5.seconds)
            fail "handler did not receive the unread POST"
          end
          begin
            stream.was_reset?.should be_false
            ResponseDirectSendSpec.pending_connection_credit(connection).should eq 0
            client.send_reset(stream_id)
            ResponseDirectSendSpec.wait_until { connection.@lock.synchronize { stream.was_reset? } }.should be_true
            ResponseDirectSendSpec.pending_connection_credit(connection).should eq 1
          ensure
            handler.release.send(nil)
          end
          ResponseDirectSendSpec.wait_until { connection.@lock.synchronize { stream.@list_of_request_headers.nil? } }.should be_true
          ResponseDirectSendSpec.get_and_check(client)
          ResponseDirectSendSpec.pending_connection_credit(connection).should eq 1
          connection.@lock.synchronize { connection.@core.@closed_unacknowledged.empty? }.should be_true
          connection.@lock.synchronize { connection.@discarded_bytesize_by_stream_id.has_key?(stream_id) }.should be_false
        end
      end
    end

    it "retires the closed stream as soon as the handler leaves one unread byte" do
      ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
        ResponseDirectSendSpec.with_settled_client(port) do |client|
          _, connection = accepted.receive
          stream_id = client.send_request_with_body_at_once("POST", "/unread-and-raise", [] of {String, String}, "x".to_slice)
          client.response(stream_id).status.should eq 200
          ResponseDirectSendSpec.wait_until { ResponseDirectSendSpec.pending_connection_credit(connection) == 1 }.should be_true
          connection.@lock.synchronize { connection.@core.@closed_unacknowledged.empty? }.should be_true
        end
      end
    end

    context "just past the boundary: a declared body byte never arrives" do
      it "resets the incomplete request with PROTOCOL_ERROR and credits zero bytes" do
        ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
          ResponseDirectSendSpec.with_settled_client(port) do |client|
            _, connection = accepted.receive
            stream_id = client.send_request_with_body_at_once("POST", "/unread-and-raise", [{"content-length", "1"}], Bytes.empty)
            refused = client.response(stream_id)
            refused.header(":status").should be_nil
            refused.reset_code.should eq H2::ErrorCode::ProtocolError.value
            ResponseDirectSendSpec.get_and_check(client)
            ResponseDirectSendSpec.pending_connection_credit(connection).should eq 0
            connection.@lock.synchronize { connection.@core.@closed_unacknowledged.empty? }.should be_true
          end
        end
      end
    end

    context "just past the boundary: one DATA byte exceeds the declared zero length" do
      it "resets the stream with PROTOCOL_ERROR and credits the received byte once" do
        ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
          ResponseDirectSendSpec.with_settled_client(port) do |client|
            _, connection = accepted.receive
            ResponseDirectSendSpec.pending_connection_credit(connection).should eq 0
            stream_id = client.send_request_with_body_at_once("POST", "/unread-and-raise", [{"content-length", "0"}], "x".to_slice)
            refused = client.response(stream_id)
            refused.header(":status").should be_nil
            refused.reset_code.should eq H2::ErrorCode::ProtocolError.value
            ResponseDirectSendSpec.pending_connection_credit(connection).should eq 1
            ResponseDirectSendSpec.get_and_check(client)
            ResponseDirectSendSpec.pending_connection_credit(connection).should eq 1
            connection.@lock.synchronize { connection.@core.@closed_unacknowledged.empty? }.should be_true
            connection.@lock.synchronize { connection.@discarded_bytesize_by_stream_id.has_key?(stream_id) }.should be_false
          end
        end
      end
    end

    # RFC 9113 §6.9.1. The connection's credit survives the stream.
    context "at the boundary: unread DATA reaches half the connection window" do
      it "returns the exact credit before the next response after a handler ends its response and raises" do
        config = Amber::Configuration::HTTP2Config.new
        config.connection_window_size = 65_535
        ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket), config: config) do |port, accepted|
          ResponseDirectSendSpec.with_settled_client(port) do |client|
            socket, connection = accepted.receive
            client.opens_windows = false
            ResponseDirectSendSpec.pending_connection_credit(connection).should eq 0
            # Two single-frame POSTs stop one byte short of the update.
            2.times do
              stream_id = client.send_request_with_body_at_once("POST", "/unread-and-raise", [] of {String, String},
                Bytes.new(16_383, 0x62_u8))
              client.response(stream_id).body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
            end
            ResponseDirectSendSpec.wait_until do
              ResponseDirectSendSpec.pending_connection_credit(connection) == 32_766
            end.should be_true
            client.count_of_window_updates_received.get.should eq 0

            stream_id = client.send_request_with_body_at_once("POST", "/unread-and-raise", [] of {String, String}, "x".to_slice)
            client.response(stream_id).status.should eq 200
            ResponseDirectSendSpec.wait_until { client.count_of_window_updates_received.get == 1 }.should be_true
            index = socket.index_of_write_with(H2::FrameType::WindowUpdate, 0) || fail("missing connection WINDOW_UPDATE")
            socket.list_of_writes[index].should eq H2::WindowUpdateFrame.new(0_u32, 32_767_u32).to_slice(max_frame_size: 16_384)
            ResponseDirectSendSpec.pending_connection_credit(connection).should eq 0
            connection.@lock.synchronize { connection.@core.@closed_unacknowledged.empty? }.should be_true

            # One byte beyond the threshold starts the next update. The
            # closed-stream table must have nothing left to credit again.
            next_id = client.send_request_with_body_at_once("POST", "/unread-and-raise", [] of {String, String}, "y".to_slice)
            client.response(next_id).status.should eq 200
            ResponseDirectSendSpec.wait_until { ResponseDirectSendSpec.pending_connection_credit(connection) == 1 }.should be_true
            ResponseDirectSendSpec.get_and_check(client)
            client.count_of_window_updates_received.get.should eq 1
            connection.@lock.synchronize { connection.@core.@closed_unacknowledged.empty? }.should be_true
          end
        end
      end
    end
  end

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

    it "queues a lone stream's response behind a frame another fiber queued and has not yet woken the writer for" do
      ResponseDirectSendSpec.with_gated_connection do |client, gated_socket, connection|
        sends_before = gated_socket.direct_response_send_count
        stream_id = client.send_request("GET", "/hold")
        ResponseDirectSendSpec.wait_until { connection.@lock.synchronize { connection.@streams.size == 1 } }.should be_true
        # As the reader, `#finish_stream`, `#reset_stream` or
        # `#read_request_body` leaves a frame between its unlock and its
        # `#wake_writer`: queued, with no fiber holding the right to write.
        connection.@lock.synchronize { connection.@core.ping(ResponseDirectSendSpec::QUEUED_PING_OPAQUE.to_slice) }
        connection.@is_writing.get.should be_false
        connection.@core.outbound_bytes.should eq H2::FRAME_HEADER_SIZE + 8
        ResponseDirectSendSpec.held_request_release.send(nil)
        client.response(stream_id).body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
        gated_socket.direct_response_send_count.should eq sends_before

        # The queued path wrote the PING first, then the whole response.
        write = gated_socket.write_with_headers_of(stream_id) || fail("no HEADERS for stream #{stream_id}")
        list_of_frames = ResponseDirectSendSpec.list_of_written_frames(write)
        list_of_frames.map(&.type).should eq [H2::FrameType::Ping.value, H2::FrameType::Headers.value, H2::FrameType::Data.value]
        list_of_frames.map(&.stream_id).should eq [0, stream_id, stream_id]
        list_of_frames.last.present_bytesize.should eq ResponseDirectSendSpec::HELLO_BODY.bytesize
      end
    end

    it "writes the connection WINDOW_UPDATE the core queues as a direct send closes its stream, before the handler returns" do
      # A long inline serve limit keeps the watchdog from starting a
      # writer while the last handler holds.
      ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket), 1.hour) do |port, accepted|
        ResponseDirectSendSpec.with_settled_client(port) do |client|
          observed_socket, connection = accepted.receive
          # The client sends nothing unasked, so nothing it sends wakes a
          # writer.
          client.opens_windows = false
          half_window = connection.@core.@limits.connection_window_size // 2
          # Placed in the core by hand, so the example needs no thousand
          # requests and does not depend on how streams come to stay
          # unacknowledged (amberframework/amber#1581).
          ResponseDirectSendSpec.fill_closed_stream_table(connection, half_window.to_i64)
          ResponseDirectSendSpec.pending_connection_credit(connection).should eq 0

          sends_before = observed_socket.direct_response_send_count
          writes_before = observed_socket.list_of_writes.size
          begin
            stream_id = client.send_request_with_body_at_once("POST", "/unread-and-hold", [] of {String, String},
              Bytes.new(ResponseDirectSendSpec::UNREAD_BODY_SIZE, 'b'.ord.to_u8))
            client.response(stream_id).body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
            observed_socket.direct_response_send_count.should eq sends_before + 1
            # The direct send's END_STREAM evicted the oldest entry and
            # credited half a window; the WINDOW_UPDATE goes out while the
            # handler holds.
            ResponseDirectSendSpec.wait_until do
              ResponseDirectSendSpec.wrote_connection_frame?(observed_socket, H2::FrameType::WindowUpdate, writes_before)
            end.should be_true
            ResponseDirectSendSpec.pending_connection_credit(connection).should eq 0
          ensure
            ResponseDirectSendSpec.closed_response_release.send(nil)
          end
        end
      end
    end

    it "queues a response with a body whose header block is past the direct send head, and the next response decodes and goes out directly" do
      ResponseDirectSendSpec.serving(->ResponseDirectSendSpec.observed(TCPSocket)) do |port, accepted|
        ResponseDirectSendSpec.with_settled_client(port) do |client|
          observed_socket, _connection = accepted.receive
          sends_before = observed_socket.direct_response_send_count

          stream_id = client.send_request("GET", "/large-header")
          result = client.response(stream_id)
          result.status.should eq 200
          result.header("x-filler").should eq "~" * ResponseDirectSendSpec::LARGE_HEADER_VALUE_SIZE
          result.body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
          write = observed_socket.write_with_headers_of(stream_id) || fail("no HEADERS for stream #{stream_id}")
          list_of_frames = ResponseDirectSendSpec.list_of_written_frames(write)
          list_of_frames.map(&.type).should eq [H2::FrameType::Headers.value, H2::FrameType::Data.value]
          list_of_frames.first.declared_bytesize.should be > Amber::HTTP2::ServeConnection::DIRECT_SEND_MAX_LEADING_BYTESIZE
          list_of_frames.last.present_bytesize.should eq ResponseDirectSendSpec::HELLO_BODY.bytesize

          observed_socket.direct_response_send_count.should eq sends_before

          # The header table both sides keep is intact: the next response
          # decodes, and a small one goes out directly again.
          tagged_id = client.send_request("GET", "/tagged/after-large-headers")
          tagged_result = client.response(tagged_id)
          tagged_result.status.should eq 200
          tagged_result.header("x-tag").should eq "after-large-headers"
          tagged_result.body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
          observed_socket.direct_response_send_count.should eq sends_before + 1
        end
      end
    end

    it "queues a body-less response whose header block is past the direct send head, and the next response decodes and goes out directly" do
      ResponseDirectSendSpec.with_gated_connection do |client, gated_socket, connection|
        sends_before = gated_socket.direct_response_send_count
        gated_socket.hold_next_write
        stream_id = client.send_request("GET", "/large-header-empty")
        list_of_frames = ResponseDirectSendSpec.list_of_written_frames(ResponseDirectSendSpec.receive_held_write(gated_socket))
        list_of_frames.map(&.type).should eq [H2::FrameType::Headers.value]
        list_of_frames.first.declared_bytesize.should be > Amber::HTTP2::ServeConnection::DIRECT_SEND_MAX_LEADING_BYTESIZE
        # A direct send would write the same one frame; only the queued
        # writer copies the core's bytes out first.
        connection.@outbound_copy.empty?.should be_false
        gated_socket.release_held_write
        result = client.response(stream_id)
        result.status.should eq 204
        result.has_ended?.should be_true
        result.header("x-filler").should eq "^" * ResponseDirectSendSpec::LARGE_HEADER_VALUE_SIZE

        ResponseDirectSendSpec.wait_until { ResponseDirectSendSpec.idle?(connection) }.should be_true
        tagged_result = client.response(client.send_request("GET", "/tagged/after-large-header"))
        tagged_result.header("x-tag").should eq "after-large-header"
        tagged_result.body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
        gated_socket.direct_response_send_count.should eq sends_before + 1
      end
    end

    it "keeps a second stream's HEADERS behind a held direct send, so the header table's order is the wire's" do
      ResponseDirectSendSpec.with_gated_connection do |client, gated_socket, connection|
        sends_before = gated_socket.direct_response_send_count
        first_id = ResponseDirectSendSpec.hold_direct_send_of_post(client, gated_socket, "/tagged/first")
        # The second stream's handler encodes its HEADERS after the first
        # stream's, queues them and finds the right to write held.
        second_id = client.send_request("GET", "/tagged/second")
        ResponseDirectSendSpec.wait_until { connection.@is_write_pending.get }.should be_true
        connection.@lock.synchronize { connection.@core.outbound_bytes }.should be > 0
        gated_socket.release_held_write

        first_result = client.response(first_id)
        first_result.header("x-tag").should eq "first"
        first_result.body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
        second_result = client.response(second_id)
        second_result.status.should eq 200
        second_result.header("x-tag").should eq "second"
        second_result.body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
        gated_socket.direct_response_send_count.should eq sends_before + 1

        # The held head, then its payload, then the second stream's frames.
        head_index = gated_socket.index_of_write_with(H2::FrameType::Headers, first_id) || fail("no HEADERS for stream #{first_id}")
        list_of_writes = gated_socket.list_of_writes
        String.new(list_of_writes[head_index + 1]).should eq ResponseDirectSendSpec::HELLO_BODY
        second_index = gated_socket.index_of_write_with(H2::FrameType::Headers, second_id) || fail("no HEADERS for stream #{second_id}")
        second_index.should be > head_index + 1

        client.send_body(first_id, Bytes.empty)
        ResponseDirectSendSpec.wait_until { ResponseDirectSendSpec.idle?(connection) }.should be_true
        ResponseDirectSendSpec.get_and_check(client)
        gated_socket.direct_response_send_count.should eq sends_before + 2
      end
    end

    it "writes an RST_STREAM the reader queues for the lone stream after its held direct send" do
      ResponseDirectSendSpec.with_gated_connection do |client, gated_socket, connection|
        sends_before = gated_socket.direct_response_send_count
        stream_id = ResponseDirectSendSpec.hold_direct_send_of_post(client, gated_socket, "/hello")
        # A WINDOW_UPDATE with no increment on the stream is a stream
        # error: the core queues RST_STREAM (PROTOCOL_ERROR) under the lock
        # and the reader wakes the writer after releasing it.
        client.write_frame(H2::WindowUpdateFrame.new(stream_id.to_u32, 0_u32))
        ResponseDirectSendSpec.wait_until { connection.@is_write_pending.get }.should be_true
        connection.@lock.synchronize { connection.@streams.has_key?(stream_id) }.should be_false
        gated_socket.release_held_write

        result = client.response(stream_id)
        ResponseDirectSendSpec.wait_until { !client.stream(stream_id).reset_code.nil? }.should be_true
        result.body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
        result.has_ended?.should be_true
        client.stream(stream_id).reset_code.should eq H2::ErrorCode::ProtocolError.value

        # The held head, its payload, then the RST_STREAM.
        head_index = gated_socket.index_of_write_with(H2::FrameType::Headers, stream_id) || fail("no HEADERS for stream #{stream_id}")
        String.new(gated_socket.list_of_writes[head_index + 1]).should eq ResponseDirectSendSpec::HELLO_BODY
        reset_index = gated_socket.index_of_write_with(H2::FrameType::RstStream, stream_id) || fail("no RST_STREAM for stream #{stream_id}")
        reset_index.should be > head_index + 1

        # The right to write was given up, and the next lone stream goes
        # out directly.
        ResponseDirectSendSpec.wait_until { ResponseDirectSendSpec.idle?(connection) }.should be_true
        ResponseDirectSendSpec.get_and_check(client)
        gated_socket.direct_response_send_count.should eq sends_before + 2
      end
    end

    it "writes the drain's GOAWAY and PING after a held direct send, then the final GOAWAY" do
      ResponseDirectSendSpec.with_gated_connection do |client, gated_socket, connection|
        sends_before = gated_socket.direct_response_send_count
        stream_id = ResponseDirectSendSpec.hold_direct_send_of_post(client, gated_socket, "/hello")
        connection.start_drain
        connection.@is_write_pending.get.should be_true
        gated_socket.release_held_write

        client.response(stream_id).body.to_s.should eq ResponseDirectSendSpec::HELLO_BODY
        list_of_goaways = Array.new(2) do
          select
          when goaway = client.goaway_received.receive
            goaway
          when timeout(5.seconds)
            fail "the drain's GOAWAY frames never arrived"
          end
        end
        list_of_goaways.map(&.last_stream_id).should eq [0x7FFF_FFFF_u32, stream_id.to_u32]
        gated_socket.direct_response_send_count.should eq sends_before + 1

        # The held head and its payload, then GOAWAY with the PING.
        head_index = gated_socket.index_of_write_with(H2::FrameType::Headers, stream_id) || fail("no HEADERS for stream #{stream_id}")
        String.new(gated_socket.list_of_writes[head_index + 1]).should eq ResponseDirectSendSpec::HELLO_BODY
        goaway_index = gated_socket.index_of_write_with(H2::FrameType::Goaway, 0) || fail("no GOAWAY")
        goaway_index.should be > head_index + 1
        ResponseDirectSendSpec.list_of_written_frames(gated_socket.list_of_writes[goaway_index]).map(&.type).should eq [
          H2::FrameType::Goaway.value, H2::FrameType::Ping.value,
        ]

        # Its handler done, the stream is forgotten and the drained
        # connection closes.
        client.wait_until_closed.should be_true
        connection.@lock.synchronize { connection.@streams.empty? }.should be_true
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

describe "HTTP/2 outbound queue credit (RFC 9113 §10.5)" do
  it "holds the next payload at 262,144 bytes and wakes the right stream on drain" do
    ResponseDirectSendSpec.with_gated_connection do |client, socket, connection|
      ResponseDirectSendSpec.hold_writer_on_ping_acknowledgment(client, socket)
      connection.@lock.synchronize { connection.@queued_bytesize }.should eq 0
      client.send_window_update(0, 1_048_576)
      stream_id = client.send_request("POST", "/queue-threshold", sends_body_later: true)
      client.send_window_update(stream_id, 1_048_576)
      released = false
      begin
        select
        when ResponseDirectSendSpec.queue_step.receive
        when timeout(5.seconds)
          fail "the sender stopped below the high-water mark"
        end
        connection.@lock.synchronize { connection.@queued_bytesize }.should eq 262_143
        connection.@lock.synchronize { connection.@list_of_streams_waiting_for_queue.empty? }.should be_true
        ResponseDirectSendSpec.queue_release.send(nil)
        released = true
        select
        when ResponseDirectSendSpec.queue_step.receive
        when timeout(5.seconds)
          fail "the byte at the high-water mark was never queued"
        end
        ResponseDirectSendSpec.wait_until do
          connection.@lock.synchronize { connection.@list_of_streams_waiting_for_queue.size == 1 }
        end.should be_true
        connection.@lock.synchronize { connection.@queued_bytesize }.should eq 262_144
        connection.@lock.synchronize { connection.@list_of_streams_waiting_for_queue.first.id }.should eq stream_id
        socket.release_held_write
        result = client.response(stream_id)
        result.status.should eq 200
        result.body.size.should eq 262_145
        result.body.to_slice[262_143, 2].should eq "bc".to_slice
        client.send_body(stream_id, Bytes.empty)
        ResponseDirectSendSpec.wait_until { ResponseDirectSendSpec.idle?(connection) }.should be_true
        connection.@lock.synchronize { connection.@queued_bytesize }.should eq 0
        connection.@lock.synchronize { connection.@list_of_streams_waiting_for_queue.empty? }.should be_true
      ensure
        unless released
          select
          when ResponseDirectSendSpec.queue_release.send(nil)
          else
          end
        end
        socket.let_any_held_write_go
      end
    end
  end
end

describe "The HTTP/2 unread answer budget (RFC 9113 §10.5)" do
  # The control frame count is a separate, shorter-lived limit. Model
  # elapsed policy windows in memory without waiting on a socket.
  it "allows exactly a MiB of pending answers and stops at one byte over" do
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    policy.limits.max_outbound_queue_bytes.should eq 1_048_576
    settings = H2::SettingsFrame.new([] of H2::Setting).to_slice(max_frame_size: 16_384)
    ping = H2::PingFrame.new(1_u64, ack: false).to_slice(max_frame_size: 16_384)
    {true, false}.each do |exact|
      core = H2::Connection.new(:server, policy.limits)
      core.receive_data(H2::PREFACE + settings)
      core.data_to_send
      core.outbound_bytes.should eq 0
      # 15 nine-byte SETTINGS ACKs align 61,673 seventeen-byte replies
      # with the exact limit. 61,681 replies alone cost 1,048,577 bytes.
      15.times { core.receive_data(settings) } if exact
      count = exact ? 61_673_u16 : 61_681_u16
      (count - 1).times do |i|
        core.tick((i.to_i64 * 20).milliseconds) if i % 500 == 0
        core.receive_data(ping) do |event|
          fail "unexpected event before the last reply: #{event}" unless event.is_a?(H2::PingReceived)
        end
      end
      core.closed?.should be_false
      core.outbound_bytes.should eq(exact ? 1_048_559 : 1_048_560)
      events = core.receive_data(ping)
      if exact
        events.size.should eq 1
        events.first.should be_a(H2::PingReceived)
        core.outbound_bytes.should eq 1_048_576
        core.closed?.should be_false
        core.data_to_send.size.should eq 1_048_576
        core.outbound_bytes.should eq 0
      else
        ended = events.last.as?(H2::ConnectionTerminated) || fail("missing connection error")
        ended.error_code.should eq H2::ErrorCode::EnhanceYourCalm
        String.new(ended.additional_data).should eq "The peer left 1048577 bytes of answers unread"
        core.closed?.should be_true
        parser = H2::FrameParser.new(limits: H2::FrameLimits::CLIENT, expect_preface: false)
        list_of_goaways = [] of H2::GoawayFrame
        parser.feed(core.data_to_send) do |frame|
          list_of_goaways << frame if frame.is_a?(H2::GoawayFrame)
        end
        list_of_goaways.size.should eq 1
        list_of_goaways.first.error_code.should eq H2::ErrorCode::EnhanceYourCalm
        list_of_goaways.first.debug_data.should eq ended.additional_data
        core.outbound_bytes.should eq 0
      end
    end
  end
end

describe "The HTTP/2 unread answer budget of the internal_server preset (RFC 9113 §10.5)" do
  it "allows exactly 4 MiB of pending answers and stops at one byte over" do
    config = Amber::Configuration::HTTP2Config.new
    config.limits = "internal_server"
    policy = Amber::HTTP2::ConnectionPolicy.new(config)
    policy.limits.max_outbound_queue_bytes.should eq 4_194_304
    settings = H2::SettingsFrame.new([] of H2::Setting).to_slice(max_frame_size: 16_384)
    ping = H2::PingFrame.new(1_u64, ack: false).to_slice(max_frame_size: 16_384)
    {true, false}.each do |exact|
      core = H2::Connection.new(:server, policy.limits)
      core.receive_data(H2::PREFACE + settings)
      core.data_to_send
      # Nine-byte SETTINGS ACKs and seventeen-byte PING replies:
      # 9 and 246,719 cost 4,194,304 bytes; 11 and 246,718 cost one more.
      (exact ? 9 : 11).times { core.receive_data(settings) }
      count = exact ? 246_719_u32 : 246_718_u32
      (count - 1).times do |i|
        core.tick((i.to_i64 * 20).milliseconds) if i % 500 == 0
        core.receive_data(ping) do |event|
          fail "unexpected event before the last reply: #{event}" unless event.is_a?(H2::PingReceived)
        end
      end
      core.closed?.should be_false
      core.outbound_bytes.should eq(exact ? 4_194_287 : 4_194_288)
      events = core.receive_data(ping)
      if exact
        events.size.should eq 1
        events.first.should be_a(H2::PingReceived)
        core.outbound_bytes.should eq 4_194_304
        core.closed?.should be_false
      else
        ended = events.last.as?(H2::ConnectionTerminated) || fail("missing connection error")
        ended.error_code.should eq H2::ErrorCode::EnhanceYourCalm
        String.new(ended.additional_data).should eq "The peer left 4194305 bytes of answers unread"
        core.closed?.should be_true
      end
    end
  end
end
