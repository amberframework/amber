require "../../spec_helper"

private alias FrameOpcode = HTTP::WebSocket::Protocol::Opcode
private alias FrameFlags = HTTP::WebSocket::Protocol::Flags

# Sends real masked frames to Amber's server-side connection.
private def receive_wire_frames(frames : Bytes) : Tuple(Array(String), Bytes)
  reply = IO::Memory.new
  wire = IO::Stapled.new(IO::Memory.new(frames), reply)
  connection = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(wire, 65_536, sync_close: false))
  list_of_messages = [] of String
  connection.on_text_bytes { |bytes| list_of_messages << String.new(bytes) }
  connection.run
  {list_of_messages, reply.to_slice}
end

private def expect_frame_failure(frames : Bytes, code : UInt16) : Nil
  messages, reply = receive_wire_frames(frames)
  messages.should be_empty
  reply[0].should eq 0x88
  IO::ByteFormat::NetworkEndian.decode(UInt16, reply + 2).should eq code
end

describe Amber::WebSockets::Connection do
  describe "#close" do
    it "commits a public close only once" do
      wire = IO::Memory.new
      socket = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(wire, 125_u8, sync_close: false))
      socket.closed?.should be_false
      socket.close
      socket.closed?.should be_true
      socket.close
      wire.to_slice.should eq Bytes[0x88, 0]
    end

    context "at the boundary: a peer closes with a 125-byte payload" do
      {1000_u16, 4999_u16}.each do |code|
        it "normalizes the integer #{code} to a two-byte wire code" do
          wire = IO::Memory.new
          connection = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(wire, 125_u8, sync_close: false))
          connection.close(code)
          connection.closed?.should be_true
          wire.size.should eq 4_u8
          IO::ByteFormat::NetworkEndian.decode(UInt16, wire.to_slice + 2).should eq code
        end
      end

      it "accepts a numeric close code at the same reason limit" do
        wire = IO::Memory.new
        connection = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(wire, 125_u8, sync_close: false))
        connection.close(1000_u16, "x" * 123)
        connection.closed?.should be_true
        wire.to_slice[0, 4].should eq Bytes[0x88, 125, 3, 232]
        wire.size.should eq 127_u8
      end

      it "delivers all 123 reason bytes once and sends a single answer" do
        incoming = IO::Memory.new
        reason = "x" * 121 + "é"
        HTTP::WebSocket::Protocol.new(incoming, masked: true, sync_close: false).close(HTTP::WebSocket::CloseCode::NormalClosure, reason)
        incoming.rewind
        reply = IO::Memory.new
        connection = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(IO::Stapled.new(incoming, reply), 125_u8, sync_close: false))
        closes = [] of String
        connection.on_close { |code, text| closes << "#{code.value} #{text}" }
        connection.closed?.should be_false
        closes.should be_empty
        connection.run
        closes.should eq ["1000 #{reason}"]
        connection.closed?.should be_true
        reply.to_slice.should eq Bytes[0x88, 0]
      end
    end

    context "just past the boundary: the close reason occupies 124 bytes" do
      {HTTP::WebSocket::CloseCode::NoStatusReceived, HTTP::WebSocket::CloseCode::AbnormalClosure, HTTP::WebSocket::CloseCode::TLSHandshake}.each do |reserved|
        it "refuses the reserved enum #{reserved} before the wire changes" do
          wire = IO::Memory.new
          connection = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(wire, 125_u8, sync_close: false))
          failure = expect_raises(ArgumentError) { connection.close(reserved) }
          failure.message.should eq "Invalid WebSocket close code #{reserved.value}"
          connection.closed?.should be_false
          wire.closed?.should be_false
          wire.to_slice.should be_empty
          connection.close(HTTP::WebSocket::CloseCode::NormalClosure)
          wire.to_slice.should eq Bytes[0x88, 2, 3, 232]
          connection.closed?.should be_true
        end
      end

      {-1, 999_u16, 1005_u16, 5000_u16, 65_536_u32, UInt64::MAX}.each do |invalid|
        it "rejects numeric code #{invalid} before consuming the close" do
          wire = IO::Memory.new
          connection = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(wire, 125_u8, sync_close: false))
          error = expect_raises(ArgumentError) { connection.close(invalid) }
          error.message.should eq "Invalid WebSocket close code #{invalid}"
          wire.to_slice.should be_empty
          connection.closed?.should be_false
          connection.close(1000)
          wire.to_slice.should eq Bytes[0x88, 2, 3, 232]
          connection.closed?.should be_true
        end
      end

      it "keeps the public socket open for a valid retry" do
        wire = IO::Memory.new
        connection = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(wire, 125_u8, sync_close: false))
        connection.closed?.should be_false
        error = expect_raises(ArgumentError) do
          connection.close(HTTP::WebSocket::CloseCode::NormalClosure, "x" * 122 + "é")
        end
        error.message.should eq "WebSocket control frames must be final and at most 125 bytes"
        connection.closed?.should be_false
        wire.closed?.should be_false
        wire.to_slice.should be_empty
        reason = "x" * 121 + "é"
        connection.close(HTTP::WebSocket::CloseCode::NormalClosure, reason)
        connection.closed?.should be_true
        wire.to_slice[0, 4].should eq Bytes[0x88, 125, 3, 232]
        (wire.to_slice + 4).should eq reason.to_slice
      end
    end
  end
