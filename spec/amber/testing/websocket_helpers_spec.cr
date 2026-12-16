require "../../spec_helper"
require "../../../src/amber/testing"

module WebSocketHelpersSpec
  extend Amber::Testing::WebSocketHelpers

  class EchoTestChannel < Amber::WebSockets::Channel
    def handle_joined(client_socket, message)
    end

    def handle_message(client_socket, msg)
      topic = msg["topic"]?.try(&.as_s) || @topic_path
      rebroadcast!(msg["payload"]? || msg, topic: topic)
    end

    def handle_leave(client_socket)
    end
  end

  struct EchoTestSocket < Amber::WebSockets::ClientSocket
    channel "t1570_chat:*", EchoTestChannel

    def on_connect : Bool
      true
    end
  end

  struct QueryAllowConstraint
    include Amber::Router::Constraint

    def matches?(request : HTTP::Request) : Bool
      request.query_params["allow"]? == "1"
    end
  end

  class RefusedHandshakeProbeSocket < Amber::Testing::TestWebSocket
    @captured_servers : Array(HTTP::Server)
    @captured_ports : Array(Int32)

    def initialize(path : String, @captured_servers : Array(HTTP::Server), @captured_ports : Array(Int32))
      super(path)
    end

    private def start_server(handler : HTTP::Handler) : Nil
      super
      if server = @server
        @captured_servers << server
        @captured_ports << @port
      end
    end
  end

  describe Amber::Testing::TestWebSocket do
    describe ".new" do
      it "uses the registered socket handler for a configured WebSocket route" do
        original_routes = Amber::Server.router.socket_routes.dup
        begin
          Amber::Server.configure do
            routes :web do
              websocket "/ws_t1570_registered", EchoTestSocket
            end
          end

          route_count_after_config = Amber::Server.router.socket_routes.size
          test_socket = Amber::Testing::TestWebSocket.new("/ws_t1570_registered")
          begin
            test_socket.send_json("join", "t1570_chat:lobby")
            test_socket.send_json("message", "t1570_chat:lobby", {"text" => "Hello!"})
            test_socket.list_of_received_messages.any?(&.includes?("Hello!")).should be_true
            Amber::Server.router.socket_routes.size.should eq(route_count_after_config)
          ensure
            test_socket.close
          end
        ensure
          Amber::Server.router.socket_routes = original_routes
        end
      end

      it "applies route constraints through Amber::Server.handler on registered socket routes" do
        original_routes = Amber::Server.router.socket_routes.dup
        begin
          Amber::Server.configure do
            routes :web do
              constraint(QueryAllowConstraint.new) do
                websocket "/ws_t1570_constrained", EchoTestSocket
              end
            end
          end

          allowed = Amber::Testing::TestWebSocket.new("/ws_t1570_constrained?allow=1")
          begin
            allowed.send_json("join", "t1570_chat:constrained")
            allowed.send_json("message", "t1570_chat:constrained", {"text" => "permitted"})
            allowed.list_of_received_messages.any?(&.includes?("permitted")).should be_true
          ensure
            allowed.close
          end

          expect_raises(Socket::Error, "Handshake got denied. Status code was 404.") do
            Amber::Testing::TestWebSocket.new("/ws_t1570_constrained?allow=0")
          end
        ensure
          Amber::Server.router.socket_routes = original_routes
        end
      end

      context "at the boundary: path without a leading slash" do
        it "normalizes the path for route lookup and client handshake" do
          original_routes = Amber::Server.router.socket_routes.dup
          begin
            Amber::Server.configure do
              routes :web do
                websocket "/ws_t1570_no_slash", EchoTestSocket
              end
            end

            route_count_after_config = Amber::Server.router.socket_routes.size
            test_socket = Amber::Testing::TestWebSocket.new("ws_t1570_no_slash")
            begin
              test_socket.send_json("join", "t1570_chat:noslash")
              test_socket.send_json("message", "t1570_chat:noslash", {"text" => "leading slash optional"})
              test_socket.list_of_received_messages.any?(&.includes?("leading slash optional")).should be_true
              Amber::Server.router.socket_routes.size.should eq(route_count_after_config)
            ensure
              test_socket.close
            end
          ensure
            Amber::Server.router.socket_routes = original_routes
          end
        end
      end

      context "at the boundary: unregistered path without polluting global router" do
        it "connects using the fallback socket without appending to Amber::Server.router.socket_routes" do
          before_count = Amber::Server.router.socket_routes.size
          test_socket = Amber::Testing::TestWebSocket.new("/ws_t1570_unregistered")
          begin
            Amber::Server.router.socket_routes.size.should eq(before_count)
          ensure
            test_socket.close
          end
        end
      end

      context "just past the boundary: refused handshake closes the test server" do
        it "closes the listening test server when the handshake is rejected" do
          original_routes = Amber::Server.router.socket_routes.dup
          captured_servers = [] of HTTP::Server
          captured_ports = [] of Int32
          begin
            Amber::Server.configure do
              routes :web do
                constraint(QueryAllowConstraint.new) do
                  websocket "/ws_t1570_refused_close", EchoTestSocket
                end
              end
            end

            expect_raises(Socket::Error, "Handshake got denied. Status code was 404.") do
              RefusedHandshakeProbeSocket.new("/ws_t1570_refused_close?allow=0", captured_servers, captured_ports)
            end

            captured_servers.size.should eq(1)
            captured_servers.first.closed?.should be_true
            expect_raises(Socket::ConnectError, "Error connecting to '127.0.0.1:#{captured_ports.first}': Connection refused") do
              TCPSocket.new("127.0.0.1", captured_ports.first)
            end
          ensure
            captured_servers.each { |server| server.close unless server.closed? }
            Amber::Server.router.socket_routes = original_routes
          end
        end
      end

      context "just past the boundary: sending on a closed socket" do
        it "raises when attempting to send after close" do
          test_socket = Amber::Testing::TestWebSocket.new("/ws_t1570_closed")
          test_socket.close
          expect_raises(Exception, "Cannot send on a closed socket") do
            test_socket.send("blocked")
          end
        end
      end
    end

    describe "#list_of_received_messages" do
      it "returns messages delivered by the channel" do
        original_routes = Amber::Server.router.socket_routes.dup
        begin
          Amber::Server.configure do
            routes :web do
              websocket "/ws_t1570_recv_list", EchoTestSocket
            end
          end

          test_socket = Amber::Testing::TestWebSocket.new("/ws_t1570_recv_list")
          begin
            test_socket.send_json("join", "t1570_chat:room1")
            test_socket.send_json("message", "t1570_chat:room1", {"text" => "ping"})
            test_socket.list_of_received_messages.any?(&.includes?("ping")).should be_true
          ensure
            test_socket.close
          end
        ensure
          Amber::Server.router.socket_routes = original_routes
        end
      end

      context "at the boundary: before any message is received" do
        it "returns an empty list" do
          test_socket = Amber::Testing::TestWebSocket.new("/ws_t1570_empty_recv")
          begin
            test_socket.list_of_received_messages.should be_empty
          ensure
            test_socket.close
          end
        end
      end

      context "just past the boundary: mutating the returned snapshot" do
        it "does not corrupt the internal received messages buffer" do
          test_socket = Amber::Testing::TestWebSocket.new("/ws_t1570_snapshot")
          begin
            snapshot = test_socket.list_of_received_messages
            snapshot << "tampered"
            test_socket.list_of_received_messages.should be_empty
          ensure
            test_socket.close
          end
        end
      end
    end
    describe "#send" do
      it "tracks sent messages" do
        test_socket = Amber::Testing::TestWebSocket.new("/ws_test_send")
        test_socket.send("hello")
        test_socket.list_of_sent_messages.size.should eq(1)
        test_socket.list_of_sent_messages.first.should eq("hello")
        test_socket.close
      end
    end

    describe "#send_json" do
      it "sends a JSON formatted message" do
        test_socket = Amber::Testing::TestWebSocket.new("/ws_test_json")
        test_socket.send_json("join", "room:lobby", {"user" => "Alice"})
        test_socket.list_of_sent_messages.size.should eq(1)
        message = JSON.parse(test_socket.list_of_sent_messages.first)
        message["event"].as_s.should eq("join")
        message["topic"].as_s.should eq("room:lobby")
        test_socket.close
      end
    end

    describe "#close" do
      it "marks the socket as closed" do
        test_socket = Amber::Testing::TestWebSocket.new("/ws_test_close")
        test_socket.is_closed?.should be_false
        test_socket.close
        test_socket.is_closed?.should be_true
      end

      it "prevents sending after close" do
        test_socket = Amber::Testing::TestWebSocket.new("/ws_test_no_send")
        test_socket.close
        expect_raises(Exception, "Cannot send on a closed socket") do
          test_socket.send("should fail")
        end
      end
    end

    describe "#receive" do
      it "returns nil when no messages received" do
        test_socket = Amber::Testing::TestWebSocket.new("/ws_test_no_recv")
        test_socket.receive.should be_nil
        test_socket.close
      end

      context "at the boundary: after a channel rebroadcasts a message" do
        it "returns the latest received message" do
          original_routes = Amber::Server.router.socket_routes.dup
          begin
            Amber::Server.configure do
              routes :web do
                websocket "/ws_t1570_receive", EchoTestSocket
              end
            end

            test_socket = Amber::Testing::TestWebSocket.new("/ws_t1570_receive")
            begin
              test_socket.send_json("join", "t1570_chat:room2")
              test_socket.send_json("message", "t1570_chat:room2", {"text" => "latest"})
              received = test_socket.receive
              received.should_not be_nil
              received.to_s.should contain("latest")
            ensure
              test_socket.close
            end
          ensure
            Amber::Server.router.socket_routes = original_routes
          end
        end
      end

      context "just past the boundary: before any server broadcast" do
        it "returns nil rather than raising" do
          test_socket = Amber::Testing::TestWebSocket.new("/ws_t1570_receive_nil")
          begin
            test_socket.receive.should be_nil
          ensure
            test_socket.close
          end
        end
      end
    end
  end

  describe Amber::Testing::WebSocketHelpers do
    describe "#create_test_socket" do
      it "creates a test socket connected to the given path" do
        test_socket = WebSocketHelpersSpec.create_test_socket("/ws_test_helper")
        test_socket.should be_a(Amber::Testing::TestWebSocket)
        test_socket.is_closed?.should be_false
        test_socket.close
      end

      context "at the boundary: explicit socket class without prior route registration" do
        it "mounts the provided socket class without mutating Amber::Server.router.socket_routes" do
          before_count = Amber::Server.router.socket_routes.size
          test_socket = WebSocketHelpersSpec.create_test_socket("/ws_t1570_explicit?token=ok", EchoTestSocket)
          begin
            Amber::Server.router.socket_routes.size.should eq(before_count)
            test_socket.send_json("join", "t1570_chat:direct")
            test_socket.send_json("message", "t1570_chat:direct", {"text" => "direct hello"})
            test_socket.list_of_received_messages.any?(&.includes?("direct hello")).should be_true
          ensure
            test_socket.close
          end
        end
      end

      context "just past the boundary: sending after closing the created socket" do
        it "raises when attempting to send after close" do
          test_socket = WebSocketHelpersSpec.create_test_socket("/ws_t1570_helper_closed")
          test_socket.close
          expect_raises(Exception, "Cannot send on a closed socket") do
            test_socket.send("blocked")
          end
        end
      end
    end
  end
end
