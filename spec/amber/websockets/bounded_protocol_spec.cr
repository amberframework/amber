require "../../spec_helper"

# Frames a client would send: masked, with the message split into
# continuation frames of *frame_size* bytes, and optional pings between
# the fragments.
private def client_frames(message : String, frame_size : Int32, ping_every : Int32? = nil) : Bytes
  wire = IO::Memory.new
  client = HTTP::WebSocket::Protocol.new(wire, masked: true)
  if ping_every
    message.each_char.each_slice(frame_size).with_index do |chars, index|
      opcode_text = index == 0
      final = (index + 1) * frame_size >= message.size
      header_io = IO::Memory.new
      header_io << chars.join
      client.ping("p") if index % ping_every == 0 && index > 0
      client.send(header_io.to_slice, opcode_text ? HTTP::WebSocket::Protocol::Opcode::TEXT : HTTP::WebSocket::Protocol::Opcode::CONTINUATION, flags: final ? HTTP::WebSocket::Protocol::Flags::FINAL : HTTP::WebSocket::Protocol::Flags::None)
    end
  else
    client.stream(binary: false, frame_size: frame_size) do |io|
      io << message
    end
  end
  wire.to_slice
end

# Runs a server-side session over *frames* and returns the messages it
# delivered and the bytes it wrote back.
private def serve(frames : Bytes, max_message_bytes : Int) : Tuple(Array(String), Bytes)
  reply = IO::Memory.new
  io = IO::Stapled.new(IO::Memory.new(frames), reply)
  # Match Server::Handler. Amber keeps control payloads separate from
  # the pending data message, including on Crystal 1.20.
  session = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(io, max_message_bytes.to_u32, sync_close: false))
  list_of_messages = [] of String
  session.on_message { |message| list_of_messages << message }
  session.run
  {list_of_messages, reply.to_slice}
end

private def close_code(reply : Bytes) : Int32?
  # Server frames are unmasked: an opcode byte, a length (7 bits, or 126 and
  # 2 bytes, or 127 and 8 bytes), then the payload.
  io = IO::Memory.new(reply)
  while first = io.read_byte
    length = (io.read_byte || return).to_i64 & 0x7F
    length = io.read_bytes(UInt16, IO::ByteFormat::NetworkEndian).to_i64 if length == 126
    length = io.read_bytes(UInt64, IO::ByteFormat::NetworkEndian).to_i64 if length == 127
    if first & 0x0F_u8 == 0x08_u8 && length >= 2
      return io.read_bytes(UInt16, IO::ByteFormat::NetworkEndian).to_i32
    end
    io.skip(length)
  end
  nil
end

# Records actual application delivery at the decoder's byte limit.
class BinaryBudgetChannel < Amber::WebSockets::Channel
  # Keeps the callback trace on the sender so parallel sockets stay separate.
  def handle_message(client_socket, msg) : Nil
    if client_socket.is_a?(BinaryBudgetSocket)
      client_socket.list_of_messages << msg.to_json
    end
  end
end

struct BinaryBudgetSocket < Amber::WebSockets::ClientSocket
  channel "ws_binary:*", BinaryBudgetChannel
  getter list_of_messages = [] of String

  # Two length-prefixed fields with topic ws_binary:1 occupy 48 decoded bytes.
  def self.decoder : Amber::WebSockets::Decoders::Decoder
    Amber::WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 48)
  end
end

struct SmallBinarySocket < Amber::WebSockets::ClientSocket
  channel "small_binary_room:*", UserChannel

  def self.decoder : Amber::WebSockets::Decoders::Decoder
    Amber::WebSockets::Decoders::BinaryDecoder.new(max_frame_bytes: 8)
  end
end

private def upgrade_request(path : String) : HTTP::Request
  HTTP::Request.new("GET", path, HTTP::Headers{
    "Upgrade"               => "websocket",
    "Connection"            => "Upgrade",
    "Sec-WebSocket-Version" => HTTP::WebSocket::Protocol::VERSION,
    "Host"                  => "localhost",
    "Sec-WebSocket-Key"     => "dGhlIHNhbXBsZSBub25jZQ==",
  })
end