end

describe "RFC 6455 sections 5.2, 5.4 and 8.1" do
  context "at the boundary: fragments carry one complete message" do
    it "clears the fragment state before a new binary message and another text message" do
      wire = IO::Memory.new
      peer = HTTP::WebSocket::Protocol.new(wire, masked: true, sync_close: false)
      peer.send("left".to_slice, FrameOpcode::TEXT, FrameFlags::None)
      peer.send("right".to_slice, FrameOpcode::CONTINUATION)
      peer.send(Bytes[0xff, 0x00], FrameOpcode::BINARY)
      peer.send("next")
      wire.rewind
      reply = IO::Memory.new
      connection = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(IO::Stapled.new(wire, reply), 125_u8, sync_close: false))
      events = [] of String
      connection.on_text_bytes { |bytes| events << String.new(bytes) }
      connection.on_binary do |bytes|
        bytes.should eq Bytes[0xff, 0x00]
        events << "binary"
      end
      events.should be_empty
      connection.run
      events.should eq ["leftright", "binary", "next"]
      reply.to_slice.should be_empty
    end

    it "joins a split UTF-8 character around a ping" do
      frames = Bytes[0x01, 0x81, 0, 0, 0, 0, 0xc3, 0x89, 0x80, 0, 0, 0, 0, 0x80, 0x81, 0, 0, 0, 0, 0xa9]
      messages, reply = receive_wire_frames(frames)
      messages.should eq ["é"]
      reply.should eq Bytes[0x8a, 0]
    end

    it "reads an entire 64-bit-length frame across the 4 KiB read buffer" do
      wire = IO::Memory.new
      text = "x" * 65_536
      HTTP::WebSocket::Protocol.new(wire, masked: true).send(text)
      messages, reply = receive_wire_frames(wire.to_slice)
      messages.should eq [text]
      reply.should be_empty
    end

    it "applies the message limit to the largest 63-bit length before reading data" do
      expect_frame_failure(Bytes[0x82, 0xff, 0x7f, 255, 255, 255, 255, 255, 255, 255, 0, 0, 0, 0], 1009_u16)
    end
  end

  context "just past the boundary: invalid frame or fragment order" do
    it "rejects bit 63 before applying the message cap" do
      expect_frame_failure(Bytes[0x82, 0xff, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], 1002_u16)
    end

    {0xc1_u8, 0xa1_u8, 0x91_u8, 0x80_u8}.each do |first|
      it "rejects an unnegotiated reserved bit or orphan continuation (#{first})" do
        expect_frame_failure(Bytes[first, 0x80, 0, 0, 0, 0], 1002_u16)
      end
    end

    {0x81_u8, 0x82_u8}.each do |second|
      it "rejects a second data opcode #{second} before the final continuation" do
        expect_frame_failure(Bytes[0x01, 0x81, 0, 0, 0, 0, 97, second, 0x80, 0, 0, 0, 0], 1002_u16)
      end
    end

    it "forgets the old opcode immediately after a complete message" do
      messages, reply = receive_wire_frames(Bytes[0x81, 0x81, 0, 0, 0, 0, 97, 0x80, 0x80, 0, 0, 0, 0])
      messages.should eq ["a"]
      reply.should eq Bytes[0x88, 2, 3, 234]
    end

    it "rejects an incomplete character in text and invalid close reason bytes" do
      expect_frame_failure(Bytes[0x81, 0x81, 0, 0, 0, 0, 0xc3], 1007_u16)
      expect_frame_failure(Bytes[0x88, 0x83, 0, 0, 0, 0, 3, 232, 0xff], 1007_u16)
      messages, reply = receive_wire_frames(Bytes[0x82, 0x81, 0, 0, 0, 0, 0xff])
      messages.should be_empty
      reply.should be_empty
    end
  end
