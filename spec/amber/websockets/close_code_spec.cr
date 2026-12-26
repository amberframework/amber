require "../../spec_helper"

# The close codes a peer may send are those of RFC 6455 section 7.4: 1000 to
# 1003, 1007 to 1014, and 3000 to 4999. Any other code, or a close body of
# one byte, is a protocol error: the connection ends with close code 1002
# and the socket's disconnect and cleanup still run.

private CLOSE_SPEC_KEY = "dGhlIHNhbXBsZSBub25jZQ=="

private struct CloseCodeSocket < Amber::WebSockets::ClientSocket
  class_property disconnect_count = 0

  channel "close_room:*", CloseCodeChannel

  def on_disconnect
    @@disconnect_count += 1
  end
end

private class CloseCodeChannel < Amber::WebSockets::Channel
  def handle_message(client_socket, msg) : Nil
  end
end

# A close frame from a client whose body is *body*, sent as is.
private def raw_close_frame(client : HTTP::WebSocket::Protocol, body : Bytes) : Nil
  client.send(body, HTTP::WebSocket::Protocol::Opcode::CLOSE)
end

private def close_body(code : Int32) : Bytes
  body = IO::Memory.new
  body.write_bytes(code.to_u16, IO::ByteFormat::NetworkEndian)
  body << "bye"
  body.to_slice
end

# Runs a `Connection` over the client frames the block writes, and returns
# the close codes `on_close` was called with, the close code the server
# sent back (nil for an empty close body), and the error `run` raised.
private def run_connection(& : HTTP::WebSocket::Protocol ->) : {Array(Int32), Int32?, Exception?}
  from_client = IO::Memory.new
  yield HTTP::WebSocket::Protocol.new(from_client, masked: true, sync_close: false)
  from_client.rewind
  to_client = IO::Memory.new
  connection = Amber::WebSockets::Connection.new(
    Amber::WebSockets::BoundedProtocol.new(IO::Stapled.new(from_client, to_client), 65_536, sync_close: false))
  list_of_close_codes = [] of Int32
  connection.on_text_bytes { |_payload| }
  connection.on_close { |code, _message| list_of_close_codes << code.value }
  run_error = nil
  begin
    connection.run
  rescue ex : Exception
    run_error = ex
  end
  {list_of_close_codes, close_code_sent(to_client), run_error}
end

# The code of the first close frame the server wrote, or nil when it wrote
# an empty close body or no close frame.
private def close_code_sent(to_client : IO::Memory) : Int32?
  reader = HTTP::WebSocket::Protocol.new(IO::Memory.new(to_client.to_slice), masked: true, sync_close: false)
  buffer = Bytes.new(1024)
  loop do
    frame_info = reader.receive(buffer)
    next unless frame_info.opcode.close?
    return nil if frame_info.size < 2

    return IO::ByteFormat::NetworkEndian.decode(UInt16, buffer[0, 2]).to_i
  end
rescue IO::Error
  nil
end

# Opens a connection to a `CloseCodeSocket` endpoint, joins a channel, sends
# *body* as the close frame, and returns the close code the server sent back.
private def close_through_endpoint(body : Bytes) : Int32?
  handler = Amber::WebSockets::Server.create_endpoint("/close-codes", CloseCodeSocket)
  headers = HTTP::Headers{
    "Upgrade"               => "websocket",
    "Connection"            => "Upgrade",
    "Sec-WebSocket-Version" => HTTP::WebSocket::Protocol::VERSION,
    "Host"                  => "localhost",
    "Sec-WebSocket-Key"     => CLOSE_SPEC_KEY,
  }
  context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/close-codes", headers), HTTP::Server::Response.new(IO::Memory.new))
  handler.call(context)
  context.response.status_code.should eq 101

  from_client = IO::Memory.new
  client = HTTP::WebSocket::Protocol.new(from_client, masked: true, sync_close: false)
  client.send({event: "join", topic: "close_room:1"}.to_json.to_slice, HTTP::WebSocket::Protocol::Opcode::TEXT)
  raw_close_frame(client, body)
  from_client.rewind

  to_client = IO::Memory.new
  upgrade_handler = context.response.upgrade_handler
  raise "the handler did not upgrade the connection" unless upgrade_handler
  # Stops reading after the close frame, as a client that sent one and then
  # hung up: what happens next comes from the close frame alone.
  # An error out of the connection is part of what the examples check: the
  # cleanup must run whatever the close frame held.
  begin
    upgrade_handler.call(IO::Stapled.new(from_client, to_client))
  rescue ex : Exception
    Log.for("spec").debug(exception: ex) { "the connection raised" }
  end
  close_code_sent(to_client)
