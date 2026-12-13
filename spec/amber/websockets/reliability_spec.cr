require "../../spec_helper"

module Amber::WebSockets
  # Uses the same channel class for both bindings so the first delivery
  # exercises the registration path for each topic.
  class ReliabilityChannel < Channel
    # Records the binding used for the delivery on the sending socket.
    # The abstract callback requires unrestricted parameters. Narrow the socket here.
    def handle_message(client_socket, msg) : Nil
      return unless client_socket.is_a?(ReliabilitySocket)
      if @topic_path == "ws_errors"
        raise IO::Error.new("channel delivery failed")
      end
      client_socket.list_of_events << @topic_path
    end

    # Records the original exception separately from the socket hook.
    def on_error(ex : Exception, client_socket : ClientSocket) : Nil
      if client_socket.is_a?(ReliabilitySocket)
        client_socket.list_of_events << "channel #{ex.class} #{ex.message}"
      end
    end
  end

  # Fails before installing the first listener on the controlled path.
  class RetryAdapter < Amber::Adapters::MemoryPubSubAdapter
    getter attempts = 0_u8

    # Matches the pub/sub adapter callback contract.
    def subscribe(topic : String, &block : (String, JSON::Any) -> Nil) : Nil
      if topic == "ws_retry"
        @attempts += 1_u8
        raise IO::Error.new("listener registration failed") if @attempts == 1_u8
      end
      super(topic, &block)
    end
  end

  # Keeps the controlled adapter's registration separate from other bindings.
  class RetryChannel < ReliabilityChannel
    # Records the whole application message at the callback boundary.
    def handle_message(client_socket, msg) : Nil
      if client_socket.is_a?(ReliabilitySocket)
        client_socket.list_of_events << msg.to_json
      end
    end
  end

  struct ReliabilitySocket < ClientSocket
    channel "ws_retry:*", RetryChannel
    channel "ws_errors:*", ReliabilityChannel
    channel "ws_chat:*", ReliabilityChannel
    channel "ws_dm:*", ReliabilityChannel

    getter list_of_events = [] of String

    # Records which part of message delivery failed.
    def handle_error(ex : Exception, context : String = "unknown") : Nil
      list_of_events << "#{context} #{ex.class} #{ex.message}"
    end

    # Records every disconnect independently of registry removal.
    def on_disconnect : Nil
      list_of_events << "disconnected"
    end
  end
end