end

describe "RFC 6455 section 5.5 control frames" do
  context "at the boundary: unfragmented controls up to 125 bytes" do
    {0_u8, 125_u8}.each do |size|
      it "echoes exactly #{size} ping bytes" do
        wire = IO::Memory.new
        payload = "p" * size
        HTTP::WebSocket::Protocol.new(wire, masked: true).ping(payload)
        messages, reply = receive_wire_frames(wire.to_slice)
        messages.should be_empty
        reply[0, 2].should eq Bytes[0x8a, size]
        (reply + 2).should eq payload.to_slice
      end
    end

    {0_u8, 123_u8}.each do |size|
      it "writes a close code followed by #{size} reason bytes" do
        wire = IO::Memory.new
        protocol = Amber::WebSockets::BoundedProtocol.new(wire, 125, sync_close: false)
        protocol.close(HTTP::WebSocket::CloseCode::NormalClosure, "x" * size)
        wire.to_slice[0, 4].should eq Bytes[0x88, size + 2, 3, 232]
        (wire.to_slice + 4).should eq ("x" * size).to_slice
      end
    end
  end

  context "just past the boundary: fragmented controls and oversized payloads" do
    {FrameOpcode::PING, FrameOpcode::PONG, FrameOpcode::CLOSE}.each do |opcode|
      it "ends the connection on a fragmented or oversized #{opcode}" do
        wire = IO::Memory.new
        client = HTTP::WebSocket::Protocol.new(wire, masked: true)
        client.send(Bytes.new(0), opcode, FrameFlags::None)
        expect_frame_failure(wire.to_slice, 1002_u16)
        wire.clear
        client.send(Bytes.new(126), opcode)
        expect_frame_failure(wire.to_slice, 1002_u16)
      end

      it "checks outbound #{opcode} before writing any bytes" do
        wire = IO::Memory.new
        protocol = Amber::WebSockets::BoundedProtocol.new(wire, 125, sync_close: false)
        error = expect_raises(ArgumentError) do
          protocol.send(Bytes.new(126), opcode)
        end
        error.message.should eq "WebSocket control frames must be final and at most 125 bytes"
        wire.to_slice.should be_empty
        error = expect_raises(ArgumentError) do
          protocol.send(Bytes.new(0), opcode, FrameFlags::None)
        end
        error.message.should eq "WebSocket control frames must be final and at most 125 bytes"
        wire.to_slice.should be_empty
        protocol.send(Bytes.new(0), opcode)
        wire.to_slice.should eq Bytes[0x80_u8 | opcode.value, 0]
      end
    end

    it "refuses a 124-byte reason, including a multibyte character at the edge" do
      {"a" * 124, "a" * 122 + "é"}.each do |reason|
        wire = IO::Memory.new
        protocol = Amber::WebSockets::BoundedProtocol.new(wire, 125, sync_close: false)
        error = expect_raises(ArgumentError) do
          protocol.close(HTTP::WebSocket::CloseCode::NormalClosure, reason)
        end
        error.message.should eq "WebSocket control frames must be final and at most 125 bytes"
        wire.to_slice.should be_empty
      end
    end

    it "requires a complete two-byte code when a close has a payload" do
      expect_frame_failure(Bytes[0x88, 0x81, 0, 0, 0, 0, 3], 1002_u16)
      expect_frame_failure(Bytes[0x88, 0x82, 0, 0, 0, 0, 3, 237], 1002_u16)
    end
  end
