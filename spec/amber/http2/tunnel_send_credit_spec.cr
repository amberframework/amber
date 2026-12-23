require "../../spec_helper"
require "../../support/http2_test_client"

# A lone tunnel's messages sent on credit (`StreamTunnel#send_on_credit`):
# the first message leaves by the connection's direct send, which lends the
# tunnel send credit, and the next ones take the right to write with no
# lock. Every example sends through the real tunnel of a real connection;
# the credit left, read from `SocketWriteRight`, tells which way a message
# went, and the server's bytes, recorded as it writes them, tell the order
# of its frames.

private alias H2 = ::Mica::HTTP2

module TunnelSendCreditSpec
  HEAD                  = Bytes[0x82, 100]
  MESSAGE_BYTESIZE      = 102
  WHOLE_CREDIT_BYTESIZE = Amber::HTTP2::SocketWriteRight::MOST_CREDIT_BYTESIZE
  # The send windows HTTP/2 starts with.
  WINDOW_BYTESIZE = 65_535

  {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
    class_getter parallel_context : Fiber::ExecutionContext::Parallel do
      Fiber::ExecutionContext::Parallel.new("tunnel-send-credit", 4)
    end
  {% end %}

  # Hands each tunnel to the spec and reads it to its end. A GET on "/hold"
  # answers once released; any other GET answers as many bytes as its path
  # says ("/500").
  class Handler
    include HTTP::Handler

    getter tunnels = Channel(Amber::HTTP2::StreamTunnel).new(4)
    getter release = Channel(Nil).new(1)

    def call(context : HTTP::Server::Context) : Nil
      path = context.request.path
      if context.request.method == "CONNECT"
        context.response.status = :ok
        context.response.upgrade do |io|
          @tunnels.send(io.as(Amber::HTTP2::StreamTunnel))
          buffer = Bytes.new(4_096)
          begin
            while io.read(buffer) > 0
            end
          rescue IO::Error
          end
        end
      elsif path == "/hold"
        @release.receive
      else
        context.response.write(Bytes.new(path.lchop('/').to_i, 'g'.ord.to_u8))
      end
    end
  end

  # The server's socket: records what it writes, and holds its next write
  # once asked, which then goes out or fails.
  class RecordingSocket < IO
    getter write_held = Channel(Nil).new(1)
    @write_released = Channel(Bool).new(1)
    @holds_next_write = Atomic(Bool).new(false)
    # Only the holder of the right to write writes; the lock is for the spec
    # reading meanwhile.
    @lock = Mutex.new
    @written = IO::Memory.new

    def initialize(@socket : TCPSocket)
    end

    def hold_next_write : Nil
      @holds_next_write.set(true)
    end

    def release_held_write(fails : Bool = false) : Nil
      @write_released.send(fails)
    end

    # Returns the frames written so far, in order.
    def list_of_frames : Array(H2::Frame)
      list_of_frames = [] of H2::Frame
      bytes = @lock.synchronize { @written.to_slice.dup }
      H2::FrameParser.new(limits: H2::FrameLimits::CLIENT, expect_preface: false).feed(bytes) { |frame| list_of_frames << frame }
      list_of_frames
    end

    def read(slice : Bytes) : Int32
      @socket.read(slice)
    end

    def write(slice : Bytes) : Nil
      if @holds_next_write.swap(false)
        @write_held.send(nil)
        raise IO::Error.new("the held write failed") if @write_released.receive
      end
      @lock.synchronize { @written.write(slice) }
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

  # One connection with one tunnel open, whose client opens no window by
  # itself.
  class Scene
    getter client : HTTP2TestClient
    getter connection : Amber::HTTP2::ServeConnection
    getter socket : RecordingSocket
    getter handler : Handler
    getter tunnel : Amber::HTTP2::StreamTunnel
    getter tunnel_id : Int32
    getter performed : Channel(Nil)
    # What the client opened each window to.
    @window_bytesize : UInt32 = WINDOW_BYTESIZE.to_u32

    def initialize(@client, @connection, @socket, @handler, @performed)
      @tunnel_id = @client.send_request("CONNECT", "/tunnel", [{":protocol", "websocket"}], sends_body_later: true)
      @tunnel = @handler.tunnels.receive
      # The response's HEADERS have left, nobody writes, and the client's
      # SETTINGS acknowledgment, which would take lent credit back, is in.
      wait_until do
        client.stream(@tunnel_id).status == 200 && connection.@core.@list_of_unacknowledged_settings.empty? &&
          !connection.@write_right.held?
      end
    end

    # Waits for the block to return true, failing the spec after *limit*.
    def wait_until(limit : Time::Span = 10.seconds, file = __FILE__, line = __LINE__, & : -> Bool) : Nil
      deadline = Time.instant + limit
      until yield
        fail "waited #{limit}", file, line if Time.instant > deadline
        sleep 1.millisecond
      end
    end

    # Sends one message of `MESSAGE_BYTESIZE` bytes filled with *letter*.
    def send_message(letter : Char = 'm') : Nil
      @tunnel.write_message(HEAD, Bytes.new(100, letter.ord.to_u8))
    end

    # Frames messages as the relay's WebSockets do, on the tunnel.
    def protocol : Amber::WebSockets::BoundedProtocol
      Amber::WebSockets::BoundedProtocol.new(@tunnel, 1_048_576, sync_close: false)
    end

    # The payloads of the WebSocket messages the client received, in order.
    def list_of_messages_received : Array(Bytes)
      received = IO::Memory.new(@client.stream(@tunnel_id).body.to_slice)
      protocol = HTTP::WebSocket::Protocol.new(received, masked: true)
      buffer = Bytes.new(65_536)
      list_of_messages = [] of Bytes
      message = IO::Memory.new
      while received.pos < received.size
        info = protocol.receive(buffer)
        message.write(buffer[0, info.size])
        next unless info.final
        list_of_messages << message.to_slice.dup
        message.clear
      end
      list_of_messages
    end

    # Sends one message directly, which lends the tunnel the whole credit.
    def lend_credit : Nil
      wait_until { !@connection.@write_right.held? }
      send_message
      credit.should eq WHOLE_CREDIT_BYTESIZE
    end

    # Runs the block's send in a fiber of its own and waits until its socket
    # write, sent on credit, is held; the channel gets what it raised, or
    # nil.
    def hold_message_on_credit(letter : Char = 'h') : Channel(Exception?)
      credit_before = credit
      finished = Channel(Exception?).new(1)
      @socket.hold_next_write
      spawn(name: "tunnel send credit sender") do
        send_message(letter)
        finished.send(nil)
      rescue error
        finished.send(error)
      end
      @socket.write_held.receive
      credit.should eq credit_before - MESSAGE_BYTESIZE
      finished
    end

    # The credit lent to the tunnel and not used.
    def credit : Int32
      ((@connection.@write_right.@state.get & UInt32::MAX) >> 2).to_i32
    end

    # The core's send windows, the tunnel's (nil once its stream closed) and
    # the connection's.
    def send_windows : {Int64?, Int64}
      @connection.@lock.synchronize { {@connection.@core.stream_send_window(@tunnel_id), @connection.@core.connection_send_window} }
    end

    # Opens both windows by *increment* more bytes and waits until they are.
    def open_windows(increment : UInt32) : Nil
      @window_bytesize += increment
      @client.send_window_update(0, increment.to_i32)
      @client.send_window_update(@tunnel_id, increment.to_i32)
      wait_until { send_windows == {@window_bytesize, @window_bytesize} }
    end

    # Checks that the ended stream refuses a message: its tunnel says so once
    # the handler has closed it, and until then the connection does.
    def expect_message_refused(file = __FILE__, line = __LINE__) : Nil
      expect_raises(IO::Error, /\A(Closed stream|HTTP\/2 stream #{@tunnel_id} is closed)\z/, file: file, line: line) { send_message }
    end

    # Checks that no credit is lent and both windows are exactly what the
    # client opened less *sent_bytesize*.
    def expect_exact_windows(sent_bytesize : UInt32, file = __FILE__, line = __LINE__) : Nil
      credit.should eq(0), file: file, line: line
      left = @window_bytesize - sent_bytesize
      send_windows.should eq({left, left}), file: file, line: line
    end

    # The letters among *letters* the client received on the tunnel, in
    # order, each run of one letter once.
    def order_received(letters : String) : String
      @client.stream(@tunnel_id).body.to_slice.select { |byte| letters.to_slice.includes?(byte) }.join(&.unsafe_chr).squeeze
    end

    # What the server's frames were, in order, from the first DATA frame on.
    def list_of_frame_names : Array(String)
      @socket.list_of_frames.map { |frame| name_of(frame) }.skip_while { |name| !name.starts_with?("DATA") }
    end

    private def name_of(frame : H2::Frame) : String
      case frame
      when H2::DataFrame     then "DATA #{frame.data.size}#{" END_STREAM" if frame.end_stream?}"
      when H2::SettingsFrame then frame.ack? ? "SETTINGS ack" : "SETTINGS"
      when H2::PingFrame     then frame.ack? ? "PING ack" : "PING"
      else                        frame.type.to_s
      end
    end
  end

  # Returns *bytesize* bytes that tell their place in the message.
  def self.payload(bytesize : UInt32) : Bytes
    Bytes.new(bytesize.to_i32) { |index| (index % 251).to_u8 }
  end

  # Returns the header of a plain DATA frame.
  def self.data_frame_header(stream_id : Int32, bytesize : UInt32) : Bytes
    header = Bytes.new(H2::FRAME_HEADER_SIZE)
    IO::ByteFormat::BigEndian.encode(bytesize << 8, header[0, 4])
    IO::ByteFormat::BigEndian.encode(stream_id, header[5, 4])
    header
  end

  # Serves one connection on a loopback port and yields its `Scene`.
  def self.serving(&) : Nil
    listener = TCPServer.new("127.0.0.1", 0)
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    handler = Handler.new
    client_socket = TCPSocket.new("127.0.0.1", listener.local_address.port)
    socket = RecordingSocket.new(listener.accept)
    # A long inline serve limit keeps the watchdog out of the examples.
    connection = Amber::HTTP2::ServeConnection.new(socket, handler, policy, inline_serve_limit: 1.hour)
    performed = Channel(Nil).new(1)
    spawn(name: "tunnel send credit connection") do
      connection.perform
      performed.send(nil)
    end
    client = HTTP2TestClient.new(client_socket)
    client.opens_windows = false
    begin
      yield Scene.new(client, connection, socket, handler, performed)
    ensure
      client.close
      listener.close
    end
  end
end

private def settings(id : H2::SettingId, value : Int32) : H2::SettingsFrame
  H2::SettingsFrame.new([H2::Setting.new(id, value.to_u32)])
end

describe Amber::HTTP2::StreamTunnel do
  describe "#write_message" do
    it "sends the messages after a direct one without the connection's lock" do
      TunnelSendCreditSpec.serving do |scene|
        scene.credit.should eq 0
        scene.lend_credit
        scene.connection.@lock.synchronize do
          # The lock is not reentrant: a take of it here would raise.
          scene.send_message('1')
          scene.tunnel.write_message(Bytes[0x82, 0], Bytes.empty)
          scene.tunnel.write_message(Bytes.new(14, '2'.ord.to_u8), Bytes.new(1_000, '3'.ord.to_u8))
        end
        sent_bytesize = 2 * TunnelSendCreditSpec::MESSAGE_BYTESIZE + 2 + 1_014
        scene.credit.should eq TunnelSendCreditSpec::WHOLE_CREDIT_BYTESIZE - (sent_bytesize - TunnelSendCreditSpec::MESSAGE_BYTESIZE)
        scene.wait_until { scene.client.received_data_bytesize.get == sent_bytesize }
        body = scene.client.stream(scene.tunnel_id).body.to_slice
        String.new(body[104, 100]).should eq "1" * 100
        body[204, 2].should eq Bytes[0x82, 0]
        String.new(body[206, 1_014]).should eq "2" * 14 + "3" * 1_000
        scene.list_of_frame_names.should eq ["DATA 102", "DATA 102", "DATA 2", "DATA 1014"]
      end
    end

    it "sends a message with a longer head than it takes through the connection" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        scene.tunnel.write_message(Bytes.new(15, '1'.ord.to_u8), Bytes.new(100, '2'.ord.to_u8))
        scene.wait_until { scene.client.received_data_bytesize.get == 102 + 115 }
        scene.order_received("12").should eq "12"
      end
    end

    it "keeps the credit while the client's messages arrive one by one, and writes the WINDOW_UPDATE they bring" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        count_before = scene.client.count_of_window_updates_received.get
        # The 33rd message passes half the stream's window; nothing follows it.
        (1..33).each do |count|
          scene.client.send_body(scene.tunnel_id, Bytes.new(1_000), ends_stream: false)
          scene.wait_until { scene.connection.@core.@streams[scene.tunnel_id].received_content_bytes == count * 1_000 }
        end
        scene.credit.should eq TunnelSendCreditSpec::WHOLE_CREDIT_BYTESIZE
        # Written at once, not when the watchdog next looks (seconds later).
        scene.wait_until(1.second) { scene.client.count_of_window_updates_received.get > count_before }
      end
    end

    context "at the boundary: each length of a WebSocket header, up to the whole credit" do
      # Payload bytes and the header RFC 6455 section 5.2 gives them; the
      # last fills the credit (and one DATA frame) exactly.
      { {0_u32, 2}, {1_u32, 2}, {125_u32, 2}, {126_u32, 4}, {16_380_u32, 4} }.each do |payload_bytesize, head_bytesize|
        it "sends #{payload_bytesize} bytes on the credit, in one DATA frame" do
          TunnelSendCreditSpec.serving do |scene|
            scene.lend_credit
            payload = TunnelSendCreditSpec.payload(payload_bytesize)
            scene.protocol.send(payload)
            sent_bytesize = head_bytesize + payload_bytesize
            scene.credit.should eq TunnelSendCreditSpec::WHOLE_CREDIT_BYTESIZE - sent_bytesize
            scene.wait_until { scene.client.received_data_bytesize.get == 102 + sent_bytesize }
            scene.list_of_frame_names.should eq ["DATA 102", "DATA #{sent_bytesize}"]
            scene.list_of_messages_received.last.should eq payload
          end
        end
      end
    end

    context "just past the boundary: one byte over the credit, and the longer WebSocket headers" do
      it "refuses an empty message once the tunnel has closed" do
        TunnelSendCreditSpec.serving do |scene|
          scene.lend_credit
          scene.tunnel.close
          expect_raises(IO::Error, "Closed stream") { scene.protocol.send(Bytes.empty) }
          scene.expect_exact_windows(102)
        end
      end

      { {16_381_u32, 4}, {65_535_u32, 4}, {65_536_u32, 10} }.each do |payload_bytesize, head_bytesize|
        it "sends #{payload_bytesize} bytes through the connection's queue, in full DATA frames" do
          TunnelSendCreditSpec.serving do |scene|
            scene.open_windows(1_000_000)
            scene.lend_credit
            payload = TunnelSendCreditSpec.payload(payload_bytesize)
            scene.protocol.send(payload)
            sent_bytesize = head_bytesize + payload_bytesize
            scene.expect_exact_windows(102_u32 + sent_bytesize)
            scene.wait_until { scene.client.received_data_bytesize.get == 102 + sent_bytesize }
            full_frame_count, rest = sent_bytesize.divmod(TunnelSendCreditSpec::WHOLE_CREDIT_BYTESIZE)
            scene.list_of_frame_names.should eq ["DATA 102"] + ["DATA 16384"] * full_frame_count + ["DATA #{rest}"]
            scene.list_of_messages_received.last.should eq payload
            # The next message is sent directly, and lends credit again.
            scene.lend_credit
          end
        end
      end
    end

    it "sends an empty message directly once the credit is spent to its last byte, which lends it again" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        scene.protocol.send(Bytes.new(16_380))
        scene.credit.should eq 0
        scene.protocol.send(Bytes.empty)
        scene.credit.should eq TunnelSendCreditSpec::WHOLE_CREDIT_BYTESIZE
        scene.wait_until { scene.client.received_data_bytesize.get == 102 + 16_384 + 2 }
        scene.list_of_messages_received.map(&.size).should eq [100, 16_380, 0]
      end
    end

    it "lends no more than the client's window when that is smaller than the most credit" do
      TunnelSendCreditSpec.serving do |scene|
        scene.client.write_frame(settings(:initial_window_size, 102 + 300))
        scene.wait_until { scene.connection.@core.peer_initial_window_size == 402 && !scene.connection.@write_right.held? }
        scene.send_message
        scene.credit.should eq 300
        # The window's last byte, on the credit.
        scene.protocol.send(Bytes.new(296))
        scene.credit.should eq 0
        scene.wait_until { scene.client.received_data_bytesize.get == 402 }
        scene.send_windows.should eq({0_i64, TunnelSendCreditSpec::WINDOW_BYTESIZE - 402_i64})
      end
    end

    it "gives the credit back when two of the client's messages arrive in one read" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        data_frame = IO::Memory.new
        data_frame.write(TunnelSendCreditSpec.data_frame_header(scene.tunnel_id, 100))
        data_frame.write(Bytes.new(100))
        data_frame.write(data_frame.to_slice.dup)
        scene.client.write_bytes(data_frame.to_slice)
        scene.wait_until { scene.connection.@core.@streams[scene.tunnel_id].received_content_bytes == 200 }
        scene.wait_until { scene.credit == 0 }
        scene.expect_exact_windows(102)
        scene.lend_credit
      end
    end

    it "gives the credit back at the client's GOAWAY, and lends none after it" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        scene.client.send_goaway
        scene.wait_until { scene.connection.@lock.synchronize { scene.connection.@is_draining } }
        scene.expect_exact_windows(102)
        2.times { scene.send_message }
        scene.expect_exact_windows(306)
        scene.wait_until { scene.client.received_data_bytesize.get == 306 }
      end
    end

    it "uses the client's windows to the last byte, and not past it" do
      TunnelSendCreditSpec.serving do |scene|
        message_count, rest = TunnelSendCreditSpec::WINDOW_BYTESIZE.divmod(TunnelSendCreditSpec::MESSAGE_BYTESIZE)
        message_count.times { scene.send_message }
        scene.tunnel.write_message(TunnelSendCreditSpec::HEAD, Bytes.new(rest - 2))
        scene.expect_exact_windows(TunnelSendCreditSpec::WINDOW_BYTESIZE.to_u32)
        finished = Channel(Nil).new(1)
        spawn { scene.send_message('z'); finished.send(nil) }
        scene.wait_until { !scene.connection.@list_of_streams_waiting_for_window.empty? }
        scene.wait_until { scene.client.received_data_bytesize.get >= TunnelSendCreditSpec::WINDOW_BYTESIZE }
        scene.list_of_frame_names.sum(&.split[1].to_i).should eq TunnelSendCreditSpec::WINDOW_BYTESIZE
        scene.client.send_window_update(0, 500)
        scene.client.send_window_update(scene.tunnel_id, 500)
        finished.receive
        scene.wait_until { scene.client.received_data_bytesize.get == TunnelSendCreditSpec::WINDOW_BYTESIZE + 102 }
      end
    end

    it "sends a message past the credit through the connection, in order, with exact windows" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        scene.send_message('1')
        # Past one frame: buffered and queued, in two DATA frames.
        scene.tunnel.write_message(TunnelSendCreditSpec::HEAD, Bytes.new(20_000, '2'.ord.to_u8))
        scene.expect_exact_windows(204_u32 + 20_002)
        scene.wait_until { scene.client.received_data_bytesize.get == 204 + 20_002 }
        scene.lend_credit
        scene.send_message('3')
        scene.wait_until { scene.client.received_data_bytesize.get == 408 + 20_002 }
        scene.order_received("m123").should eq "m12m3"
      end
    end

    it "sends a message after the bytes its fiber buffered first" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        scene.tunnel.write("AB".to_slice)
        scene.tunnel.write_message("CD".to_slice, "EF".to_slice)
        scene.wait_until { scene.client.received_data_bytesize.get == 108 }
        scene.client.stream(scene.tunnel_id).body.to_s.should end_with "ABCDEF"
      end
    end

    it "keeps other fibers' messages out of one that waits for window halfway" do
      TunnelSendCreditSpec.serving do |scene|
        scene.client.write_frame(settings(:initial_window_size, 5_000))
        scene.wait_until { scene.connection.@core.peer_initial_window_size == 5_000 && !scene.connection.@write_right.held? }
        scene.send_message
        scene.credit.should eq 4_898
        finished = Channel(Nil).new(2)
        spawn { scene.tunnel.write_message("<".to_slice, ("L" * 8_000 + ">").to_slice); finished.send(nil) }
        scene.wait_until { !scene.connection.@list_of_streams_waiting_for_window.empty? }
        spawn { scene.send_message('s'); finished.send(nil) }
        sleep 20.milliseconds
        scene.credit.should eq 0
        scene.client.send_window_update(scene.tunnel_id, 20_000)
        2.times { finished.receive }
        scene.wait_until { scene.client.received_data_bytesize.get == 102 + 8_002 + 102 }
        scene.client.stream(scene.tunnel_id).body.to_s.should contain "<#{"L" * 8_000}>"
      end
    end

    it "gives the credit back when another stream opens, and sends through the queue while it is open" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        scene.send_message
        get_id = scene.client.send_request("GET", "/hold")
        scene.wait_until { scene.connection.@streams.size == 2 }
        scene.expect_exact_windows(204)
        scene.send_message
        scene.expect_exact_windows(306)
        scene.handler.release.send(nil)
        scene.client.response(get_id).status.should eq 200
      end
    end

    it "leaves another stream's response the whole connection window" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        rest = TunnelSendCreditSpec::WINDOW_BYTESIZE - 102
        get_id = scene.client.send_request("GET", "/#{rest}")
        scene.client.response(get_id).body.size.should eq rest
        scene.wait_until { scene.send_windows[1] == 0 }
      end
    end

    it "gives the credit back at a SETTINGS_INITIAL_WINDOW_SIZE change, before the acknowledgment" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        finished = scene.hold_message_on_credit
        scene.client.write_frame(settings(:initial_window_size, 50))
        # The acknowledgment is queued and waits for the held sender.
        scene.wait_until { scene.connection.@write_right.writer_asked? }
        scene.credit.should eq 0
        scene.send_windows.should eq({50_i64 - 204, TunnelSendCreditSpec::WINDOW_BYTESIZE - 204_i64})
        scene.socket.release_held_write
        finished.receive.should be_nil
        scene.wait_until { scene.list_of_frame_names.includes?("SETTINGS ack") }
        # The client's new window is spent: the next message waits for it.
        spawn { scene.send_message rescue nil }
        scene.wait_until { !scene.connection.@list_of_streams_waiting_for_window.empty? }
        scene.list_of_frame_names.should eq ["DATA 102", "DATA 102", "SETTINGS ack"]
      end
    end

    it "gives the credit back at a SETTINGS_MAX_FRAME_SIZE change and at a WINDOW_UPDATE" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        scene.client.write_frame(settings(:max_frame_size, 20_000))
        scene.wait_until { scene.list_of_frame_names.includes?("SETTINGS ack") && !scene.connection.@write_right.held? }
        scene.expect_exact_windows(102)
        scene.lend_credit
        # 2^31-1 exactly, which the lent credit would hide an overflow of.
        scene.client.send_window_update(scene.tunnel_id, Int32::MAX - TunnelSendCreditSpec::WINDOW_BYTESIZE + 204)
        scene.wait_until { scene.send_windows[0] == Int32::MAX }
        scene.credit.should eq 0
        scene.lend_credit
        scene.client.send_window_update(scene.tunnel_id, 103)
        scene.client.response(scene.tunnel_id).reset_code.should eq H2::ErrorCode::FlowControlError.value
      end
    end

    it "gives the credit back when the tunnel closes, whose END_STREAM follows the message being sent" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        finished = scene.hold_message_on_credit
        scene.tunnel.close
        scene.expect_exact_windows(204)
        expect_raises(IO::Error, "Closed stream") { scene.send_message }
        scene.socket.release_held_write
        finished.receive.should be_nil
        scene.wait_until { scene.client.stream(scene.tunnel_id).has_ended? }
        scene.list_of_frame_names.should eq ["DATA 102", "DATA 102", "DATA 0 END_STREAM"]
      end
    end

    it "gives the credit back when the client resets the stream" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        scene.client.send_reset(scene.tunnel_id)
        scene.wait_until { scene.connection.@streams.empty? }
        scene.credit.should eq 0
        scene.send_windows.should eq({nil, TunnelSendCreditSpec::WINDOW_BYTESIZE - 102_i64})
        scene.expect_message_refused
      end
    end

    it "sends no DATA after the server's RST_STREAM" do
      TunnelSendCreditSpec.serving do |scene|
        # A second stream moved reading to a reader fiber, so the reset
        # most often leaves the connection open, with no GOAWAY.
        scene.client.response(scene.client.send_request("GET", "/1")).status.should eq 200
        scene.wait_until { scene.connection.@streams.size == 1 && !scene.connection.@write_right.held? }
        scene.lend_credit
        finished = scene.hold_message_on_credit
        scene.tunnel.@stream.reset_with_internal_error
        scene.credit.should eq 0
        scene.send_windows[1].should eq TunnelSendCreditSpec::WINDOW_BYTESIZE - 205
        scene.expect_message_refused
        scene.socket.release_held_write
        finished.receive.should be_nil
        scene.wait_until { scene.list_of_frame_names.includes?("RstStream") }
        (scene.list_of_frame_names - ["Goaway"]).last(3).should eq ["DATA 102", "DATA 102", "RstStream"]
      end
    end

    it "gives the credit back when a drain starts, and lends none while it lasts" do
      TunnelSendCreditSpec.serving do |scene|
        scene.client.answers_pings = false
        scene.lend_credit
        scene.connection.start_drain
        scene.expect_exact_windows(102)
        scene.wait_until { scene.client.list_of_unanswered_pings.size == 1 && !scene.connection.@write_right.held? }
        2.times { scene.send_message }
        scene.expect_exact_windows(306)
        scene.wait_until { scene.client.received_data_bytesize.get == 306 }
      end
    end

    it "gives the credit back when the connection closes, and sends no DATA after the GOAWAY" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        finished = scene.hold_message_on_credit
        scene.connection.abort
        scene.credit.should eq 0
        scene.expect_message_refused
        scene.socket.release_held_write
        finished.receive.should be_nil
        scene.performed.receive
        scene.list_of_frame_names.should eq ["DATA 102", "DATA 102", "RstStream", "Goaway"]
      end
    end

    it "gives the credit back when the client closes its socket" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        scene.client.close
        scene.performed.receive
        scene.credit.should eq 0
        scene.expect_message_refused
      end
    end

    it "closes the connection and raises when the write fails" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        finished = scene.hold_message_on_credit
        scene.socket.release_held_write(fails: true)
        error = finished.receive
        error.should be_a(IO::Error)
        error.try(&.message).should eq "the held write failed"
        scene.credit.should eq 0
        scene.connection.@write_right.held?.should be_false
        scene.expect_message_refused
        scene.performed.receive
        scene.list_of_frame_names.should eq ["DATA 102"]
      end
    end

    it "queues a message while another fiber's write on credit is blocked, without waiting for it" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        finished = scene.hold_message_on_credit('1')
        # Returns though the socket takes nothing.
        scene.send_message('2')
        scene.send_message('3')
        scene.socket.release_held_write
        finished.receive.should be_nil
        scene.wait_until { scene.client.received_data_bytesize.get == 408 }
        scene.order_received("123").should eq "123"
      end
    end

    it "writes a frame queued while a write on credit held the right" do
      TunnelSendCreditSpec.serving do |scene|
        scene.lend_credit
        finished = scene.hold_message_on_credit
        scene.client.write_frame(H2::PingFrame.new(7_u64, ack: false))
        scene.wait_until { scene.connection.@write_right.writer_asked? }
        scene.socket.release_held_write
        finished.receive.should be_nil
        scene.wait_until { scene.client.ping_acknowledgment_count.get == 1 }
        scene.list_of_frame_names.should eq ["DATA 102", "DATA 102", "PING ack"]
      end
    end

    it "keeps the socket's write timeout" do
      listener = TCPServer.new("127.0.0.1", 0)
      client_socket = TCPSocket.new("127.0.0.1", listener.local_address.port)
      server_socket = listener.accept
      server_socket.write_timeout = 100.milliseconds
      write_right = Amber::HTTP2::SocketWriteRight.new(server_socket)
      # A client that takes nothing: the kernel's buffers fill.
      expect_raises(IO::TimeoutError, "Write timed out") do
        100_000.times { write_right.write(Bytes.new(9), Bytes.new(16_384)) }
      end
      client_socket.close
      server_socket.close
      listener.close
    end

    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      it "keeps each sender's order and every window exact while the client's frames take the credit back, on four threads" do
        in_parallel do
          TunnelSendCreditSpec.serving do |scene|
            sender_count = 3
            message_count = 4_000
            finished = Channel(Exception?).new(sender_count)
            sender_count.times do |sender|
              spawn(name: "tunnel send credit sender") do
                message_count.times do |index|
                  payload = Bytes.new(index % 97 == 0 ? 17_000 : 8 + index % 50, 0_u8)
                  IO::ByteFormat::BigEndian.encode(sender.to_u32, payload[0, 4])
                  IO::ByteFormat::BigEndian.encode(index.to_u32, payload[4, 4])
                  head = Bytes.new(4)
                  IO::ByteFormat::BigEndian.encode(payload.size.to_u32, head)
                  scene.tunnel.write_message(head, payload)
                end
                finished.send(nil)
              rescue error
                finished.send(error)
              end
            end
            # A little more window each round, with GETs, PINGs and SETTINGS
            # between. However fast the rounds go, the PINGs and SETTINGS
            # stay under the 1,000 control frames in 10 s past which the
            # server ends a connection (`Mica::HTTP2::ConnectionLimits`).
            most_control_frames = 600
            count_of_control_frames = 0
            count_of_pings = 0
            stream_credit = 0_i64
            connection_credit = 0_i64
            count_of_finished = 0
            list_of_get_ids = [] of Int32
            round = 0
            while count_of_finished < sender_count
              round += 1
              increment = 200 + round % 3_000
              scene.client.send_window_update(scene.tunnel_id, increment)
              scene.client.send_window_update(0, increment + 1)
              stream_credit += increment
              connection_credit += increment + 1
              if round % 3 == 0 && count_of_control_frames < most_control_frames
                scene.client.write_frame(H2::PingFrame.new(round.to_u64, ack: false))
                count_of_control_frames += 1
                count_of_pings += 1
              end
              if round % 7 == 0 && count_of_control_frames < most_control_frames
                scene.client.write_frame(settings(:initial_window_size, round % 2 == 0 ? 65_535 : 30_000))
                count_of_control_frames += 1
              end
              if round % 50 == 0 && list_of_get_ids.size < 40
                list_of_get_ids << scene.client.send_request("GET", "/10")
              end
              select
              when error = finished.receive
                raise error if error
                count_of_finished += 1
              when timeout(50.microseconds)
              end
            end
            scene.client.write_frame(settings(:initial_window_size, 65_535))
            list_of_get_ids.each { |get_id| scene.client.response(get_id, 30.seconds).body.size.should eq 10 }
            scene.tunnel.close
            result = scene.client.response(scene.tunnel_id, 30.seconds)
            result.has_ended?.should be_true

            next_index_by_sender = Array.new(sender_count, 0)
            body = result.body.to_slice
            offset = 0
            while offset < body.size
              bytesize = IO::ByteFormat::BigEndian.decode(UInt32, body + offset).to_i
              sender = IO::ByteFormat::BigEndian.decode(UInt32, body + offset + 4).to_i
              IO::ByteFormat::BigEndian.decode(UInt32, body + offset + 8).should eq next_index_by_sender[sender]
              next_index_by_sender[sender] += 1
              offset += 4 + bytesize
            end
            next_index_by_sender.should eq Array.new(sender_count, message_count)
            # A PING's answer: the server has handled every frame before it.
            count_of_answers = count_of_pings + 1
            scene.client.write_frame(H2::PingFrame.new(0_u64, ack: false))
            scene.wait_until { scene.client.ping_acknowledgment_count.get == count_of_answers }
            stream_window, connection_window = scene.send_windows
            connection_window.should eq 65_535 + connection_credit - body.size - 10 * list_of_get_ids.size
            stream_window.should eq 65_535 + stream_credit - body.size
          end
        end
      end

      it "sends no DATA after the stream's END_STREAM or RST_STREAM, on four threads" do
        in_parallel do
          60.times do |round|
            TunnelSendCreditSpec.serving do |scene|
              scene.lend_credit
              finished = Channel(Nil).new(2)
              2.times do
                spawn(name: "tunnel send credit sender") do
                  300.times { scene.send_message }
                rescue IO::Error
                  # The stream ended.
                ensure
                  finished.send(nil)
                end
              end
              Fiber.yield
              (round * 500).times { Intrinsics.pause }
              round.even? ? scene.tunnel.close : scene.tunnel.@stream.reset_with_internal_error
              2.times { finished.receive }
              ending = round.even? ? "END_STREAM" : "RstStream"
              scene.wait_until { scene.list_of_frame_names.any?(&.ends_with?(ending)) }
              list_of_names = scene.list_of_frame_names
              list_of_names.rindex!(&.starts_with?("DATA")).should be <= list_of_names.index!(&.ends_with?(ending))
            end
          end
        end
      end
    {% end %}
  end
end

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  # Runs the block, and the fibers it starts, on four threads, and raises
  # what it raised.
  private def in_parallel(&block : ->) : Nil
    finished = Channel(Exception?).new(1)
    TunnelSendCreditSpec.parallel_context.spawn(name: "tunnel send credit parallel") do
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
