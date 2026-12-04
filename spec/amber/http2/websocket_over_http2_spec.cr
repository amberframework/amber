require "../../spec_helper"
require "../../support/http2_test_client"

# WebSockets over HTTP/2 (RFC 8441 extended CONNECT), served by
# `DualProtocolServer` through Amber's pipeline and socket routes, and
# opened with `Amber::HTTP2::Client#open_websocket` over h2c.

private alias H2 = ::Mica::HTTP2

# What the echo socket saw close, by the close code the client sent.
private H2WS_CLOSE_EVENTS = Channel(String).new(16)

# Registers, on the live router, the socket route that echoes text and binary
# messages; "close-me" makes the server close the WebSocket itself. It is
# registered per router, not held in a constant: a spec that calls
# `Amber::Server.reset_instance` replaces the router, and under Crystal 1.20
# the constant was built on the router that reset discarded (404 here).
private def register_h2ws_echo_socket : Nil
  return if Amber::Server.router.socket_routes.any? { |socket_route| socket_route[:path] == "/h2ws/echo" }
  Amber::WebSockets::Server::Handler.new("/h2ws/echo") do |socket, context|
    socket.on_message do |message|
      if message == "close-me"
        socket.close(HTTP::WebSocket::CloseCode::GoingAway, "server closes")
      else
        socket.send("#{context.request.method} #{message}")
      end
    end
    socket.on_binary { |bytes| socket.send(bytes) }
    socket.on_close do |code, _message|
      select
      when H2WS_CLOSE_EVENTS.send(code.to_s)
      else
      end
    end
  end
end

private class H2WSHelloController < Amber::Controller::Base
  def show : String
    response.content_type = "text/plain"
    "hello #{params[:id]}"
  end
end

# The pipeline every spec here serves: a GET route next to the socket
# routes (the echo socket above, and `UserSocket` with its channel).
private def h2ws_pipeline : Amber::Pipe::Pipeline
  register_h2ws_echo_socket
  Amber::Server.router.draw :h2ws_spec do
    get "/h2ws/hello/:id", H2WSHelloController, :show
    websocket "/h2ws/user", UserSocket
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build :h2ws_spec { }
  pipeline.prepare_pipelines
  pipeline
end

private def serving_h2ws(config : Amber::Configuration::HTTP2Config = Amber::Configuration::HTTP2Config.new, &)
  server = Amber::HTTP2::DualProtocolServer.new(h2ws_pipeline, config)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "h2ws spec server") { server.listen }
  begin
    yield server, address.port
  ensure
    server.close unless server.closed?
  end
end

private def h2c_websocket_client(port : Int32) : Amber::HTTP2::Client
  Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 10.seconds)
end

private def raw_h2c_client(port : Int32) : HTTP2TestClient
  socket = TCPSocket.new("127.0.0.1", port)
  socket.tcp_nodelay = true
  HTTP2TestClient.new(socket)
end

private def websocket_connect_fields(protocol : String = "websocket") : Array({String, String})
  [{":protocol", protocol}, {"sec-websocket-version", "13"}]
end

private def eventually(timeout : Time::Span = 5.seconds, &) : Bool
  deadline = Time.instant + timeout
  until yield
    return false if Time.instant > deadline
    sleep 5.milliseconds
  end
  true
end

# Drops close events an earlier spec left behind.
private def forget_close_events : Nil
  loop do
    select
    when H2WS_CLOSE_EVENTS.receive
    else
      break
    end
  end
end

private def next_close_event : String
  select
  when event = H2WS_CLOSE_EVENTS.receive
    event
  when timeout(5.seconds)
    "no close event"
  end
end