end

describe Amber::WebSockets::BoundedProtocol do
  describe "#send" do
    it "writes the entire control frame" do
      wire = IO::Memory.new
      Amber::WebSockets::BoundedProtocol.new(wire, 125).send(Bytes[97], FrameOpcode::PONG)
      wire.to_slice.should eq Bytes[0x8a, 1, 97]
    end

    context "at the boundary: 125 control bytes" do
      it "writes the last valid pong byte" do
        wire = IO::Memory.new
        Amber::WebSockets::BoundedProtocol.new(wire, 125).send(Bytes.new(125, 97_u8), FrameOpcode::PONG)
        wire.to_slice[0, 2].should eq Bytes[0x8a, 125]
        (wire.to_slice + 2).should eq Bytes.new(125, 97_u8)
      end
    end

    context "just past the boundary: an oversized control frame" do
      it "rejects 126 bytes before writing the header" do
        wire = IO::Memory.new
        protocol = Amber::WebSockets::BoundedProtocol.new(wire, 125)
        error = expect_raises(ArgumentError) do
          protocol.send(Bytes.new(126), FrameOpcode::PING)
        end
        error.message.should eq "WebSocket control frames must be final and at most 125 bytes"
        wire.to_slice.should be_empty
      end
    end
  end

  describe "#close" do
    it "writes the normal status" do
      wire = IO::Memory.new
      Amber::WebSockets::BoundedProtocol.new(wire, 125, sync_close: false).close(HTTP::WebSocket::CloseCode::NormalClosure)
      wire.to_slice.should eq Bytes[0x88, 2, 3, 232]
    end

    context "at the boundary: a multibyte reason fits exactly" do
      it "preserves the last complete character" do
        wire = IO::Memory.new
        reason = "x" * 121 + "é"
        Amber::WebSockets::BoundedProtocol.new(wire, 125, sync_close: false).close(HTTP::WebSocket::CloseCode::NormalClosure, reason)
        (wire.to_slice + 4).should eq reason.to_slice
      end
    end

    context "just past the boundary: the final character crosses the limit" do
      it "writes no partial character" do
        wire = IO::Memory.new
        protocol = Amber::WebSockets::BoundedProtocol.new(wire, 125, sync_close: false)
        error = expect_raises(ArgumentError) do
          protocol.close(HTTP::WebSocket::CloseCode::NormalClosure, "x" * 122 + "é")
        end
        error.message.should eq "WebSocket control frames must be final and at most 125 bytes"
        wire.to_slice.should be_empty
      end
    end
  end
end

# What a server connection did with the bytes its client sent, up to the end
# of the stream.
private record ClientStreamOutcome,
  list_of_delivered_messages : Array(String),
  list_of_pong_payloads : Array(String),
  list_of_close_codes : Array(HTTP::WebSocket::CloseCode),
  bytes_sent_to_client : Bytes,
  count_of_bytes_read : UInt32

private def run_server_connection(client_bytes : Bytes) : ClientStreamOutcome
  incoming = IO::Memory.new(client_bytes)
  reply = IO::Memory.new
  connection = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(IO::Stapled.new(incoming, reply), 125_u8, sync_close: false))
  list_of_delivered_messages = [] of String
  list_of_pong_payloads = [] of String
  list_of_close_codes = [] of HTTP::WebSocket::CloseCode
  connection.on_pong { |payload| list_of_pong_payloads << payload }
  connection.on_text_bytes { |bytes| list_of_delivered_messages << String.new(bytes) }
  connection.on_binary { |bytes| list_of_delivered_messages << "binary #{bytes.hexstring}" }
  connection.on_close { |code, _reason| list_of_close_codes << code }
  connection.run
  connection.closed?.should be_true
  ClientStreamOutcome.new(list_of_delivered_messages, list_of_pong_payloads, list_of_close_codes, reply.to_slice, incoming.pos.to_u32)