module Amber::WebSockets
  describe BoundedProtocol do
    it "delivers a fragmented message within the cap" do
      messages, reply = serve(client_frames("x" * 10_000, 1_024), 16_384)

      messages.should eq ["x" * 10_000]
      reply.size.should eq 0
    end

    it "closes with 1009 while a fragmented message passes the cap, before assembling it" do
      frames = client_frames("x" * 20_000_000, 65_536)

      list_of_results = [] of Tuple(Array(String), Bytes)
      allocated = bytes_allocated_by do
        list_of_results << serve(frames, 65_536)
      end
      messages, reply = list_of_results.first

      messages.should be_empty
      close_code(reply).should eq 1009
      allocated.should be < 4_u64 * 1_048_576
    end

    it "keeps counting a data message across interleaved pings" do
      frames = client_frames("x" * 8_000, 1_000, ping_every: 1)
      messages, reply = serve(frames, 4_096)

      messages.should be_empty
      # Each of the first four fragments is followed by a one-byte ping.
      # The fifth fragment crosses the cap and immediately starts the close.
      reply[0, 13].should eq Bytes[0x8a, 1, 0x70, 0x8a, 1, 0x70, 0x8a, 1, 0x70, 0x8a, 1, 0x70, 0x88]
      close_code(reply).should eq 1009
    end

    context "at the boundary: one data byte remains under RFC 6455 sections 5.4 and 10.4" do
      it "accepts the last byte across a Ping and resets the cap for the next message" do
        frames = Bytes[
          0x01, 0x82, 0, 0, 0, 0, 97, 98,
          0x89, 0x81, 0, 0, 0, 0, 112,
          0x80, 0x81, 0, 0, 0, 0, 99,
          0x81, 0x83, 0, 0, 0, 0, 100, 101, 102,
        ]
        messages, reply = serve(frames, 3_u8)
        messages.should eq ["abc", "def"]
        reply.should eq Bytes[0x8a, 1, 112]
      end
    end

    context "just past the boundary: a continuation declares two bytes with one left" do
      it "closes once on the masked header before either payload byte arrives" do
        frames = Bytes[
          0x01, 0x82, 0, 0, 0, 0, 97, 98,
          0x89, 0x81, 0, 0, 0, 0, 112,
          0x80, 0x82, 0, 0, 0, 0,
        ]
        reply = IO::Memory.new
        io = IO::Stapled.new(IO::Memory.new(frames), reply)
        session = Connection.new(BoundedProtocol.new(io, 3_u8, sync_close: false))
        list_of_messages = [] of String
        session.on_message { |message| list_of_messages << message }
        session.closed?.should be_false
        session.run
        session.closed?.should be_true
        list_of_messages.should be_empty
        close_code(reply.to_slice).should eq 1009_u16
        expected = Bytes[0x8a, 1, 112, 0x88, 25, 3, 241] + "Message exceeds 3 bytes".to_slice
        reply.to_slice.should eq expected
        session.close
        reply.to_slice.should eq expected
      end
    end
  end

  describe Server::Handler do
    it "upgrades socket routes through a BoundedProtocol that closes oversized messages with 1009" do
      list_of_messages = [] of String
      handler = Server::Handler.new("/bounded-protocol-spec") do |socket, _context|
        socket.on_message { |message| list_of_messages << message }
      end
      request = HTTP::Request.new("GET", "/bounded-protocol-spec", HTTP::Headers{
        "Upgrade"               => "websocket",
        "Connection"            => "Upgrade",
        "Sec-WebSocket-Version" => HTTP::WebSocket::Protocol::VERSION,
        "Host"                  => "localhost",
        "Sec-WebSocket-Key"     => "dGhlIHNhbXBsZSBub25jZQ==",
      })
      context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
      handler.call(context)
      context.response.status.should eq HTTP::Status::SWITCHING_PROTOCOLS

      limit = Amber.settings.params.max_websocket_message_bytes
      reply = IO::Memory.new
      upgrade = context.response.upgrade_handler || raise "the handler did not upgrade"
      upgrade.call(IO::Stapled.new(IO::Memory.new(client_frames("x" * (limit + 1), 65_536)), reply))

      list_of_messages.should be_empty
      close_code(reply.to_slice).should eq 1009
    end

    it "rejects an oversized query with a 400-class error before switching protocols" do
      handler = Server::Handler.new("/bounded-query-spec") { |_socket, _context| }
      query = Array.new(1_001, "a=1").join("&")
      context = HTTP::Server::Context.new(upgrade_request("/bounded-query-spec?#{query}"), HTTP::Server::Response.new(IO::Memory.new))

      error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_params/) do
        handler.call(context)
      end
      error.status_code.should eq 400
      context.response.status.should_not eq HTTP::Status::SWITCHING_PROTOCOLS
      context.response.upgrade_handler.should be_nil
    end
  end

  describe Decoders::BinaryDecoder do
    context "at the boundary: a complete 48-byte application message" do
      it "joins and dispatches at the cap before closing on one extra topic byte" do
        wire = IO::Memory.new
        socket = HTTP::WebSocket.new(wire)
        client = BinaryBudgetSocket.new(socket, create_context(HTTP::Request.new("GET", "/")))
        Amber::WebSockets::ClientSockets.add_client_socket(client)
        begin
          decoder = BinaryBudgetSocket.decoder
          join = decoder.encode(Message.new("join", "ws_binary:1"))
          at_limit = decoder.encode(Message.new("message", "ws_binary:1"))
          over_limit = decoder.encode(Message.new("message", "ws_binary:10"))
          Base64.decode(join).size.should eq 45_u8
          Base64.decode(at_limit).size.should eq 48_u8
          Base64.decode(over_limit).size.should eq 49_u8
          client.on_text_bytes(join.to_slice)
          client.subscribed_to_topic?("ws_binary:1").should be_true
          client.list_of_messages.should be_empty
          client.on_text_bytes(at_limit.to_slice)
          wait_until { !client.list_of_messages.empty? }
          client.list_of_messages.should eq [%({"event":"message","topic":"ws_binary:1"})]
          socket.closed?.should be_false
          client.on_text_bytes(over_limit.to_slice)
          socket.closed?.should be_true
          close_code(wire.to_slice).should eq 1009_u16
          client.list_of_messages.size.should eq 1_u8
        ensure
          client.disconnect!
        end
      end
    end

    it "defaults its frame limit to the WebSocket ingress limit" do
      Decoders::BinaryDecoder.new.max_frame_bytes.should eq Amber.settings.params.max_websocket_message_bytes
    end

    context "just past the boundary: nine decoded bytes at the eight-byte cap" do
      it "keeps the wire open for a format error and sends one 1009 close for the next byte" do
        wire = IO::Memory.new
        socket = HTTP::WebSocket.new(wire)
        client = SmallBinarySocket.new(socket, create_context(HTTP::Request.new("GET", "/")))

        # Both Base64 strings occupy 12 bytes. Only the second exceeds the
        # decoded limit. The first has four bytes after its zero field count.
        client.on_text_bytes("AAAAAAAAAAA=".to_slice)
        socket.closed?.should be_false
        wire.size.should eq 0

        client.on_text_bytes("AAAAAAAAAAAA".to_slice)
        socket.closed?.should be_true
        close_code(wire.to_slice).should eq 1009_u16
        # Two header bytes, two status bytes and the 15-byte close reason.
        wire.size.should eq 19_u8
        client.on_text_bytes("AAAAAAAAAAAA".to_slice)
        wire.size.should eq 19_u8
      end
    end

    it "closes the socket with 1009 when a message exceeds a smaller decoder limit" do
      wire = IO::Memory.new
      socket = HTTP::WebSocket.new(wire)
      client_socket = SmallBinarySocket.new(socket, create_context(HTTP::Request.new("GET", "/")))
      message = Decoders::BinaryDecoder.new.encode(Message.new("message", "small_binary_room:1"))

      client_socket.on_message(message)

      socket.closed?.should be_true
      close_code(wire.to_slice).should eq 1009
    end
  end
