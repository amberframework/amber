require "../../spec_helper"

# Masked client frames for each message, as a browser sends them.
private def client_wire(list_of_messages : Array(String), frame_size : Int32 = 4096) : IO::Memory
  wire = IO::Memory.new
  client = HTTP::WebSocket::Protocol.new(wire, masked: true, sync_close: false)
  list_of_messages.each do |message|
    client.stream(binary: false, frame_size: frame_size) { |io| io << message }
  end
  client.ping("still there")
  client.close(HTTP::WebSocket::CloseCode::NormalClosure, "bye")
  wire.rewind
  wire
end

private def server_connection(wire : IO::Memory, reply : IO::Memory = IO::Memory.new) : Amber::WebSockets::Connection
  Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(IO::Stapled.new(wire, reply), 65_536, sync_close: false))
end

# The text messages in server frames (unmasked), as a client reads them.
private def text_messages_in(reply : Bytes) : Array(String)
  protocol = HTTP::WebSocket::Protocol.new(IO::Memory.new(reply), masked: true)
  buffer = Bytes.new(65_536)
  list_of_messages = [] of String
  loop do
    frame_info = protocol.receive(buffer)
    list_of_messages << String.new(buffer[0, frame_info.size]) if frame_info.opcode.text?
  rescue IO::EOFError
    break
  end
  list_of_messages
end

describe Amber::WebSockets::Connection do
  describe "#on_text_bytes" do
    it "hands over each text message, fragmented or whole, as bytes" do
      list_of_messages = [] of String
      connection = server_connection(client_wire(["hello", "x" * 10_000, "ünïcödé"], frame_size: 1000))
      connection.on_text_bytes { |payload| list_of_messages << String.new(payload) }
      connection.run
      list_of_messages.should eq ["hello", "x" * 10_000, "ünïcödé"]
      connection.closed?.should be_true
    end

    it "reads every message into the same reused buffer" do
      list_of_buffer_addresses = Set(UInt64).new
      connection = server_connection(client_wire(Array.new(50) { |index| %({"n":#{index}}) }))
      connection.on_text_bytes { |payload| list_of_buffer_addresses << payload.to_unsafe.address }
      connection.run
      list_of_buffer_addresses.size.should eq 1
    end

    it "allocates no String per message" do
      list_of_messages = Array.new(2_000) { |index| %({"kind":"position","body":"[#{index},2,3]","pad":"#{"p" * 400}"}) }
      wire = client_wire(list_of_messages)
      byte_count = 0
      # The least of `AllocationHelper::MEASUREMENT_SAMPLES` runs, each on a
      # fresh connection over the same wire, so another fiber's allocation
      # during one run is left out.
      list_of_run_bytes = Array.new(AllocationHelper::MEASUREMENT_SAMPLES) do
        wire.rewind
        connection = server_connection(wire)
        connection.on_text_bytes { |payload| byte_count += payload.size }
        bytes_allocated_by { connection.run }
      end
      byte_count.should eq list_of_messages.sum(&.bytesize) * AllocationHelper::MEASUREMENT_SAMPLES
      # A String per message would be more than 2,000 x 450 bytes.
      list_of_run_bytes.min.should be < 100_000
    end

    it "still gives a handler set with #on_message its String" do
      list_of_byte_messages = [] of String
      list_of_messages = [] of String
      connection = server_connection(client_wire(["one", "two"]))
      connection.on_text_bytes { |payload| list_of_byte_messages << String.new(payload) }
      connection.on_message { |message| list_of_messages << message }
      connection.run
      list_of_byte_messages.should eq ["one", "two"]
      list_of_messages.should eq ["one", "two"]
    end

    it "answers pings and reports the close" do
      reply = IO::Memory.new
      close_codes = [] of HTTP::WebSocket::CloseCode
      connection = server_connection(client_wire(["a"]), reply)
      connection.on_text_bytes { |_payload| }
      connection.on_close { |code, _message| close_codes << code }
      connection.run
      close_codes.should eq [HTTP::WebSocket::CloseCode::NormalClosure]
      reply.to_slice[0].should eq 0x8a_u8 # FIN + pong
    end

    it "reads a close that arrives between text fragments from the close frame" do
      wire = IO::Memory.new
      client = HTTP::WebSocket::Protocol.new(wire, masked: true, sync_close: false)
      client.send("ab".to_slice, HTTP::WebSocket::Protocol::Opcode::TEXT, HTTP::WebSocket::Protocol::Flags::None)
      client.close(HTTP::WebSocket::CloseCode::GoingAway, "leaving")
      wire.rewind
      list_of_closes = [] of {HTTP::WebSocket::CloseCode, String}
      connection = server_connection(wire)
      connection.on_text_bytes { |_payload| }
      connection.on_close { |code, message| list_of_closes << {code, message} }
      connection.run
      list_of_closes.should eq [{HTTP::WebSocket::CloseCode::GoingAway, "leaving"}]
    end
  end

  describe "#send_text" do
    it "writes the same bytes as one text frame to each connection" do
      encoded_once = %({"kind":"snapshot","body":"#{"w" * 300}"}).to_slice
      list_of_replies = Array.new(3) { IO::Memory.new }
      list_of_replies.each do |reply|
        server_connection(IO::Memory.new, reply).send_text(encoded_once)
      end
      list_of_replies.each do |reply|
        text_messages_in(reply.to_slice).should eq [String.new(encoded_once)]
      end
    end

    it "refuses to send on a closed connection" do
      connection = server_connection(IO::Memory.new)
      connection.close
      expect_raises(IO::Error, "Closed socket") { connection.send_text("late".to_slice) }
    end
  end
end
