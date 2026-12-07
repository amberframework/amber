require "../../spec_helper"
require "../../../src/amber/testing"

module WebSocketHelpersSpec
  extend Amber::Testing::WebSocketHelpers

  class EchoChannel < Amber::WebSockets::Channel
    # Passes the message as a Hash, so `rebroadcast!` sends it to the
    # subscribers of the message's own topic ("echo_room:lobby").
    def handle_message(client_socket, msg)
      rebroadcast!(msg.as_h)
    end
  end

  struct EchoSocket < Amber::WebSockets::ClientSocket
    channel "echo_room:*", EchoChannel
  end

  REGISTERED_PATH = "/ws_test_registered_echo"

  # Registers the echo socket route once. It runs inside each example rather
  # than at load time, because other spec files reset the router's socket
  # routes.
  def self.register_echo_socket_route : Nil
    return if socket_route_count(REGISTERED_PATH) > 0

    Amber::Server.router.draw :web do
      websocket REGISTERED_PATH, EchoSocket
    end
  end

  def self.socket_route_count(path : String) : Int32
    Amber::Server.router.socket_routes.count { |socket_route| socket_route[:path] == path }
  end

  # Waits up to two seconds for the server to deliver a message.
  def self.wait_for_message(test_socket : Amber::Testing::TestWebSocket) : Nil
    deadline = Time.instant + 2.seconds
    while test_socket.list_of_received_messages.empty? && Time.instant < deadline
      sleep 10.milliseconds
    end
  end

  describe Amber::Testing::TestWebSocket do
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
    end
  end

  describe Amber::Testing::TestWebSocket do
    describe "on a path with a registered socket route" do
      it "connects to the registered socket and receives its channel's messages" do
        register_echo_socket_route
        test_socket = Amber::Testing::TestWebSocket.new(REGISTERED_PATH)
        begin
          test_socket.send_json("join", "echo_room:lobby")
          test_socket.send_json("message", "echo_room:lobby", {"text" => "Hello!"})
          wait_for_message(test_socket)
          test_socket.list_of_received_messages.should_not be_empty
          test_socket.list_of_received_messages.first.should contain("Hello!")
        ensure
          test_socket.close
        end
      end

      it "leaves the app's socket routes as they were" do
        register_echo_socket_route
        test_socket = Amber::Testing::TestWebSocket.new(REGISTERED_PATH)
        test_socket.close
        socket_route_count(REGISTERED_PATH).should eq(1)
      end
    end

    describe "on a path with no socket route" do
      it "adds no socket route to the app's router" do
        test_socket = Amber::Testing::TestWebSocket.new("/ws_test_unregistered")
        test_socket.close
        socket_route_count("/ws_test_unregistered").should eq(0)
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
    end
  end
end
