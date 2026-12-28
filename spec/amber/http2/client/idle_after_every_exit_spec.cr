require "../../../spec_helper"
require "../../../support/http2_hostile_server"

# Lets a spec wait for the end of a connection's watchdog fiber.
class Amber::HTTP2::Client::Connection
  getter spec_watchdog_end = Channel(Nil).new(1)

  private def run_watchdog : Nil
    previous_def
    @spec_watchdog_end.send(nil)
  end
end

class Amber::HTTP2::Client
  def spec_watchdog_end : Channel(Nil)
    connection = @connection_lock.synchronize { @connection }
    raise "the client has no HTTP/2 connection" unless connection
    connection.spec_watchdog_end
  end
end

# The header block ":status 200": entry 8 of the HPACK static table.
private STATUS_200_BLOCK = Bytes[0x88]

# An empty WebSocket close frame.
private CLOSE_FRAME = "\x88\x00"

# Answers each request by its path and sends the error code of each GOAWAY
# it reads to *goaways*.
private def server_ending_streams(goaways : Channel(Mica::HTTP2::ErrorCode?)) : HTTP2HostileServer
  HTTP2HostileServer.new do |peer, _index|
    peer.send_settings([Mica::HTTP2::Setting.new(Mica::HTTP2::SettingId::EnableConnectProtocol, 1_u32)])
    while frame = peer.next_frame
      goaways.send(frame.error_code) if frame.is_a?(Mica::HTTP2::GoawayFrame)
      request = peer.take_request(frame)
      next unless frame.is_a?(Mica::HTTP2::HeadersFrame)
      stream_id = frame.stream_id
      list_of_headers = request ? request.list_of_headers : peer.open_request_headers(stream_id.to_i)
      next unless list_of_headers
      path = list_of_headers.find { |header| header.name == ":path" }
      answer(peer, stream_id, path ? path.value : "")
    end
  end
end

private def answer(peer : HTTP2HostileServer::Peer, stream_id : UInt32, path : String) : Nil
  if path == "/no-content"
    peer.respond(stream_id.to_i, 204)
  elsif path == "/reset"
    peer.reset(stream_id.to_i, Mica::HTTP2::ErrorCode::InternalError)
  elsif path == "/refused"
    peer.respond(stream_id.to_i, 403)
  elsif path == "/server-ends-first"
    peer.respond(stream_id.to_i, 200)
  elsif path == "/server-sends-close"
    peer.respond(stream_id.to_i, 200, body: CLOSE_FRAME)
  elsif path == "/stays-open" || path == "/accepted-then-reset"
    peer.write_frame(Mica::HTTP2::HeadersFrame.new(stream_id, STATUS_200_BLOCK, end_stream: false, end_headers: true))
    peer.reset(stream_id.to_i, Mica::HTTP2::ErrorCode::InternalError) if path == "/accepted-then-reset"
  else
    peer.respond(stream_id.to_i, body: "ok")
  end
end

# Yields a client with an idle timeout of 300 ms, then expects its idle
# GOAWAY. A stream the client still counts as open holds that GOAWAY back;
# the PING timeout stays at 20 s, far past the 5 s waited here.
private def expect_idle_goaway_after(& : Amber::HTTP2::Client ->) : Nil
  goaways = Channel(Mica::HTTP2::ErrorCode?).new(4)
  server = server_ending_streams(goaways)
  client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true, idle_timeout: 300.milliseconds)
  begin
    yield client
    select
    when error_code = goaways.receive
      error_code.should eq Mica::HTTP2::ErrorCode::NoError
    when timeout(5.seconds)
      fail "no GOAWAY arrived within 5 s: the client still counts the stream as open"
    end
  ensure
    client.close
    server.close
  end
end

describe "Amber::HTTP2::Client idle timeout after every way a stream ends" do
  it "starts after a response without a body" do
    expect_idle_goaway_after { |client| client.get("/no-content").status_code.should eq 204 }
  end

  it "starts after the server resets the stream before it answers" do
    expect_idle_goaway_after do |client|
      expect_raises(Amber::HTTP2::Client::StreamResetError, /\AHTTP\/2 stream 1 was reset with InternalError\z/) { client.get("/reset") }
    end
  end

  it "starts after the server refuses a WebSocket" do
    expect_idle_goaway_after do |client|
      expect_raises(Amber::HTTP2::Client::WebSocketRefusedError, /\AThe server refused the WebSocket with 403\z/) { client.open_websocket("/refused") }
    end
  end

  it "starts after a WebSocket is aborted" do
    expect_idle_goaway_after(&.open_websocket("/stays-open").abort)
  end

  it "starts after the server ends a WebSocket's stream first" do
    expect_idle_goaway_after { |client| client.open_websocket("/server-ends-first").receive?.should be_nil }
  end

  it "starts after a WebSocket is closed by the server's close frame" do
    expect_idle_goaway_after { |client| client.open_websocket("/server-sends-close").receive?.should be_nil }
  end

  it "starts after a WebSocket is closed on a stream the server has reset" do
    expect_idle_goaway_after do |client|
      session = client.open_websocket("/accepted-then-reset")
      # Answered after the reset, so the client has read the reset by now.
      client.get("/").body.should eq "ok"
      expect_raises(Amber::HTTP2::Client::StreamResetError, /\AHTTP\/2 stream 1 was reset with InternalError\z/) { session.close }
    end
  end
end

describe "Amber::HTTP2::Client watchdog" do
  # The idle timeout stays at 90 s and the PING timeout at 20 s, so only the
  # close itself can end the watchdog within 5 s.
  it "ends as soon as the client closes" do
    server = server_ending_streams(Channel(Mica::HTTP2::ErrorCode?).new(4))
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true)
    begin
      client.get("/").body.should eq "ok"
      watchdog_end = client.spec_watchdog_end
      client.close
      select
      when watchdog_end.receive
      when timeout(5.seconds)
        fail "the watchdog still ran 5 s after the client closed"
      end
    ensure
      client.close
      server.close
    end
  end
end
