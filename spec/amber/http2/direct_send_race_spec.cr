require "../../spec_helper"
require "../../support/http2_test_client"

# A WebSocket over HTTP/2 whose messages leave by the direct send
# (`ServeConnection#send_frame_directly`), which gives up the right to write
# without the connection's lock, raced against every sender that queues
# frames in the core meanwhile: other streams' responses, the WINDOW_UPDATEs
# the server owes for the client's tunnel messages, and PING
# acknowledgments. Every frame must reach the client, the tunnel's messages
# in order. Run it under the default build and under
# `-Dpreview_mt -Dexecution_context`.

private alias H2 = ::Mica::HTTP2

# Counts the direct sends that went out, and the times a direct sender
# found, on giving up the right to write, that a writer was wanted meanwhile.
class Amber::HTTP2::ServeConnection
  # An `Atomic` is a struct: it is changed through the class variable,
  # never through the copy a getter returns.
  @@direct_send_count = Atomic(Int32).new(0)
  @@pending_write_after_direct_send_count = Atomic(Int32).new(0)

  def self.direct_send_count : Int32
    @@direct_send_count.get
  end

  def self.pending_write_after_direct_send_count : Int32
    @@pending_write_after_direct_send_count.get
  end

  protected def send_frame_directly(stream : Stream, head : Bytes, payload : Bytes) : Bool
    has_sent = previous_def
    @@direct_send_count.add(1) if has_sent
    has_sent
  end

  private def give_up_right_to_write_after_direct_send : Nil
    @@pending_write_after_direct_send_count.add(1) if @is_write_pending.get
    previous_def
  end
end

