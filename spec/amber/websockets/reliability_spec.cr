require "../../spec_helper"
require "../../support/websocket_token_decoder"

module Amber::WebSockets
  # Uses the same channel class for both bindings so the first delivery
  # exercises the registration path for each topic.
  class ReliabilityChannel < Channel
    # Records the binding used for the delivery on the sending socket.
    # The abstract callback requires unrestricted parameters. Narrow the socket here.
    def handle_message(client_socket, msg) : Nil
      return unless client_socket.is_a?(ReliabilitySocket)
      if @topic_path == "ws_errors" && client_socket.list_of_hook_errors.empty?
        raise client_socket.original_error
      end
      client_socket.list_of_events << @topic_path
    end

    # Records the original exception separately from the socket hook.
    def on_error(ex : Exception, client_socket : ClientSocket) : Nil
      if client_socket.is_a?(ReliabilitySocket)
        client_socket.list_of_hook_errors << ex
        client_socket.list_of_events << "channel #{ex.class} #{ex.message}"
        raise IO::Error.new("channel hook failed") if client_socket.list_of_throwing_hooks.includes?(:channel)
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

  # Delivers before publish returns so each assertion sees all callbacks.
  class InlineDeliveryAdapter < Amber::Adapters::MemoryPubSubAdapter
    # Uses the inherited listener registry and the public adapter signature.
    def publish(topic : String, sender_id : String, message : JSON::Any) : Nil
      get_subscribers(topic).each do |subscription|
        subscription.listener.call(sender_id, message)
      end
    end
  end

  struct ReliabilitySocket < ClientSocket
    channel "ws_retry:*", RetryChannel
    channel "ws_errors:*", ReliabilityChannel
    channel "ws_chat:*", ReliabilityChannel
    channel "ws_dm:*", ReliabilityChannel

    getter list_of_events = [] of String
    getter original_error = IO::Error.new("channel delivery failed")
    getter list_of_hook_errors = [] of Exception
    getter list_of_throwing_hooks = [] of Symbol

    # Uses a custom decoder through the same socket entry point as an app.
    def self.decoder : Decoders::Decoder
      TokenDecoder.new
    end

    # Records which part of message delivery failed.
    def handle_error(ex : Exception, context : String = "unknown") : Nil
      list_of_hook_errors << ex
      list_of_events << "#{context} #{ex.class} #{ex.message}"
      raise IO::Error.new("socket hook failed") if list_of_throwing_hooks.includes?(:socket)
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
          wait_until { socket.list_of_events.size >= 1_u8 }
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
            wait_until { socket.list_of_events.size >= 1_u8 }
            socket.list_of_events.should eq ["ws_chat"]
            socket.on_text_bytes(%({"event":"join","topic":"ws_dm:1"}).to_slice)
            socket.on_text_bytes(%({"event":"join","topic":"ws_dm:1"}).to_slice)
            socket.on_text_bytes(%({"event":"message","topic":"ws_dm:1","payload":{}}).to_slice)
            wait_until { socket.list_of_events.size >= 2_u8 }
            socket.list_of_events.should eq ["ws_chat", "ws_dm"]
            socket.on_text_bytes(%({"event":"leave","topic":"ws_chat:1"}).to_slice)
            socket.subscribed_to_topic?("ws_chat:1").should be_false
            socket.subscribed_to_topic?("ws_dm:1").should be_true
            socket.on_text_bytes(%({"event":"message","topic":"ws_dm:1","payload":{}}).to_slice)
            wait_until { socket.list_of_events.size >= 3_u8 }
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

      context "at the boundary: the server replaces and restores the adapter" do
        it "registers both paths exactly once on each adapter and ignores a departed topic" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          first = Amber::WebSockets::InlineDeliveryAdapter.new
          second = Amber::WebSockets::InlineDeliveryAdapter.new
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          Amber::WebSockets::ClientSockets.add_client_socket(socket)
          begin
            server.adapter_based_pubsub = first
            chat = %({"event":"message","topic":"ws_chat:1"}).to_slice
            direct = %({"event":"message","topic":"ws_dm:1"}).to_slice
            socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
            socket.on_text_bytes(%({"event":"join","topic":"ws_dm:1"}).to_slice)
            first.subscriber_count("ws_chat").should eq 0_u8
            socket.on_text_bytes(chat)
            first.subscriber_count("ws_chat").should eq 1_u8
            first.subscriber_count("ws_dm").should eq 0_u8
            socket.list_of_events.should eq ["ws_chat"]

            server.adapter_based_pubsub = second
            second.subscriber_count("ws_chat").should eq 0_u8
            second.subscriber_count("ws_dm").should eq 0_u8
            socket.on_text_bytes(direct)
            second.subscriber_count("ws_dm").should eq 1_u8
            socket.on_text_bytes(chat)
            second.subscriber_count("ws_chat").should eq 1_u8
            socket.list_of_events.should eq ["ws_chat", "ws_dm", "ws_chat"]

            server.adapter_based_pubsub = first
            socket.on_text_bytes(chat)
            socket.on_text_bytes(direct)
            first.subscriber_count("ws_chat").should eq 1_u8
            first.subscriber_count("ws_dm").should eq 1_u8
            socket.list_of_events.should eq ["ws_chat", "ws_dm", "ws_chat", "ws_chat", "ws_dm"]

            socket.on_text_bytes(%({"event":"leave","topic":"ws_chat:1"}).to_slice)
            socket.on_text_bytes(chat)
            socket.list_of_events.should eq ["ws_chat", "ws_dm", "ws_chat", "ws_chat", "ws_dm"]
            socket.on_text_bytes(direct)
            socket.list_of_events.should eq ["ws_chat", "ws_dm", "ws_chat", "ws_chat", "ws_dm", "ws_dm"]
          ensure
            server.adapter_based_pubsub = previous
            socket.disconnect!
          end
        end

        it "preserves opaque fields from the configured decoder at the adapter boundary" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          Amber::WebSockets::ClientSockets.add_client_socket(socket)
          begin
            server.adapter_based_pubsub = Amber::WebSockets::InlineDeliveryAdapter.new
            socket.on_text_bytes("deliver-token".to_slice)
            socket.list_of_events.should be_empty
            socket.on_text_bytes(%({"event":"join","topic":"ws_retry:1"}).to_slice)
            socket.on_text_bytes("deliver-token".to_slice)
            socket.list_of_events.should eq [%({"event":"message","topic":"ws_retry:1","payload":[null,{"custom":true}],"ref":"token"})]
          ensure
            server.adapter_based_pubsub = previous
            socket.disconnect!
          end
        end
      end

      context "just past the boundary: an incomplete message envelope" do
        it "ignores an absent event and reports a missing message topic exactly once" do
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          Amber::WebSockets::ClientSockets.add_client_socket(socket)
          begin
            socket.on_text_bytes(%({"topic":"ws_chat:1"}).to_slice)
            socket.list_of_events.should be_empty
            socket.on_text_bytes(%({"event":"message"}).to_slice)
            socket.list_of_events.should eq [%<channel_message KeyError Missing hash key: "topic">]
            socket.list_of_hook_errors.size.should eq 1_u8
            socket.list_of_hook_errors.first.should be_a(KeyError)
          ensure
            socket.disconnect!
          end
        end
      end

      context "just past the boundary: an error hook raises during synchronous delivery" do
        {:channel, :socket}.each do |hook|
          it "isolates a failed #{hook} hook, preserves identity and delivers the next message on the same binding" do
            server = Amber::Server.instance
            previous = server.adapter_based_pubsub
            socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
            Amber::WebSockets::ClientSockets.add_client_socket(socket)
            begin
              server.adapter_based_pubsub = Amber::WebSockets::InlineDeliveryAdapter.new
              socket.list_of_throwing_hooks << hook
              socket.on_text_bytes(%({"event":"join","topic":"ws_errors:1"}).to_slice)
              message = %({"event":"message","topic":"ws_errors:1"}).to_slice
              socket.list_of_hook_errors.should be_empty
              socket.on_text_bytes(message)
              socket.list_of_events.should eq ["channel IO::Error channel delivery failed", "channel_message IO::Error channel delivery failed"]
              socket.list_of_hook_errors.size.should eq 2_u8
              socket.list_of_hook_errors.first.same?(socket.original_error).should be_true
              socket.list_of_hook_errors.last.same?(socket.original_error).should be_true
              socket.on_text_bytes(message)
              socket.list_of_events.should eq ["channel IO::Error channel delivery failed", "channel_message IO::Error channel delivery failed", "ws_errors"]
              socket.list_of_hook_errors.size.should eq 2_u8
            ensure
              server.adapter_based_pubsub = previous
              socket.disconnect!
            end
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
            wait_until { socket.list_of_events.size >= 2_u8 }
            socket.list_of_hook_errors.size.should eq 2_u8
            socket.list_of_hook_errors.first.same?(socket.original_error).should be_true
            socket.list_of_hook_errors.last.same?(socket.original_error).should be_true
            socket.list_of_events.should eq ["channel IO::Error channel delivery failed", "channel_message IO::Error channel delivery failed"]
            socket.on_text_bytes(%({"event":"join","topic":"ws_dm:1"}).to_slice)
            socket.on_text_bytes(%({"event":"message","topic":"ws_dm:1","payload":{}}).to_slice)
            wait_until { socket.list_of_events.size >= 3_u8 }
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
