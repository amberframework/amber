require "../../spec_helper"
require "../../support/http2_test_client"

# `StreamTunnel#write_message` sends a whole message straight to the socket
# without the tunnel's write lock when nothing is buffered (H2F-6). These
# specs hold the lines that keep that safe: bytes the same fiber
# buffered first go out first, and a direct send leaves the socket to a
# buffered send under way.

# Runs *scenario* in the handler of one tunnel, with the tunnel, and sends
# what it returns to the spec.
private class TunnelWriteMessageHandler
  include HTTP::Handler

  getter outcome = Channel(String).new(1)

  def initialize(&@scenario : Amber::HTTP2::StreamTunnel -> String)
  end

  def call(context : HTTP::Server::Context) : Nil
    context.response.status = :ok
    context.response.upgrade do |io|
      tunnel = io.as(Amber::HTTP2::StreamTunnel)
      @outcome.send(@scenario.call(tunnel))
      # Holds the stream open until the client is done.
      tunnel.read(Bytes.new(16))
    rescue error : IO::Error
      @outcome.send("raised: #{error.message}") rescue nil
    end
  end
end

# Records, for the one stream a spec arms it for, whether its tunnel was
# marked as sending buffered bytes each time it handed bytes to the
# connection.
private class TunnelSendMarks
  @lock = Mutex.new
  @armed_stream : Amber::HTTP2::Stream? = nil
  @list_of_marks = [] of Bool

  def arm(stream : Amber::HTTP2::Stream) : Nil
    @lock.synchronize do
      @armed_stream = stream
      @list_of_marks.clear
    end
  end

  def disarm : Nil
    @lock.synchronize { @armed_stream = nil }
  end

  def record(stream : Amber::HTTP2::Stream) : Nil
    @lock.synchronize do
      next unless @armed_stream.same?(stream)
      tunnel = stream.tunnel
      @list_of_marks << (tunnel ? tunnel.@is_sending_buffered_bytes.get : false)
    end
  end

  def list_of_marks : Array(Bool)
    @lock.synchronize { @list_of_marks.dup }
  end
end

private TUNNEL_SEND_MARKS = TunnelSendMarks.new

# Every HTTP/2 spec compiles into one binary, so this reopen is in all of
# them; it records nothing until a spec arms the marks for its own stream.
class Amber::HTTP2::Stream
  def send_response_body(slice : Bytes, ends_stream : Bool, stall_timeout : Time::Span? = nil) : Nil
    TUNNEL_SEND_MARKS.record(self)
    previous_def
  end
end

private def serving_tunnel_write_message(handler : TunnelWriteMessageHandler, &)
  listener = TCPServer.new("127.0.0.1", 0)
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  spawn(name: "tunnel write_message spec listener") do
    if socket = listener.accept?
      Amber::HTTP2::ServeConnection.new(socket, handler, policy).perform
    end
  end
  client_socket = TCPSocket.new("127.0.0.1", listener.local_address.port)
  client = HTTP2TestClient.new(client_socket)
  begin
    stream_id = client.send_request("CONNECT", "/tunnel", [{":protocol", "websocket"}, {"sec-websocket-version", "13"}], sends_body_later: true)
    yield client, stream_id
  ensure
    client.close
    listener.close
  end
end

private def tunnel_write_message_eventually(timeout : Time::Span = 5.seconds, &) : Bool
  deadline = Time.instant + timeout
  until yield
    return false if Time.instant >= deadline
    sleep 5.milliseconds
  end
  true
end

private def receive_tunnel_write_message_outcome(handler : TunnelWriteMessageHandler) : String
  select
  when outcome = handler.outcome.receive
    outcome
  when timeout(10.seconds)
    raise "the tunnel's handler never reported"
  end
end

describe Amber::HTTP2::StreamTunnel do
  describe "#write_message" do
    it "sends a message after the bytes its own fiber buffered first" do
      handler = TunnelWriteMessageHandler.new do |tunnel|
        tunnel.write("AB".to_slice)
        tunnel.write_message("CD".to_slice, "EF".to_slice)
        tunnel.flush
        "written"
      end
      serving_tunnel_write_message(handler) do |client, stream_id|
        receive_tunnel_write_message_outcome(handler).should eq "written"
        tunnel_write_message_eventually { client.stream(stream_id).body_text.size >= 6 }.should be_true
        client.stream(stream_id).body_text.should eq "ABCDEF"
      end
    end

    it "marks a buffered send under way while it hands its bytes to the connection" do
      handler = TunnelWriteMessageHandler.new do |tunnel|
        TUNNEL_SEND_MARKS.arm(tunnel.@stream)
        tunnel.write(Bytes.new(100, 'a'.ord.to_u8))
        tunnel.flush
        marks = TUNNEL_SEND_MARKS.list_of_marks
        TUNNEL_SEND_MARKS.disarm
        "marks=#{marks} after=#{tunnel.@is_sending_buffered_bytes.get}"
      end
      serving_tunnel_write_message(handler) do |_client, _stream_id|
        receive_tunnel_write_message_outcome(handler).should eq "marks=[true] after=false"
      end
    end
  end
end

describe Amber::HTTP2::ServeConnection do
  describe "#send_frame_directly" do
    it "leaves the socket to a tunnel's buffered send under way" do
      handler = TunnelWriteMessageHandler.new do |tunnel|
        stream = tunnel.@stream
        tunnel.@is_sending_buffered_bytes.set(true)
        while_sending = stream.send_frame_directly(Bytes[0x82, 2], "hi".to_slice)
        tunnel.@is_sending_buffered_bytes.set(false)
        # The response's HEADERS leave first, by the queued path.
        after_sending = tunnel_write_message_eventually { stream.send_frame_directly(Bytes[0x82, 2], "hi".to_slice) }
        "while=#{while_sending} after=#{after_sending}"
      end
      serving_tunnel_write_message(handler) do |_client, _stream_id|
        receive_tunnel_write_message_outcome(handler).should eq "while=false after=true"
      end
    end
  end
end