module Amber
  describe Amber::WebSockets::ClientSocket do
    describe "#beat" do
      context "at the boundary: the third ping remains unanswered" do
        it "sends three control pings and starts disconnect cleanup" do
          wire = IO::Memory.new
          protocol = HTTP::WebSocket::Protocol.new(wire, sync_close: false)
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(protocol), create_context(HTTP::Request.new("GET", "/")))
          socket.beat
          socket.beat
          socket.socket.closed?.should be_false
          socket.beat
          socket.socket.closed?.should be_true
          wire.to_slice[0, 6].should eq Bytes[0x89, 0, 0x89, 0, 0x89, 0]
          socket.list_of_events.should eq ["disconnected"]
        end
      end

      context "just past the boundary: a write on the closed wire" do
        it "preserves the completed disconnect" do
          wire = IO::Memory.new
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(wire), create_context(HTTP::Request.new("GET", "/")))
          socket.disconnect!
          expect_raises(IO::Error, "Closed socket") { socket.socket.ping }
          socket.beat
          socket.socket.closed?.should be_true
          socket.list_of_events.should eq ["disconnected"]
        end
      end

      it "sends one empty PING and leaves the JSON message stream untouched (RFC 6455 §5.5.2)" do
        wire = IO::Memory.new
        protocol = HTTP::WebSocket::Protocol.new(wire, sync_close: false)
        socket = UserSocket.new(HTTP::WebSocket.new(protocol), create_context(HTTP::Request.new("GET", "/")))
        wire.to_slice.should be_empty
        socket.beat
        wire.to_slice.should eq Bytes[0x89, 0]
        socket.beat
        wire.to_slice.should eq Bytes[0x89, 0, 0x89, 0]
      end
    end
  end

  describe Amber::WebSockets::Channel do
    describe ".on_message" do
      it "delivers a message to its joined sender exactly once" do
        socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
        Amber::WebSockets::ClientSockets.add_client_socket(socket)
        begin
          socket.on_text_bytes(%({"event":"join","topic":"ws_chat:7"}).to_slice)
          socket.on_text_bytes(%({"event":"message","topic":"ws_chat:7","payload":{}}).to_slice)
          wait_until { socket.list_of_events.size >= 1 }
          socket.list_of_events.should eq ["ws_chat"]
        ensure
          socket.disconnect!
        end
      end

      context "at the boundary: two topic patterns share one channel class" do
        it "keeps both bindings through a repeated join and drops only the topic left" do
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          Amber::WebSockets::ClientSockets.add_client_socket(socket)
          begin
            socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
            socket.on_text_bytes(%({"event":"message","topic":"ws_chat:1","payload":{}}).to_slice)
            wait_until { socket.list_of_events.size >= 1 }
            socket.list_of_events.should eq ["ws_chat"]
            socket.on_text_bytes(%({"event":"join","topic":"ws_dm:1"}).to_slice)
            socket.on_text_bytes(%({"event":"join","topic":"ws_dm:1"}).to_slice)
            socket.on_text_bytes(%({"event":"message","topic":"ws_dm:1","payload":{}}).to_slice)
            wait_until { socket.list_of_events.size >= 2 }
            socket.list_of_events.should eq ["ws_chat", "ws_dm"]
            socket.on_text_bytes(%({"event":"leave","topic":"ws_chat:1"}).to_slice)
            socket.subscribed_to_topic?("ws_chat:1").should be_false
            socket.subscribed_to_topic?("ws_dm:1").should be_true
            socket.on_text_bytes(%({"event":"message","topic":"ws_dm:1","payload":{}}).to_slice)
            wait_until { socket.list_of_events.size >= 3 }
            socket.list_of_events.should eq ["ws_chat", "ws_dm", "ws_dm"]
          ensure
            socket.disconnect!
          end
        end
      end

      context "just past the boundary: the first listener registration fails" do
        it "retries on dispatch and shares one listener between two joined sockets" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          adapter = Amber::WebSockets::RetryAdapter.new
          first = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          second = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          Amber::WebSockets::ClientSockets.add_client_socket(first)
          Amber::WebSockets::ClientSockets.add_client_socket(second)
          begin
            server.adapter_based_pubsub = adapter
            join = %({"event":"join","topic":"ws_retry:1"})
            message = %({"event":"message","topic":"ws_retry:1","payload":{"text":"first"},"ref":"a"})
            next_message = %({"event":"message","topic":"ws_retry:1","payload":[1,true,null],"ref":"b"})
            first.on_text_bytes(join.to_slice)
            second.on_text_bytes(join.to_slice)
            adapter.attempts.should eq 0_u8
            adapter.subscriber_count("ws_retry").should eq 0_u8

            first.on_text_bytes(message.to_slice)
            adapter.attempts.should eq 1_u8
            adapter.subscriber_count("ws_retry").should eq 0_u8
            first.list_of_events.should eq ["channel IO::Error listener registration failed", "channel_message IO::Error listener registration failed"]
            first.subscribed_to_topic?("ws_retry:1").should be_true
            second.list_of_events.should be_empty

            first.on_text_bytes(message.to_slice)
            adapter.attempts.should eq 2_u8
            adapter.subscriber_count("ws_retry").should eq 1_u8
            wait_until { first.list_of_events.size >= 3_u8 }
            first.list_of_events.should eq ["channel IO::Error listener registration failed", "channel_message IO::Error listener registration failed", message]
            second.list_of_events.should be_empty

            second.on_text_bytes(next_message.to_slice)
            wait_until { !second.list_of_events.empty? }
            second.list_of_events.should eq [next_message]
            first.on_text_bytes(next_message.to_slice)
            wait_until { first.list_of_events.size >= 4_u8 }
            first.list_of_events.should eq ["channel IO::Error listener registration failed", "channel_message IO::Error listener registration failed", message, next_message]
            second.list_of_events.should eq [next_message]
            adapter.attempts.should eq 2_u8
            adapter.subscriber_count("ws_retry").should eq 1_u8
          ensure
            server.adapter_based_pubsub = previous
            first.disconnect!
            second.disconnect!
          end
        end
      end

      context "just past the boundary: a channel raises on delivery" do
        it "reports a delivery failure once to each hook and continues with the next message" do
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          Amber::WebSockets::ClientSockets.add_client_socket(socket)
          begin
            socket.on_text_bytes(%({"event":"join","topic":"ws_errors:1"}).to_slice)
            socket.list_of_events.should be_empty
            socket.on_text_bytes(%({"event":"message","topic":"ws_errors:1","payload":{}}).to_slice)
            wait_until { socket.list_of_events.size >= 2 }
            socket.list_of_events.should eq ["channel IO::Error channel delivery failed", "channel_message IO::Error channel delivery failed"]
            socket.on_text_bytes(%({"event":"join","topic":"ws_dm:1"}).to_slice)
            socket.on_text_bytes(%({"event":"message","topic":"ws_dm:1","payload":{}}).to_slice)
            wait_until { socket.list_of_events.size >= 3 }
            socket.list_of_events.should eq ["channel IO::Error channel delivery failed", "channel_message IO::Error channel delivery failed", "ws_dm"]
          ensure
            socket.disconnect!
          end
        end
      end
    end

    context "just past the boundary: a control frame with FIN clear (RFC 6455 §5.5)" do
      it "removes the joined socket and its presence and disconnects once" do
        server, peer = start_socket_server(Amber::WebSockets::ReliabilitySocket, run_client: false)
        begin
          socket = registered_server_socket(Amber::WebSockets::ReliabilitySocket)
          Amber::WebSockets::Presence.has_socket?("ws_chat", socket.id).should be_false
          peer.send(%({"event":"join","topic":"ws_chat:1"}))
          wait_until { Amber::WebSockets::Presence.has_socket?("ws_chat", socket.id) }
          Amber::WebSockets::Presence.has_socket?("ws_chat", socket.id).should be_true
          socket.list_of_events.should be_empty
          peer.@ws.send("p".to_slice, HTTP::WebSocket::Protocol::Opcode::PING, HTTP::WebSocket::Protocol::Flags::None)
          wait_until { socket.socket.closed? && !socket.list_of_events.empty? }
          socket.socket.closed?.should be_true
          Amber::WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should be_false
          Amber::WebSockets::Presence.has_socket?("ws_chat", socket.id).should be_false
          socket.list_of_events.should eq ["disconnected"]
        ensure
          peer.@ws.@io.close
          server.close
        end
      end
    end
  end
end
