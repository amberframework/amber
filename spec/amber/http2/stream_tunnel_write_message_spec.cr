require "../../spec_helper"
require "../../support/http2_test_client"

ExampleDeadline.cover_this_file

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

# Holds, for the one stream a spec arms them for, the first direct send
# right after it passed `StreamTunnel#write_message`'s check for buffered
# bytes, and the first buffered send right after it marked itself under
# way, each until the spec lets it go: so a spec orders a message that
# found nothing buffered against a buffered send that began after that
# check, an interleaving two threads reach only by chance.
private class TunnelSendGates
  @lock = Mutex.new
  @armed_stream : Amber::HTTP2::Stream? = nil
  @holds_direct_send = false
  @holds_buffered_send = false

  # Signaled when the held direct send has arrived; it goes on once the
  # spec sends on `#direct_send_release`.
  getter direct_send_arrived = Channel(Nil).new(1)
  getter direct_send_release = Channel(Nil).new(1)
  # What the held direct send returned.
  getter direct_send_result = Channel(Bool).new(1)
  # Signaled when the held buffered send has arrived; it goes on once the
  # spec sends on `#buffered_send_release`.
  getter buffered_send_arrived = Channel(Nil).new(1)
  getter buffered_send_release = Channel(Nil).new(1)

  def arm(stream : Amber::HTTP2::Stream) : Nil
    @lock.synchronize do
      @armed_stream = stream
      @holds_direct_send = true
      @holds_buffered_send = true
    end
  end

  # Holds the first direct send of the armed stream; returns whether it
  # held this one.
  def hold_direct_send?(stream : Amber::HTTP2::Stream) : Bool
    is_held = @lock.synchronize do
      is_first = @holds_direct_send && @armed_stream.same?(stream)
      @holds_direct_send = false if is_first
      is_first
    end
    return false unless is_held
    @direct_send_arrived.send(nil)
    @direct_send_release.receive
    true
  end

  # Holds the first buffered send of the armed stream.
  def hold_buffered_send(stream : Amber::HTTP2::Stream) : Nil
    is_held = @lock.synchronize do
      is_first = @holds_buffered_send && @armed_stream.same?(stream)
      @holds_buffered_send = false if is_first
      is_first
    end
    return unless is_held
    @buffered_send_arrived.send(nil)
    @buffered_send_release.receive
  end
end

private TUNNEL_SEND_GATES = TunnelSendGates.new

# Every HTTP/2 spec compiles into one binary, so these reopens are in all
# of them; they record and hold nothing until a spec arms the marks or the
# gates for its own stream.
class Amber::HTTP2::Stream
  def send_response_body(slice : Bytes, ends_stream : Bool, stall_timeout : Time::Span? = nil) : Nil
    TUNNEL_SEND_MARKS.record(self)
    TUNNEL_SEND_GATES.hold_buffered_send(self)
    previous_def
  end

  def send_frame_directly(head : Bytes, payload : Bytes) : Bool
    is_held = TUNNEL_SEND_GATES.hold_direct_send?(self)
    is_sent = previous_def
    TUNNEL_SEND_GATES.direct_send_result.send(is_sent) if is_held
    is_sent
  end
end

# Returns whether a direct send on *stream* would write at once: its
# response's HEADERS left, nothing is queued and no writer holds the
# socket.
private def tunnel_direct_send_is_open?(stream : Amber::HTTP2::Stream) : Bool
  connection = stream.@connection
  connection.@lock.synchronize do
    stream.has_sent_headers? && !connection.@write_right.held? && connection.@core.outbound_bytes == 0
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
        # The response's HEADERS leave first, by the queued path; past
        # them a message may go straight to the socket.
        next "never open" unless tunnel_write_message_eventually { tunnel_direct_send_is_open?(tunnel.@stream) }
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
        # The response's HEADERS leave first, by the queued path; past
        # them only the mark keeps a direct send off the socket.
        next "never open" unless tunnel_write_message_eventually { tunnel_direct_send_is_open?(stream) }
        tunnel.@is_sending_buffered_bytes.set(true)
        while_sending = stream.send_frame_directly(Bytes[0x82, 2], "hi".to_slice)
        tunnel.@is_sending_buffered_bytes.set(false)
        after_sending = stream.send_frame_directly(Bytes[0x82, 2], "hi".to_slice)
        "while=#{while_sending} after=#{after_sending}"
      end
      serving_tunnel_write_message(handler) do |_client, _stream_id|
        receive_tunnel_write_message_outcome(handler).should eq "while=false after=true"
      end
    end

    it "keeps a message that found nothing buffered out of a buffered send that began after it looked" do
      handler = TunnelWriteMessageHandler.new do |tunnel|
        stream = tunnel.@stream
        next "never open" unless tunnel_write_message_eventually { tunnel_direct_send_is_open?(stream) }
        TUNNEL_SEND_GATES.arm(stream)
        is_message_written = Channel(Nil).new(1)
        is_flushed = Channel(Nil).new(1)
        spawn(name: "tunnel message writer") do
          tunnel.write_message("M:".to_slice, "hi".to_slice)
          is_message_written.send(nil)
        end
        # The message found nothing buffered and is held before the
        # connection's lock.
        TUNNEL_SEND_GATES.direct_send_arrived.receive
        spawn(name: "tunnel buffered writer") do
          tunnel.write("AAAA".to_slice)
          tunnel.flush
          is_flushed.send(nil)
        end
        # The flush marked its send under way and is held before it hands
        # its bytes to the connection.
        TUNNEL_SEND_GATES.buffered_send_arrived.receive
        TUNNEL_SEND_GATES.direct_send_release.send(nil)
        is_sent_directly = TUNNEL_SEND_GATES.direct_send_result.receive
        TUNNEL_SEND_GATES.buffered_send_release.send(nil)
        is_flushed.receive
        is_message_written.receive
        "sent directly=#{is_sent_directly}"
      end
      serving_tunnel_write_message(handler) do |client, stream_id|
        receive_tunnel_write_message_outcome(handler).should eq "sent directly=false"
        tunnel_write_message_eventually { client.stream(stream_id).body_text.size >= 8 }.should be_true
        # The message waited out the buffered send, then went after it.
        client.stream(stream_id).body_text.should eq "AAAAM:hi"
      end
    end
  end
end