end

# The text "a" in one final frame, masked with the key 0F 00 00 00.
private MASKED_TEXT_FRAME = Bytes[0x81, 0x81, 0x0f, 0, 0, 0, 0x6e]

describe "RFC 6455 section 5.1 client masking" do
  it "delivers a masked text frame once and sends no close frame" do
    outcome = run_server_connection(MASKED_TEXT_FRAME)

    outcome.list_of_delivered_messages.should eq ["a"]
    # No close frame came from either side, so the end of the stream is 1006.
    outcome.list_of_close_codes.should eq [HTTP::WebSocket::CloseCode::AbnormalClosure]
    outcome.bytes_sent_to_client.should be_empty
    outcome.count_of_bytes_read.should eq 7_u32
  end

  it "answers an unmasked text frame with a 1002 close frame, reports 1006 and reads nothing after its header" do
    unmasked_text_frame = Bytes[0x81, 0x01, 0x61]
    client_bytes = IO::Memory.new
    client_bytes.write(unmasked_text_frame)
    client_bytes.write(MASKED_TEXT_FRAME)

    outcome = run_server_connection(client_bytes.to_slice)

    outcome.list_of_delivered_messages.should be_empty
    # Crystal refuses the frame with a plain exception, which counts as a failed read.
    outcome.list_of_close_codes.should eq [HTTP::WebSocket::CloseCode::AbnormalClosure]
    outcome.bytes_sent_to_client.should eq Bytes[0x88, 0x02, 0x03, 0xea]
    outcome.count_of_bytes_read.should eq 2_u32
  end
end

# Sends *first_frame*, a frame of a reserved *opcode* and a masked text
# frame, and checks that the reserved opcode fails the connection: the reader
# takes its two header bytes and nothing after them.
private def expect_reserved_opcode_failure(first_frame : Bytes, opcode : UInt8) : ClientStreamOutcome
  client_bytes = IO::Memory.new
  client_bytes.write(first_frame)
  client_bytes.write(Bytes[0x80_u8 | opcode, 0x80, 0, 0, 0, 0])
  client_bytes.write(MASKED_TEXT_FRAME)

  outcome = run_server_connection(client_bytes.to_slice)

  outcome.list_of_close_codes.should eq [HTTP::WebSocket::CloseCode::ProtocolError]
  outcome.bytes_sent_to_client.should eq Bytes[0x88, 0x02, 0x03, 0xea]
  outcome.count_of_bytes_read.should eq first_frame.size.to_u32 + 2_u32
  outcome
end

describe "RFC 6455 section 5.2 reserved opcodes" do
  context "after a binary frame, opcode 2" do
    {3_u8, 4_u8, 5_u8, 6_u8, 7_u8}.each do |opcode|
      it "delivers the binary message, then fails the connection with 1002 at opcode #{opcode}" do
        outcome = expect_reserved_opcode_failure(Bytes[0x82, 0x81, 0, 0, 0, 0, 0x62], opcode)

        outcome.list_of_delivered_messages.should eq ["binary 62"]
        outcome.list_of_pong_payloads.should be_empty
      end
    end
  end

  context "after a pong, opcode 10" do
    {11_u8, 12_u8, 13_u8, 14_u8, 15_u8}.each do |opcode|
      it "accepts the pong, then fails the connection with 1002 at opcode #{opcode}" do
        outcome = expect_reserved_opcode_failure(Bytes[0x8a, 0x81, 0, 0, 0, 0, 0x70], opcode)

        outcome.list_of_pong_payloads.should eq ["p"]
        outcome.list_of_delivered_messages.should be_empty
      end
    end
  end
end