module DirectSendRaceSpec
  TUNNEL_MESSAGE_COUNT =  3_000
  CLIENT_MESSAGE_COUNT =    400
  GET_COUNT            =     60
  PING_COUNT           =    300
  GET_BODY_BYTESIZE    = 20_000

  # The size of the server's tunnel message number *index*: mostly small,
  # every fifth past one DATA frame, so some messages wait for flow control
  # and take the buffered path between direct ones.
  def self.tunnel_message_bytesize(index : Int32) : Int32
    index % 5 == 4 ? 17_000 : 36 + index % 200
  end

  # Serves a tunnel that sends `TUNNEL_MESSAGE_COUNT` numbered binary
  # messages from a fiber of its own while its handler reads what the
  # client sends, and a GET that answers `GET_BODY_BYTESIZE` bytes.
  class Handler
    include HTTP::Handler

    def call(context : HTTP::Server::Context)
      request = context.request
      response = context.response
      unless request.opens_websocket_over_http2?
        response.write(Bytes.new(GET_BODY_BYTESIZE, 'b'.ord.to_u8))
        return
      end
      response.status = :ok
      if request.path == "/answer"
        answer_each_message(context)
        return
      end
      response.upgrade do |io|
        protocol = Amber::WebSockets::BoundedProtocol.new(io, 1_048_576, sync_close: false)
        sender_done = Channel(Exception?).new(1)
        spawn(name: "direct send race sender") do
          TUNNEL_MESSAGE_COUNT.times do |index|
            message = Bytes.new(DirectSendRaceSpec.tunnel_message_bytesize(index), 'm'.ord.to_u8)
            IO::ByteFormat::BigEndian.encode(index.to_u32, message)
            protocol.send(message, HTTP::WebSocket::Protocol::Opcode::BINARY)
          end
          sender_done.send(nil)
        rescue error
          sender_done.send(error)
        end
        buffer = Bytes.new(4_096)
        begin
          loop { protocol.receive(buffer) }
        rescue IO::EOFError
          # The client ended its side.
        end
        if error = sender_done.receive
          raise error
        end
      end
    end

    # Answers each message the client sends with one binary message of 36
    # bytes, sent from a fiber of its own while the handler goes back to
    # reading.
    private def answer_each_message(context : HTTP::Server::Context) : Nil
      context.response.upgrade do |io|
        protocol = Amber::WebSockets::BoundedProtocol.new(io, 1_048_576, sync_close: false)
        buffer = Bytes.new(4_096)
        begin
          loop do
            protocol.receive(buffer)
            spawn(name: "direct send race answer") do
              protocol.send(Bytes.new(36, 0x61_u8), HTTP::WebSocket::Protocol::Opcode::BINARY)
            rescue IO::Error
              # The connection ended first.
            end
          end
        rescue IO::EOFError
          # The client ended its side.
        end
      end
    end
  end

  # A server socket whose next write, once `#hold_next_write` was called,
  # waits until `#release_held_write`, after telling `#write_held`.
  class GatedSocket < IO
    getter write_held = Channel(Nil).new(1)
    @is_holding_next_write = Atomic(Bool).new(false)
    @write_released = Channel(Nil).new(1)

    def initialize(@socket : TCPSocket)
    end

    def hold_next_write : Nil
      @is_holding_next_write.set(true)
    end

    def release_held_write : Nil
      @write_released.send(nil)
    end

    def read(slice : Bytes) : Int32
      @socket.read(slice)
    end

    def write(slice : Bytes) : Nil
      if @is_holding_next_write.swap(false)
        @write_held.send(nil)
        @write_released.receive
      end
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

  # Serves one connection to a loopback port with a bare `ServeConnection`
  # of `Handler` over a `GatedSocket`; the block gets the port, then the
  # socket and the connection once accepted.
  def self.serving_gated(&)
    listener = TCPServer.new("127.0.0.1", 0)
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    accepted = Channel({GatedSocket, Amber::HTTP2::ServeConnection}).new(1)
    spawn(name: "direct send gated listener") do
      if socket = listener.accept?
        gated_socket = GatedSocket.new(socket)
        connection = Amber::HTTP2::ServeConnection.new(gated_socket, Handler.new, policy, inline_serve_limit: 1.hour)
        accepted.send({gated_socket, connection})
        connection.perform
      end
    end
    begin
      yield listener.local_address.port, accepted
    ensure
      listener.close
    end
  end

  # A server socket whose every write first lets the other fibers run, so
  # a direct sender holds the right to write while the reader and the
  # other streams queue frames.
  class YieldingSocket < IO
    def initialize(@socket : TCPSocket)
    end

    def read(slice : Bytes) : Int32
      @socket.read(slice)
    end

    def write(slice : Bytes) : Nil
      Fiber.yield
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

  # Serves each connection to a loopback port with a bare `ServeConnection`
  # of `Handler` (over a `YieldingSocket` when *yields_on_write*), for the
  # block, which gets the port.
  def self.serving(yields_on_write : Bool, &)
    listener = TCPServer.new("127.0.0.1", 0)
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    handler = Handler.new
    spawn(name: "direct send race listener") do
      while socket = listener.accept?
        server_socket = yields_on_write ? YieldingSocket.new(socket) : socket
        connection = Amber::HTTP2::ServeConnection.new(server_socket, handler, policy)
        spawn(name: "direct send race connection") { connection.perform }
      end
    end
    begin
      yield listener.local_address.port
    ensure
      listener.close
    end
  end

  # Returns the numbers of the binary WebSocket frames in *bytes*, checking
  # each frame's size.
  def self.list_of_message_numbers(bytes : Bytes) : Array(Int32)
    list_of_numbers = [] of Int32
    offset = 0
    while offset < bytes.size
      bytes[offset].should eq 0x82_u8
      length = bytes[offset + 1].to_i
      offset += 2
      if length == 126
        length = IO::ByteFormat::BigEndian.decode(UInt16, bytes[offset, 2]).to_i
        offset += 2
      end
      number = IO::ByteFormat::BigEndian.decode(UInt32, bytes[offset, 4]).to_i
      length.should eq tunnel_message_bytesize(number)
      list_of_numbers << number
      offset += length
    end
    list_of_numbers
  end

  # A client WebSocket frame (binary, masked with a zero key) of *bytesize*
  # bytes.
  def self.client_message(bytesize : Int32) : Bytes
    frame = IO::Memory.new
    frame.write_byte(0x82_u8)
    frame.write_byte(0xFE_u8)
    frame.write_bytes(bytesize.to_u16, IO::ByteFormat::BigEndian)
    frame.write(Bytes.new(4))
    frame.write(Bytes.new(bytesize, 'c'.ord.to_u8))
    frame.to_slice
  end

  # Waits up to *timeout* for the block to return true; returns whether
  # it did.
  def self.wait_until(timeout : Time::Span = 5.seconds, & : -> Bool) : Bool
    deadline = Time.instant + timeout
    until yield
      return false if Time.instant > deadline
      sleep 1.millisecond
    end
    true
  end

  # Opens a tunnel and, while the server sends its messages, sends GETs,
  # PINGs and tunnel messages of its own; checks every frame arrived.
  def self.race_and_check_every_frame(port : Int32) : Nil
    client = HTTP2TestClient.new(TCPSocket.new("127.0.0.1", port))
    tunnel_id = client.send_request("CONNECT", "/race", [{":protocol", "websocket"}], sends_body_later: true)
    tunnel = client.stream(tunnel_id)
    deadline = Time.instant + 10.seconds
    until tunnel.status == 200 || Time.instant > deadline
      sleep 1.millisecond
    end
    tunnel.status.should eq 200

    list_of_done = Channel(Nil).new(3)
    list_of_get_ids = [] of Int32
    spawn(name: "direct send race gets") do
      DirectSendRaceSpec::GET_COUNT.times { list_of_get_ids << client.send_request("GET", "/body") }
      list_of_done.send(nil)
    end
    spawn(name: "direct send race pings") do
      DirectSendRaceSpec::PING_COUNT.times do |index|
        client.write_frame(H2::PingFrame.new(index.to_u64, ack: false))
        Fiber.yield
      end
      list_of_done.send(nil)
    end
    spawn(name: "direct send race client messages") do
      # 400 messages of 1,000 bytes: the server owes several
      # WINDOW_UPDATEs for them as its handler reads.
      DirectSendRaceSpec::CLIENT_MESSAGE_COUNT.times do
        client.send_body(tunnel_id, DirectSendRaceSpec.client_message(1_000), ends_stream: false)
      end
      list_of_done.send(nil)
    end
    3.times { list_of_done.receive }

    list_of_get_ids.each do |get_id|
      result = client.response(get_id, 30.seconds)
      result.status.should eq 200
      result.body.size.should eq DirectSendRaceSpec::GET_BODY_BYTESIZE
    end
    # Ends the client's side: the handler returns once its sender is
    # done, and the tunnel's END_STREAM follows its last message.
    client.send_body(tunnel_id, Bytes.empty)
    result = client.response(tunnel_id, 60.seconds)
    result.has_ended?.should be_true
    list_of_numbers = DirectSendRaceSpec.list_of_message_numbers(result.body.to_slice)
    list_of_numbers.should eq (0...DirectSendRaceSpec::TUNNEL_MESSAGE_COUNT).to_a

    deadline = Time.instant + 10.seconds
    until client.ping_acknowledgment_count.get >= DirectSendRaceSpec::PING_COUNT || Time.instant > deadline
      sleep 1.millisecond
    end
    client.ping_acknowledgment_count.get.should eq DirectSendRaceSpec::PING_COUNT
    client.close
  end