end

module Amber::WebSockets
  describe BoundedProtocol do
    describe "its unsigned byte counts" do
      it "refuses again with 1009, and never overflows, when it is read after a refusal" do
        reply = IO::Memory.new
        frames = client_frames("w" * 12, 4)
        protocol = BoundedProtocol.new(IO::Stapled.new(IO::Memory.new(frames), reply), 9, sync_close: false)
        buffer = Bytes.new(3)
        3.times { protocol.receive(buffer) }
        2.times { expect_raises(IO::Error, "WebSocket message exceeds 9 bytes") { 4.times { protocol.receive(buffer) } } }
        close_code(reply.to_slice).should eq 1009
      end

      it "counts each control frame by itself, apart from the message around it" do
        messages, reply = serve(client_frames("w" * 8, 2, ping_every: 1), 8)
        messages.should eq ["w" * 8]
        close_code(reply).should be_nil
      end

      it "accepts two pings of exactly the limit and refuses a ping one byte longer" do
        wire = IO::Memory.new
        client = HTTP::WebSocket::Protocol.new(wire, masked: true)
        {"pppp", "pppp", "ppppp"}.each { |payload| client.ping(payload) }
        reply = IO::Memory.new
        protocol = BoundedProtocol.new(IO::Stapled.new(IO::Memory.new(wire.to_slice), reply), 4, sync_close: false)
        buffer = Bytes.new(8)
        Array.new(2) { protocol.receive(buffer).size }.should eq [4, 4]
        reply.size.should eq 0
        expect_raises(IO::Error, "WebSocket message exceeds 4 bytes") { protocol.receive(buffer) }
        close_code(reply.to_slice).should eq 1009
      end

      it "delivers a message at the largest UInt32" do
        messages, _ = serve(client_frames("w" * 300, 100), UInt32::MAX)
        messages.should eq ["w" * 300]
      end
    end
  end

  describe Decoders::BinaryDecoder do
    it "decodes a message at the largest max_frame_bytes a UInt32 holds" do
      decoder = Decoders::BinaryDecoder.new(max_frame_bytes: UInt32::MAX)
      decoder.decode(decoder.encode(Message.new("message", "room:1"))).topic.should eq "room:1"
    end
  end

  describe "BoundedProtocol at a 125-byte cap, the smallest configurable (RFC 6455 §10.4)" do
    # A masked "next" in one frame, sent after each message under test.
    next_message = Bytes[0x81, 0x84, 0, 0, 0, 0, 110, 101, 120, 116]

    context "at the boundary: an empty message and one of 125 bytes" do
      {
        {"an empty message in one frame", Bytes[0x81, 0x80, 0, 0, 0, 0], ""},
        {"an empty message in two frames", Bytes[0x01, 0x80, 0, 0, 0, 0, 0x80, 0x80, 0, 0, 0, 0], ""},
        {"125 bytes in one frame", Bytes[0x81, 0xfd, 0, 0, 0, 0] + Bytes.new(125, 0x78_u8), "x" * 125},
        {"125 bytes in frames of 124 and 1", Bytes[0x01, 0xfc, 0, 0, 0, 0] + Bytes.new(124, 0x78_u8) + Bytes[0x80, 0x81, 0, 0, 0, 0, 0x78], "x" * 125},
      }.each do |description, frames, message|
        it "delivers #{description}, then the next message" do
          messages, reply = serve(frames + next_message, 125_u8)
          messages.should eq [message, "next"]
          reply.should be_empty
        end
      end
    end

    context "just past the boundary: byte 126" do
      {
        {"126 bytes in one frame, at its 8-byte header", Bytes[0x81, 0xfe, 0, 126, 0, 0, 0, 0], Bytes.new(126, 0x78_u8)},
        {"frames of 125 and 1, at the second frame's header",
         Bytes[0x01, 0xfd, 0, 0, 0, 0] + Bytes.new(125, 0x78_u8) + Bytes[0x80, 0x81, 0, 0, 0, 0], Bytes[0x78]},
      }.each do |description, bytes_to_read, excess_payload|
        it "closes with 1009 on #{description}, and leaves the excess payload unread" do
          wire = IO::Memory.new(bytes_to_read + excess_payload + next_message)
          reply = IO::Memory.new
          session = Connection.new(BoundedProtocol.new(IO::Stapled.new(wire, reply), 125_u32, sync_close: false))
          list_of_messages = [] of String
          session.on_message { |message| list_of_messages << message }
          session.run
          # The wire's position counts the bytes the session has read.
          wire.pos.should eq bytes_to_read.size
          list_of_messages.should be_empty
          reply.to_slice.should eq Bytes[0x88, 27, 3, 241] + "Message exceeds 125 bytes".to_slice
        end
      end
    end
  end
end