describe "WebSockets over HTTP/2 (RFC 8441)" do
  describe "the server" do
    it "advertises SETTINGS_ENABLE_CONNECT_PROTOCOL 1, and not when extended_connect is off" do
      serving_h2ws do |_server, port|
        client = raw_h2c_client(port)
        client.settings_received.receive
        client.list_of_peer_settings.should contain H2::Setting.new(H2::SettingId::EnableConnectProtocol, 1_u32)
        client.close
      end
      config = Amber::Configuration::HTTP2Config.new
      config.allows_extended_connect = false
      serving_h2ws(config) do |_server, port|
        client = raw_h2c_client(port)
        client.settings_received.receive
        client.list_of_peer_settings.map(&.id).should_not contain H2::SettingId::EnableConnectProtocol
        client.close
      end
    end

    it "answers an extended CONNECT with 200 and runs the socket route's handler" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/echo")
        session.response_headers["Sec-WebSocket-Accept"]?.should be_nil
        session.send("ping")
        session.receive.should eq "CONNECT ping"
        session.send(Bytes[1, 2, 3])
        session.receive.should eq Bytes[1, 2, 3]
        session.close
        session.receive?.should be_nil
        next_close_event.should eq "NormalClosure"
        client.close
      end
    end

    it "resets an extended CONNECT with PROTOCOL_ERROR when extended_connect is off" do
      config = Amber::Configuration::HTTP2Config.new
      config.allows_extended_connect = false
      serving_h2ws(config) do |_server, port|
        raw_client = raw_h2c_client(port)
        stream_id = raw_client.send_request("CONNECT", "/h2ws/echo", websocket_connect_fields, sends_body_later: true)
        raw_client.response(stream_id).reset_code.should eq H2::ErrorCode::ProtocolError.value
        raw_client.close

        client = h2c_websocket_client(port)
        expect_raises(Amber::HTTP2::Client::ExtendedConnectUnavailableError, /SETTINGS_ENABLE_CONNECT_PROTOCOL/) do
          client.open_websocket("/h2ws/echo")
        end
        # The connection still serves requests.
        client.get("/h2ws/hello/7").body.should eq "hello 7"
        client.close
      end
    end

    it "resets a request that carries :protocol on a method other than CONNECT" do
      serving_h2ws do |_server, port|
        raw_client = raw_h2c_client(port)
        stream_id = raw_client.send_request("GET", "/h2ws/hello/1", websocket_connect_fields)
        raw_client.response(stream_id).reset_code.should eq H2::ErrorCode::ProtocolError.value
        # A plain GET on the same connection is answered.
        stream_id = raw_client.send_request("GET", "/h2ws/hello/2")
        raw_client.response(stream_id).body_text.should eq "hello 2"
        raw_client.close
      end
    end

    it "answers 404 for a path with no socket route" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        error = expect_raises(Amber::HTTP2::Client::WebSocketRefusedError) { client.open_websocket("/h2ws/missing") }
        error.status.should eq HTTP::Status::NOT_FOUND
        client.close
      end
    end

    it "carries a 1 MiB message each way under flow control (64 KiB stream windows)" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/echo")
        message = Bytes.new(1_048_576) { |index| (index % 251).to_u8 }
        session.send(message)
        session.receive.should eq message
        session.close
        session.receive?.should be_nil
        next_close_event.should eq "NormalClosure"
        client.close
      end
    end

    it "closes cleanly when the server closes the WebSocket" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/echo")
        session.send("close-me")
        session.receive?.should be_nil
        session.closed?.should be_true
        next_close_event.should eq "GoingAway"
        # The stream is released; the connection goes on.
        client.get("/h2ws/hello/3").body.should eq "hello 3"
        client.close
      end
    end

    it "ends the handler when the client resets the stream" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/echo")
        session.send("before")
        session.receive.should eq "CONNECT before"
        session.abort
        next_close_event.should eq "AbnormalClosure"
        client.get("/h2ws/hello/4").body.should eq "hello 4"
        client.close
      end
    end

    it "carries several WebSockets and GETs on one connection" do
      serving_h2ws do |server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        list_of_sessions = Array.new(5) { client.open_websocket("/h2ws/echo") }
        list_of_sessions.map(&.stream_id).uniq.size.should eq 5
        results = Channel(Bool).new(25)
        list_of_sessions.each_with_index do |session, index|
          spawn do
            ok = (1..3).all? do |round|
              session.send("s#{index}r#{round}")
              session.receive == "CONNECT s#{index}r#{round}"
            end
            results.send(ok)
          end
        end
        20.times do |index|
          spawn { results.send(client.get("/h2ws/hello/#{index}").body == "hello #{index}") }
        end
        Array.new(25) { results.receive }.all?.should be_true
        server.http2_connection_count.should eq 1
        list_of_sessions.each do |session|
          session.close
          session.receive?.should be_nil
        end
        5.times { next_close_event.should eq "NormalClosure" }
        client.close
      end
    end

    it "reaches a ClientSocket's channel: a join, then a broadcast arrives" do
      serving_h2ws do |_server, port|
        client = h2c_websocket_client(port)
        forget_close_events
        session = client.open_websocket("/h2ws/user")
        session.send({event: "join", topic: "user_room:8441"}.to_json)
        list_of_messages = Channel(String).new(8)
        spawn(name: "h2ws receiver") do
          while message = session.receive?
            list_of_messages.send(message.is_a?(String) ? message : String.new(message))
          end
        end
        # The broadcast reaches only joined sockets; repeat until the join lands.
        received = nil
        eventually do
          UserSocket.broadcast("message", "user_room:8441", "msg:new", {"message" => "over h2"})
          select
          when message = list_of_messages.receive
            received = message
            true
          when timeout(200.milliseconds)
            false
          end
        end.should be_true
        received.to_s.should contain "over h2"
        session.close
        client.close
      end
    end
  end
end