end

describe Amber::HTTP2::ServeConnection do
  describe "#send_frame_directly" do
    it "delivers every tunnel message in order while other streams, WINDOW_UPDATEs and PING acknowledgments queue frames" do
      direct_sends_before = Amber::HTTP2::ServeConnection.direct_send_count
      DirectSendRaceSpec.serving(yields_on_write: false) { |port| DirectSendRaceSpec.race_and_check_every_frame(port) }
      Amber::HTTP2::ServeConnection.direct_send_count.should be > direct_sends_before
    end

    it "writes a frame queued while a direct sender held the right to write once that sender gives the right up" do
      DirectSendRaceSpec.serving_gated do |port, accepted|
        client = HTTP2TestClient.new(TCPSocket.new("127.0.0.1", port))
        # The client sends nothing after the PING (no WINDOW_UPDATE for the
        # answer), so no later frame wakes a writer.
        client.opens_windows = false
        gated_socket, connection = accepted.receive
        tunnel_id = client.send_request("CONNECT", "/answer", [{":protocol", "websocket"}], sends_body_later: true)
        DirectSendRaceSpec.wait_until { client.stream(tunnel_id).status == 200 }.should be_true
        direct_sends_before = Amber::HTTP2::ServeConnection.direct_send_count

        # The answer to this message goes out directly, and its socket
        # write waits at the gate with the right to write held.
        gated_socket.hold_next_write
        client.send_body(tunnel_id, DirectSendRaceSpec.client_message(10), ends_stream: false)
        select
        when gated_socket.write_held.receive
        when timeout(5.seconds)
          fail "the answer was never written"
        end
        # The reader queues the PING's acknowledgment and wants the writer,
        # which the direct sender holds.
        client.write_frame(H2::PingFrame.new(7_u64, ack: false))
        DirectSendRaceSpec.wait_until { connection.@is_write_pending.get }.should be_true
        gated_socket.release_held_write

        # Nothing else happens on the connection: only the direct sender's
        # release can write the acknowledgment.
        DirectSendRaceSpec.wait_until { client.ping_acknowledgment_count.get == 1 }.should be_true
        Amber::HTTP2::ServeConnection.direct_send_count.should eq direct_sends_before + 1
        DirectSendRaceSpec.wait_until { client.received_data_bytesize.get >= 38 }.should be_true
        client.close
      end
    end

    it "leaves no queued frame unwritten when frames queue while a direct sender holds the right to write" do
      direct_sends_before = Amber::HTTP2::ServeConnection.direct_send_count
      wanted_before = Amber::HTTP2::ServeConnection.pending_write_after_direct_send_count
      DirectSendRaceSpec.serving(yields_on_write: true) { |port| DirectSendRaceSpec.race_and_check_every_frame(port) }
      Amber::HTTP2::ServeConnection.direct_send_count.should be > direct_sends_before
      # Writers were wanted while a direct sender held the right: the
      # release path that must not lose them ran.
      Amber::HTTP2::ServeConnection.pending_write_after_direct_send_count.should be > wanted_before
      Log.info { "direct sends: #{Amber::HTTP2::ServeConnection.direct_send_count}, " \
                 "writers wanted at their release: #{Amber::HTTP2::ServeConnection.pending_write_after_direct_send_count}" }
    end
  end
end
