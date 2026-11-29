require "../../spec_helper"

# A wire whose peer is gone: reads see end of stream and every flush raises
# `IO::Error`, on the ping and again on the close frame.
private class BrokenPipeWire < IO
  getter? closed = false

  def read(slice : Bytes) : Int32
    0
  end

  def write(slice : Bytes) : Nil
  end

  def flush
    raise IO::Error.new("Broken pipe")
  end

  def close
    @closed = true
  end
end

# Wraps *wire* as `Amber::WebSockets::Server::Handler` wraps a connection:
# through a `BoundedProtocol` that leaves the wire to the server.
private def server_web_socket(wire : IO) : HTTP::WebSocket
  HTTP::WebSocket.new(Amber::WebSockets::BoundedProtocol.new(wire, 1024, sync_close: false))
end

module Amber
  describe WebSockets::ClientSocket do
    after_each do
      Amber::WebSockets::ClientSockets.client_sockets.keys.size.should eq 0
    end

    describe "#channel" do
      it "should add channels" do
        UserSocket.channels[0][:path].should eq "user_room:*"
        UserSocket.channels[0][:channel_class].should eq UserChannel
      end
    end

    describe "#get_topic_channel" do
      it "should return the channel if it exists" do
        channel = UserSocket.get_topic_channel("user_room")
        channel.should_not be_nil
      end

      it "should return nil if channel does not exist" do
        channel = UserSocket.get_topic_channel("non_existent_room")
        channel.should be_nil
      end
    end

    describe "#broadcast" do
      it "should broadcast the message to all subscribers" do
        chan = Channel(String).new
        http_server, ws = create_socket_server
        client_socket = Amber::WebSockets::ClientSockets.client_sockets.values.first
        Amber::WebSockets::ClientSockets.add_client_socket(client_socket)
        client_socket.on_message({event: "join", topic: "user_room:939"}.to_json)
        ws.on_message &->(msg : String) { chan.send(msg) }
        UserSocket.broadcast("message", "user_room:939", "msg:new", {"message" => "test"})

        msg = JSON.parse(chan.receive)
        msg["event"]?.should eq "message"
        msg["topic"]?.should eq "user_room:939"
        msg["subject"]?.should eq "msg:new"
        msg["payload"]["message"]?.should eq "test"

        client_socket.disconnect!
        http_server.close
      end
    end

    describe "#cookies" do
      it "responds to cookies" do
        _, client_socket = create_user_socket
        client_socket.responds_to?(:cookies).should eq true
      end
    end

    describe "#session" do
      it "responds to cookies" do
        _, client_socket = create_user_socket
        client_socket.responds_to?(:session).should eq true
      end

      it "sets a session value" do
        _, client_socket = create_user_socket
        client_socket.session["name"] = "David"
        client_socket.session["name"].should eq "David"
      end

      it "has a session id" do
        _, client_socket = create_user_socket
        client_socket.session.id.not_nil!.size.should eq 36
      end
    end

    describe "#on_connect" do
      it "should default to true" do
        _, client_socket = create_user_socket
        client_socket.on_connect.should be_true
      end
    end

    describe "#beat" do
      it "disconnects a socket whose flush raises IO::Error, without raising" do
        wire = BrokenPipeWire.new
        web_socket = server_web_socket(wire)
        client_socket = UserSocket.new(web_socket, create_context(HTTP::Request.new("GET", "/")))
        Amber::WebSockets::ClientSockets.add_client_socket(client_socket)
        client_socket.on_message({event: "join", topic: "user_room:dead_wire"}.to_json)
        Amber::WebSockets::Presence.has_socket?("user_room", client_socket.id).should be_true

        client_socket.beat

        Amber::WebSockets::ClientSockets.client_sockets.has_key?(client_socket.id).should be_false
        web_socket.closed?.should be_true
        wire.closed?.should be_true
        client_socket.test_field.count("on close #{client_socket.id}").should eq 1
        Amber::WebSockets::Presence.has_socket?("user_room", client_socket.id).should be_false
        client_socket.subscribed_to_topic?("user_room:dead_wire").should be_false
        Amber::WebSockets::ClientSockets.has_disconnected_connection?(client_socket.connection_id).should be_true
      ensure
        Amber::WebSockets::ClientSockets.clear_disconnected_connections
        Amber::WebSockets::Presence.reset
      end

      it "runs the disconnect cleanup once when the peer closed the socket first" do
        chan = Channel(String).new
        http_server, ws = create_socket_server
        client_socket = Amber::WebSockets::ClientSockets.client_sockets.values.first.as(UserSocket)
        ws.on_close &->(_code : HTTP::WebSocket::CloseCode, _msg : String) { chan.send("closed") }
        ws.close(HTTP::WebSocket::CloseCode::NormalClosure, "close")
        chan.receive
        # The client's own callback fires once it has sent its close frame;
        # the server's `on_close` runs when that frame arrives.
        50.times do
          break if Amber::WebSockets::ClientSockets.has_disconnected_connection?(client_socket.connection_id)
          sleep 10.milliseconds
        end

        client_socket.beat

        client_socket.test_field.count("on close #{client_socket.id}").should eq 1
        Amber::WebSockets::ClientSockets.client_sockets.has_key?(client_socket.id).should be_false
        Amber::WebSockets::ClientSockets.has_disconnected_connection?(client_socket.connection_id).should be_true
        http_server.close
      ensure
        Amber::WebSockets::ClientSockets.clear_disconnected_connections
      end

      it "runs the disconnect cleanup once when the peer's close follows a heartbeat disconnect" do
        chan = Channel(String).new
        http_server, ws = create_socket_server
        client_socket = Amber::WebSockets::ClientSockets.client_sockets.values.first.as(UserSocket)
        ws.on_close &->(_code : HTTP::WebSocket::CloseCode, _msg : String) { chan.send("closed") }

        client_socket.disconnect!
        chan.receive
        # The peer answers the close frame; the server's `on_close` then makes
        # the second cleanup attempt, which the latch turns away.
        100.times do
          break if client_socket.list_of_cleanup_attempts.size >= 2
          sleep 10.milliseconds
        end

        client_socket.list_of_cleanup_attempts.size.should eq 2
        client_socket.test_field.count("on close #{client_socket.id}").should eq 1
        http_server.close
      ensure
        Amber::WebSockets::ClientSockets.clear_disconnected_connections
      end
    end

    describe "#disconnect! during a slow on_disconnect" do
      it "ignores a join that arrives while the cleanup runs" do
        port_channel = Channel(Int32).new
        http_server = nil
        spawn do
          handler = Amber::WebSockets::Server.create_endpoint("/", SlowDisconnectSocket)
          http_server = server = HTTP::Server.new(handler)
          port_channel.send(server.bind_unused_port.port)
          server.listen
        end
        ws = HTTP::WebSocket.new("ws://127.0.0.1:#{port_channel.receive}")
        spawn { ws.run }

        server_socket = nil
        100.times do
          break if server_socket = Amber::WebSockets::ClientSockets.client_sockets.values.first?.try(&.as?(SlowDisconnectSocket))
          sleep 10.milliseconds
        end
        slow_socket = server_socket.should be_a(SlowDisconnectSocket)

        ws.send({event: "join", topic: "slow_room:1"}.to_json)
        100.times do
          break if Amber::WebSockets::Presence.has_socket?("slow_room", slow_socket.id)
          sleep 10.milliseconds
        end
        Amber::WebSockets::Presence.has_socket?("slow_room", slow_socket.id).should be_true

        # The heartbeat's no-pong path: the wire still works, and the peer
        # sends a join while `on_disconnect` sleeps.
        spawn { slow_socket.disconnect! }
        sleep 10.milliseconds
        begin
          ws.send({event: "join", topic: "slow_room:2"}.to_json)
        rescue IO::Error
          # The peer may already have answered the close frame.
        end
        100.times do
          break if Amber::WebSockets::ClientSockets.has_disconnected_connection?(slow_socket.connection_id)
          sleep 10.milliseconds
        end

        slow_socket.list_of_disconnects.size.should eq 1
        Amber::WebSockets::Presence.has_socket?("slow_room", slow_socket.id).should be_false
        slow_socket.subscribed_to_topic?("slow_room:1").should be_false
        slow_socket.subscribed_to_topic?("slow_room:2").should be_false
        http_server.try(&.close)
      ensure
        Amber::WebSockets::ClientSockets.clear_disconnected_connections
        Amber::WebSockets::Presence.reset
      end
    end

    describe "#disconnect!" do
      it "it should close the socket" do
        http_server, _ = create_socket_server
        client_socket = Amber::WebSockets::ClientSockets.client_sockets.values.first
        client_socket.disconnect!
        client_socket.socket.closed?.should be_true
        client_socket.disconnect!
        http_server.close
      end

      it "should remove the client socket from the ClientSockets list" do
        http_server, _ = create_socket_server
        client_socket = Amber::WebSockets::ClientSockets.client_sockets.values.first
        client_socket.disconnect!
        Amber::WebSockets::ClientSockets.client_sockets.keys.size.should eq 0
        client_socket.disconnect!
        http_server.close
      end
    end

    describe "#authorized?" do
      it "should equal on_connect" do
        _, client_socket = create_user_socket
        client_socket.authorized?.should eq client_socket.on_connect
      end
    end

    describe "#on_disconnect" do
      it "should get called on socket disconnect" do
        chan = Channel(String).new
        http_server, ws = create_socket_server
        client_socket = Amber::WebSockets::ClientSockets.client_sockets.values.first
        ws.on_close &->(_code : HTTP::WebSocket::CloseCode, _msg : String) { chan.send("closed") }
        ws.close(HTTP::WebSocket::CloseCode::NormalClosure, "close")

        chan.receive
        user_socket = client_socket.as(UserSocket)
        user_socket.test_field.size > 0 && user_socket.test_field.last.should eq "on close #{client_socket.id}"
        client_socket.disconnect!
        http_server.close
      end
    end

    context "#on_message" do
      describe "join event" do
        it "should add a subscription" do
          _, client_socket = create_user_socket
          client_socket.subscribed_to_topic?("user_room:123").should be_false
          client_socket.on_message({event: "join", topic: "user_room:123"}.to_json)
          client_socket.subscribed_to_topic?("user_room:123").should be_true
        end
      end

      describe "leave event" do
        it "should remove the subscription" do
          _, client_socket = create_user_socket
          client_socket.on_message({event: "join", topic: "user_room:123"}.to_json)
          client_socket.subscribed_to_topic?("user_room:123").should be_true
          client_socket.on_message({event: "leave", topic: "user_room:123"}.to_json)
          client_socket.subscribed_to_topic?("user_room:123").should be_false
        end
      end
    end
  end
end