end

private def registered_close_code_sockets : Int32
  Amber::WebSockets::ClientSockets.client_sockets.count { |_, client_socket| client_socket.is_a?(CloseCodeSocket) }
end

describe Amber::WebSockets::Connection do
  describe "#run" do
    it "reads a close with code 1000 and a reason" do
      list_of_close_codes, code_sent, run_error = run_connection do |client|
        raw_close_frame(client, close_body(1000))
      end
      run_error.should be_nil
      list_of_close_codes.should eq [1000]
      code_sent.should be_nil
    end

    context "at the boundary: the first and last code of each range a peer may send" do
      {1000, 1003, 1007, 1014, 3000, 4999}.each do |code|
        it "accepts #{code}: on_close hears #{code} and the server answers the close" do
          list_of_close_codes, code_sent, run_error = run_connection do |client|
            raw_close_frame(client, close_body(code))
          end
          run_error.should be_nil
          list_of_close_codes.should eq [code]
          code_sent.should be_nil
        end
      end

      it "accepts an empty close body as 1005 (no status)" do
        list_of_close_codes, code_sent, run_error = run_connection do |client|
          raw_close_frame(client, Bytes.empty)
        end
        run_error.should be_nil
        list_of_close_codes.should eq [1005]
        code_sent.should be_nil
      end
    end

    context "just past the boundary: the codes beside each range and codes outside every range" do
      {999, 1004, 1006, 1015, 2999, 5000, 0, 1005, 1016, 65_535}.each do |code|
        it "ends the connection with 1002 for #{code}, and on_close still runs" do
          list_of_close_codes, code_sent, run_error = run_connection do |client|
            raw_close_frame(client, close_body(code))
          end
          run_error.should be_nil
          code_sent.should eq 1002
          list_of_close_codes.should eq [1002]
        end
      end

      it "ends the connection with 1002 for a close body of one byte" do
        list_of_close_codes, code_sent, run_error = run_connection do |client|
          raw_close_frame(client, Bytes[0x03])
        end
        run_error.should be_nil
        code_sent.should eq 1002
        list_of_close_codes.should eq [1002]
      end

      it "calls on_close for a fragmented ping, which also ends the connection with 1002" do
        list_of_close_codes, code_sent, run_error = run_connection do |client|
          client.send("p".to_slice, HTTP::WebSocket::Protocol::Opcode::PING, HTTP::WebSocket::Protocol::Flags::None)
        end
        run_error.should be_nil
        code_sent.should eq 1002
        list_of_close_codes.should eq [1002]
      end
    end
  end

  describe "at a socket endpoint (the cleanup is observed)" do
    Spec.before_each do
      CloseCodeSocket.disconnect_count = 0
      Amber::WebSockets::ClientSockets.clear_disconnected_connections
      Amber::WebSockets::Channel.reset_presence
    end

    {1000, 3000, 4999}.each do |code|
      it "runs the disconnect cleanup once after close code #{code}" do
        close_through_endpoint(close_body(code)).should be_nil
        CloseCodeSocket.disconnect_count.should eq 1
        registered_close_code_sockets.should eq 0
        Amber::WebSockets::Channel.presence_list("close_room").should be_empty
      end
    end

    {999, 1004, 1015, 5000}.each do |code|
      it "answers close code #{code} with 1002 and runs the disconnect cleanup once" do
        close_through_endpoint(close_body(code)).should eq 1002
        CloseCodeSocket.disconnect_count.should eq 1
        registered_close_code_sockets.should eq 0
        Amber::WebSockets::Channel.presence_list("close_room").should be_empty
      end
    end
  end
end
