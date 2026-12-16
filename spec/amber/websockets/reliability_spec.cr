require "../../spec_helper"
require "../../support/websocket_token_decoder"
require "log/spec"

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

    # Fails on one binding so the next membership still needs cleanup.
    def handle_leave(client_socket : ClientSocket) : Nil
      if client_socket.is_a?(ReliabilitySocket)
        client_socket.during_leave.call
      end
      raise IO::Error.new("channel leave failed") if @topic_path == "ws_leave"
    end

    # Records the original exception separately from the socket hook.
    def on_error(ex : Exception, client_socket : ClientSocket) : Nil
      if client_socket.is_a?(ReliabilitySocket)
        client_socket.list_of_hook_errors << ex
        client_socket.list_of_events << "channel #{ex.class} #{ex.message}"
        client_socket.during_error.call
        raise IO::Error.new("channel hook failed") if client_socket.list_of_throwing_hooks.includes?(:channel)
      end
    end
  end

  # Fails before installing the first listener on the controlled path.
  class RetryAdapter < Amber::Adapters::MemoryPubSubAdapter
    getter attempts = 0_u8

    # Matches the pub/sub adapter callback contract.
    def subscribe(topic : String, &block : (String, Message) -> Nil) : Nil
      if topic == "ws_retry"
        @attempts += 1_u8
        raise IO::Error.new("listener registration failed") if @attempts == 1_u8
      end
      super(topic, &block)
    end
  end

  # Keeps the controlled adapter's registration separate from other bindings.
  class RetryChannel < ReliabilityChannel
    # Records the original application payload separately from messages.
    def handle_joined(client_socket : ClientSocket, message : Message) : Nil
      if client_socket.is_a?(ReliabilitySocket)
        client_socket.list_of_joins << message.to_json
      end
    end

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
    def publish(topic : String, sender_id : String, message : Message) : Nil
      get_subscribers(topic).each do |subscription|
        subscription.listener.call(sender_id, message)
      end
    end
  end

  # Calls the installer synchronously during the first subscription.
  class RecursiveAdapter < InlineDeliveryAdapter
    getter attempts = 0_u8

    # Checks the in-progress key while the outside installer owns the lock.
    def subscribe(topic : String, &block : (String, Message) -> Nil) : Nil
      @attempts += 1_u8
      if attempts == 1_u8
        register_channel_once(ReliabilityChannel, topic) do
          super(topic, &block)
        end
      end
      super(topic, &block)
    end
  end

  # Implements the public adapter contract directly. Storage delegates to
  # the synchronous test adapter and has a separate registration lifetime.
  class DirectAdapter < Amber::Adapters::PubSubAdapter
    getter storage = InlineDeliveryAdapter.new

    # Delivers the application value unchanged.
    def publish(topic : String, sender_id : String, message : Message) : Nil
      storage.publish(topic, sender_id, message)
    end

    # Installs a listener using the existing public contract.
    def subscribe(topic : String, &block : (String, Message) -> Nil) : Nil
      storage.subscribe(topic, &block)
    end

    # Removes one path.
    def unsubscribe(topic : String) : Nil
      storage.unsubscribe(topic)
    end

    # Exercises adapters that delegate full removal to single removals.
    def unsubscribe_all : Nil
      storage.active_topics.each { |topic| unsubscribe(topic) }
    end

    # Removes every remaining path.
    def close : Nil
      remove_all_channel_listeners
    end
  end

  # Counts entry into the backend independently of registration ownership.
  class CountingDirectAdapter < DirectAdapter
    getter attempts = 0_u8

    # Every call reaches the backing store, including any stale candidate.
    def subscribe(topic : String, &block : (String, Message) -> Nil) : Nil
      @attempts += 1_u8
      super(topic, &block)
    end
  end

  # Uses only the public atomic subscribe interface and tries a recursive
  # removal before its first physical subscription.
  class AtomicRemovalAdapter < DirectAdapter
    property? clears_all = false
    getter attempts = 0_u8

    # A refused removal propagates before this backend stores a listener.
    def subscribe(topic : String, &block : (String, Message) -> Nil) : Nil
      @attempts += 1_u8
      if attempts == 1_u8
        clears_all? ? remove_all_channel_listeners : remove_channel_listeners(topic)
      end
      super(topic, &block)
    end
  end

  # Registers selective undo and replaces the pending listener synchronously.
  class ReplacingDirectAdapter < DirectAdapter
    @first = true

    # Delegates physical subscription and its undo to the backing store.
    def install_channel_listener(path : String, registration : ChannelBindings::Registration, &listener : String, Message -> Nil) : Nil
      storage.install_channel_listener(path, registration, &listener)
      return unless @first
      @first = false
      remove_channel_listeners(path)
      register_channel_once(ReliabilityChannel, path) do |replacement|
        install_channel_listener(path, replacement) do |sender_id, message|
          ReliabilityChannel.on_message(path, sender_id, message) if replacement.active?
        end
      end
    end
  end

  # Reports a separate error while undoing a failed or retired installation.
  class FailedRollbackAdapter < DirectAdapter
    property? retires = false
    getter original = IO::Error.new("installation refused")
    getter secondary = IO::Error.new("undo failed")
    getter undos = 0_u8

    # A retry uses the ordinary atomic installation path.
    def install_channel_listener(path : String, registration : ChannelBindings::Registration, &listener : String, Message -> Nil) : Nil
      return super(path, registration, &listener) unless undos == 0_u8
      registration.on_rollback do
        @undos += 1_u8
        raise secondary
      end
      raise original unless retires?
      remove_channel_listeners(path)
    end
  end

  # Models failure on either side of the backend's local removal.
  class FailedRemovalAdapter < DirectAdapter
    property? removes_first = false
    getter failure = IO::Error.new("backend removal failed")

    # Leaves the unrelated path alone.
    def unsubscribe(topic : String) : Nil
      storage.unsubscribe(topic) if removes_first?
      raise failure
    end

    # Clears every local path before a late error.
    def unsubscribe_all : Nil
      storage.unsubscribe_all if removes_first?
      raise failure
    end
  end

  # Satisfies the abstract contract with an unrestricted removal parameter,
  # as application adapters may.
  class UnrestrictedRemovalAdapter < Amber::Adapters::PubSubAdapter
    getter storage = InlineDeliveryAdapter.new
    getter list_of_removed_paths = [] of String?

    # Delivers the application value unchanged.
    def publish(topic : String, sender_id : String, message : Message) : Nil
      storage.publish(topic, sender_id, message)
    end

    # Installs a listener using the existing public contract.
    def subscribe(topic : String, &block : (String, Message) -> Nil) : Nil
      storage.subscribe(topic, &block)
    end

    # Records every removal, including a nil path the backend ignores.
    def unsubscribe(topic) : Nil
      list_of_removed_paths << topic
      storage.unsubscribe(topic) if topic.is_a?(String)
    end

    # Removes every remaining path.
    def unsubscribe_all : Nil
      list_of_removed_paths << "*"
      storage.unsubscribe_all
    end

    # Removes every remaining path.
    def close : Nil
      remove_all_channel_listeners
    end
  end

  # Retires the in-progress binding before its first physical subscription.
  class RetiringAdapter < InlineDeliveryAdapter
    property? replaces = false
    getter list_of_calls = [] of String
    @retired = false

    # Allows a replacement subscription to finish before the original returns.
    def subscribe(topic : String, &block : (String, Message) -> Nil) : Nil
      if topic == "ws_chat" && !@retired
        @retired = true
        remove_channel_listeners(topic)
        if replaces?
          register_channel_once(ReliabilityChannel, topic) do |replacement|
            install_channel_listener(topic, replacement) { |sender, _| list_of_calls << "replacement #{sender}" }
          end
        end
      end
      super(topic, &block)
    end
  end

  # Holds a publication until the spec has changed the live membership.
  class QueuedDeliveryAdapter < InlineDeliveryAdapter
    @release : Proc(Nil) = -> { nil }

    # Captures the listeners in the same order as the memory adapter.
    def publish(topic : String, sender_id : String, message : Message) : Nil
      listeners = get_subscribers(topic)
      @release = -> {
        listeners.each(&.listener.call(sender_id, message))
        nil
      }
    end

    # Runs the queued callbacks on the calling fiber.
    def deliver : Nil
      @release.call
    end
  end

  # Pauses the first installation after the callback enters the registry.
  class InterruptedAdapter < InlineDeliveryAdapter
    getter attempts = 0_u8
    property? interrupting = true
    getter resume = ::Channel(Nil).new(1_u8.to_i32)
    getter failure = IO::Error.new("failed after installing listener")

    # Retries use the same adapter and a fresh callback.
    def subscribe(topic : String, &block : (String, Message) -> Nil) : Nil
      super(topic, &block)
      return unless interrupting?
      @attempts += 1_u8
      return unless @attempts == 1_u8
      resume.receive
      raise failure
    end
  end

  # A different channel class sharing the path used by ReliabilityChannel.
  class AlternateChannel < Channel
    # A wrong listener would appear on the original socket's trace.
    def handle_message(client_socket, msg) : Nil
      if client_socket.is_a?(AlternateSocket) || client_socket.is_a?(ReliabilitySocket)
        client_socket.list_of_events << "alternate"
      end
    end
  end

  struct AlternateSocket < ClientSocket
    channel "ws_chat:*", AlternateChannel
    getter list_of_events = [] of String
    getter list_of_failures = [] of Exception

    # Exposes the original error and the context reported by dispatch.
    def handle_error(ex : Exception, context : String = "unknown") : Nil
      list_of_failures << ex
      list_of_events << context
    end
  end

  struct ReliabilitySocket < ClientSocket
    channel "ws_retry:*", RetryChannel
    channel "ws_errors:*", ReliabilityChannel
    channel "ws_leave:*", ReliabilityChannel
    channel "ws_chat:*", ReliabilityChannel
    channel "ws_dm:*", ReliabilityChannel

    getter list_of_events = [] of String
    getter original_error = IO::Error.new("channel delivery failed")
    getter list_of_joins = [] of String
    getter list_of_hook_errors = [] of Exception
    getter list_of_throwing_hooks = [] of Symbol
    property during_error : Proc(Nil) = -> { nil }
    property during_leave : Proc(Nil) = -> { nil }

    # Routes with Amber's default decoder instead of the custom one.
    class_property? uses_default_decoder : Bool = false

    # Uses a custom decoder through the same socket entry point as an app,
    # or the default one while `uses_default_decoder?`.
    def self.decoder : Decoders::Decoder
      uses_default_decoder? ? Decoders::JsonDecoder.new : TokenDecoder.new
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

      context "at the boundary: only a live channel binding can receive a publication" do
        {false, true}.each do |replaces|
          it "refuses a retired reservation before entering the atomic backend (replacement: #{replaces})" do
            adapter = Amber::WebSockets::CountingDirectAdapter.new
            calls = [] of String
            binding = WebSockets::ReliabilityChannel
            payload = WebSockets::Decoders::JsonDecoder.new.decode(%({"topic":"room:1"}))
            adapter.storage.subscribe("other") { |_, _| calls << "other" }
            failure = expect_raises(IO::Error, "WebSocket listener installation retired for room") do
              adapter.register_channel_once(binding, "room") do |pending|
                pending.active?.should be_false
                adapter.storage.subscriber_count("room").should eq 0_u8
                adapter.remove_channel_listeners("room")
                pending.active?.should be_false
                adapter.attempts.should eq 0_u8
                adapter.storage.subscriber_count("room").should eq 0_u8
                if replaces
                  adapter.register_channel_once(binding, "room") do |replacement|
                    adapter.install_channel_listener("room", replacement) { |_, _| calls << "replacement" }
                  end
                  pending.active?.should be_false
                  adapter.attempts.should eq 1_u8
                  adapter.storage.subscriber_count("room").should eq 1_u8
                end
                adapter.install_channel_listener("room", pending) { |_, _| calls << "retired" }
              end
            end
            failure.message.should eq "WebSocket listener installation retired for room"
            expected = replaces ? 1_u8 : 0_u8
            adapter.attempts.should eq expected
            adapter.storage.subscriber_count("room").should eq expected
            adapter.storage.subscriber_count("other").should eq 1_u8
            adapter.publish("room", "id", payload)
            adapter.publish("other", "id", payload)
            calls.should eq(replaces ? ["replacement", "other"] : ["other"])
            calls.clear
            adapter.register_channel_once(binding, "room") do |retry_registration|
              adapter.install_channel_listener("room", retry_registration) { |_, _| calls << "retry" }
            end
            adapter.attempts.should eq 1_u8
            adapter.storage.subscriber_count("room").should eq 1_u8
            adapter.publish("room", "id", payload)
            calls.should eq(replaces ? ["replacement"] : ["retry"])
            adapter.remove_all_channel_listeners
            adapter.storage.active_topics.should be_empty
          end
        end

        {false, true}.each do |clears_all|
          it "refuses reentrant removal by an atomic adapter before storage changes (all: #{clears_all})" do
            adapter = Amber::WebSockets::AtomicRemovalAdapter.new
            adapter.clears_all = clears_all
            calls = [] of String
            adapter.storage.subscribe("other") { |_, _| calls << "other" }
            failure = expect_raises(IO::Error) do
              adapter.register_channel_once(WebSockets::ReliabilityChannel, "room") do |registration|
                adapter.install_channel_listener("room", registration) { |_, _| calls << "retired" }
              end
            end
            failure.message.should eq "Cannot remove room during atomic WebSocket listener installation"
            adapter.storage.subscriber_count("room").should eq 0_u8
            adapter.storage.subscriber_count("other").should eq 1_u8
            adapter.register_channel_once(WebSockets::ReliabilityChannel, "room") do |registration|
              adapter.install_channel_listener("room", registration) { |_, _| calls << "retry" }
            end
            adapter.storage.subscriber_count("room").should eq 1_u8
            payload = WebSockets::Decoders::JsonDecoder.new.decode(%({"topic":"room:1"}))
            adapter.publish("room", "id", payload)
            adapter.publish("other", "id", payload)
            calls.should eq ["retry", "other"]
            adapter.remove_all_channel_listeners
            adapter.storage.active_topics.should be_empty
          end
        end

        it "preserves a committed replacement and unrelated listeners in a direct adapter" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          adapter = Amber::WebSockets::ReplacingDirectAdapter.new
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          WebSockets::ClientSockets.add_client_socket(socket)
          begin
            server.adapter_based_pubsub = adapter
            adapter.storage.subscribe("other") { |_, _| nil }
            socket.on_text_bytes(%({"event":"join","topic":"ws_chat:direct"}).to_slice)
            message = %({"event":"message","topic":"ws_chat:direct"}).to_slice
            socket.on_text_bytes(message)
            socket.list_of_hook_errors.size.should eq 2_u8
            socket.list_of_hook_errors.first.message.should eq "WebSocket listener installation retired for ws_chat"
            socket.list_of_hook_errors.last.should be socket.list_of_hook_errors.first
            socket.list_of_events.clear
            adapter.storage.subscriber_count("other").should eq 1_u8
            adapter.storage.subscriber_count("ws_chat").should eq 1_u8
            socket.on_text_bytes(message)
            socket.list_of_events.should eq ["ws_chat"]
            adapter.storage.subscriber_count("ws_chat").should eq 1_u8
          ensure
            server.adapter_based_pubsub = previous
            socket.disconnect!
          end
        end

        {false, true}.each do |retires|
          it "reports a rollback failure separately from the original adapter error (retired: #{retires})" do
            server = Amber::Server.instance
            previous = server.adapter_based_pubsub
            adapter = Amber::WebSockets::FailedRollbackAdapter.new
            adapter.retires = retires
            socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
            WebSockets::ClientSockets.add_client_socket(socket)
            begin
              server.adapter_based_pubsub = adapter
              socket.on_text_bytes(%({"event":"join","topic":"ws_chat:undo"}).to_slice)
              message = %({"event":"message","topic":"ws_chat:undo"}).to_slice
              ::Log.capture("*", :error) do |logs|
                socket.on_text_bytes(message)
                logs.check("the adapter, path and secondary exception") do |entry|
                  entry.message == "WebSocket listener rollback failed for Amber::WebSockets::FailedRollbackAdapter on ws_chat" && adapter.secondary.same?(entry.exception)
                end
              end
              adapter.undos.should eq 1_u8
              adapter.storage.subscriber_count("ws_chat").should eq 0_u8
              socket.list_of_hook_errors.size.should eq 2_u8
              primary = socket.list_of_hook_errors.first
              primary.should be_a(IO::Error)
              expected = retires ? "WebSocket listener installation retired for ws_chat" : "installation refused"
              primary.message.should eq expected
              primary.should be adapter.original unless retires
              socket.list_of_hook_errors.last.should be primary
              socket.list_of_events.clear
              socket.on_text_bytes(message)
              socket.list_of_events.should eq ["ws_chat"]
              adapter.storage.subscriber_count("ws_chat").should eq 1_u8
              adapter.undos.should eq 1_u8
            ensure
              server.adapter_based_pubsub = previous
              socket.disconnect!
            end
          end
        end

        {false, true}.each do |replaces|
          it "rolls back a listener installed after retirement (replacement: #{replaces})" do
            adapter = Amber::WebSockets::RetiringAdapter.new
            adapter.replaces = replaces
            adapter.subscribe("other") { |sender, _| adapter.list_of_calls << "other #{sender}" }
            payload = Amber::WebSockets::Decoders::JsonDecoder.new.decode(%({"topic":"ws_chat:1"}))
            adapter.subscriber_count("ws_chat").should eq 0_u8
            failure = expect_raises(IO::Error) do
              adapter.register_channel_once(WebSockets::ReliabilityChannel, "ws_chat") do |pending|
                adapter.install_channel_listener("ws_chat", pending) { |_, _| adapter.list_of_calls << "retired" }
                pending.active?.should be_false
                adapter.subscriber_count("ws_chat").should eq(replaces ? 2_u8 : 1_u8)
              end
            end
            failure.message.should eq "WebSocket listener installation retired for ws_chat"
            adapter.subscriber_count("ws_chat").should eq(replaces ? 1_u8 : 0_u8)
            adapter.subscriber_count("other").should eq 1_u8
            adapter.publish("other", "kept", payload)
            adapter.list_of_calls.should eq ["other kept"]
            adapter.register_channel_once(WebSockets::ReliabilityChannel, "ws_chat") do |registration|
              adapter.install_channel_listener("ws_chat", registration) { |sender, _| adapter.list_of_calls << "retry #{sender}" }
            end
            adapter.subscriber_count("ws_chat").should eq 1_u8
            adapter.publish("ws_chat", "once", payload)
            adapter.list_of_calls.should eq ["other kept", replaces ? "replacement once" : "retry once"]
          end
        end

        it "rejects recursive installation and delivers exactly once after retry and removal" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          adapter = Amber::WebSockets::RecursiveAdapter.new
          WebSockets::ClientSockets.add_client_socket(socket)
          begin
            server.adapter_based_pubsub = adapter
            socket.on_text_bytes(%({"event":"join","topic":"ws_chat:recursive"}).to_slice)
            message = %({"event":"message","topic":"ws_chat:recursive"}).to_slice
            socket.on_text_bytes(message)
            adapter.attempts.should eq 1_u8
            adapter.subscriber_count("ws_chat").should eq 0_u8
            socket.list_of_hook_errors.size.should eq 2_u8
            failure = socket.list_of_hook_errors.first
            failure.should be_a(IO::Error)
            failure.message.should eq "WebSocket listener installation already in progress for ws_chat"
            socket.list_of_hook_errors.last.should be failure
            socket.list_of_events.clear
            socket.on_text_bytes(message)
            adapter.subscriber_count("ws_chat").should eq 1_u8
            socket.list_of_events.should eq ["ws_chat"]
            adapter.remove_channel_listeners("ws_chat")
            adapter.subscriber_count("ws_chat").should eq 0_u8
            socket.on_text_bytes(message)
            adapter.subscriber_count("ws_chat").should eq 1_u8
            socket.list_of_events.should eq ["ws_chat", "ws_chat"]
          ensure
            server.adapter_based_pubsub = previous
            socket.disconnect!
          end
        end

        {"ws_chat", "ws_leave"}.each do |path|
          it "preserves a replacement membership created inside the #{path} leave hook" do
            server = Amber::Server.instance
            previous = server.adapter_based_pubsub
            socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
            WebSockets::ClientSockets.add_client_socket(socket)
            begin
              server.adapter_based_pubsub = Amber::WebSockets::InlineDeliveryAdapter.new
              topic = "#{path}:rejoin"
              join = %({"event":"join","topic":"#{topic}"}).to_slice
              socket.on_text_bytes(join)
              WebSockets::Presence.has_socket?(path, socket.id).should be_true
              WebSockets::ChannelSubscriberCounts.count(topic).should eq 1_u8
              during = [] of Bool
              socket.during_leave = -> {
                during << socket.subscribed_to_topic?(topic)
                during << WebSockets::Presence.has_socket?(path, socket.id)
                during << (WebSockets::ChannelSubscriberCounts.count(topic) > 0_u8)
                socket.on_text_bytes(join)
              }
              socket.on_text_bytes(%({"event":"leave","topic":"#{topic}"}).to_slice)
              socket.during_leave = -> { nil }
              during.should eq [false, false, false]
              socket.subscribed_to_topic?(topic).should be_true
              WebSockets::Presence.has_socket?(path, socket.id).should be_true
              WebSockets::ChannelSubscriberCounts.count(topic).should eq 1_u8
              socket.on_text_bytes(%({"event":"message","topic":"#{topic}"}).to_slice)
              expected = path == "ws_leave" ? ["channel IO::Error channel leave failed", path] : [path]
              socket.list_of_events.should eq expected
            ensure
              server.adapter_based_pubsub = previous
              socket.during_leave = -> { nil }
              socket.disconnect!
            end
            WebSockets::Presence.has_socket?(path, socket.id).should be_false
            WebSockets::ChannelSubscriberCounts.count("#{path}:rejoin").should eq 0_u8
          end
        end

        it "preserves all custom decoder fields through the original join callback" do
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          WebSockets::ClientSockets.add_client_socket(socket)
          begin
            socket.list_of_joins.should be_empty
            socket.on_text_bytes("join-token".to_slice)
            socket.subscribed_to_topic?("ws_retry:1").should be_true
            socket.list_of_joins.should eq [%({"event":"join","topic":"ws_retry:1","payload":[null,{"custom":true}],"ref":"join-ref"})]
            socket.on_text_bytes("join-token".to_slice)
            socket.list_of_joins.size.should eq 1_u8
            socket.list_of_hook_errors.should be_empty
          ensure
            socket.disconnect!
          end
        end

        it "reinstalls a custom adapter's listener after either removal operation" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          adapter = Amber::WebSockets::DirectAdapter.new
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          WebSockets::ClientSockets.add_client_socket(socket)
          begin
            server.adapter_based_pubsub = adapter
            socket.on_text_bytes(%({"event":"join","topic":"ws_retry:1"}).to_slice)
            payload = %({"event":"message","topic":"ws_retry:1","payload":[null,{"custom":true}],"ref":"token"})
            token = "deliver-token".to_slice
            socket.on_text_bytes(token)
            adapter.storage.subscriber_count("ws_retry").should eq 1_u8
            socket.list_of_events.should eq [payload]
            adapter.remove_channel_listeners("ws_retry")
            adapter.storage.subscriber_count("ws_retry").should eq 0_u8
            socket.on_text_bytes(token)
            adapter.storage.subscriber_count("ws_retry").should eq 1_u8
            socket.list_of_events.should eq [payload, payload]
            adapter.remove_all_channel_listeners
            adapter.storage.subscriber_count("ws_retry").should eq 0_u8
            socket.on_text_bytes(token)
            adapter.storage.subscriber_count("ws_retry").should eq 1_u8
            socket.list_of_events.should eq [payload, payload, payload]
          ensure
            server.adapter_based_pubsub = previous
            socket.disconnect!
          end
        end

        it "preserves an existing same-path callback while rolling back the next installation" do
          adapter = Amber::WebSockets::InterruptedAdapter.new
          adapter.interrupting = false
          list_of_calls = [] of String
          adapter.subscribe("room") { |sender, _| list_of_calls << "original #{sender}" }
          message = Amber::WebSockets::Decoders::JsonDecoder.new.decode(%({"topic":"room:1"}))
          adapter.subscriber_count("room").should eq 1_u8
          adapter.publish("room", "before", message)
          list_of_calls.should eq ["original before"]
          adapter.interrupting = true
          failures = [] of Exception
          installer = spawn do
            adapter.register_channel_once(WebSockets::ReliabilityChannel, "room") do |registration|
              adapter.install_channel_listener("room", registration) { |sender, _| list_of_calls << "interrupted #{sender}" }
            end
          rescue error : IO::Error
            failures << error
          end
          wait_until { adapter.attempts == 1_u8 }
          adapter.subscriber_count("room").should eq 2_u8
          adapter.publish("room", "during", message)
          list_of_calls.should eq ["original before", "original during"]
          adapter.resume.send(nil)
          wait_until { installer.dead? }
          failures.size.should eq 1_u8
          failures.first.should be adapter.failure
          adapter.subscriber_count("room").should eq 1_u8
          adapter.publish("room", "after", message)
          list_of_calls.should eq ["original before", "original during", "original after"]
          adapter.register_channel_once(WebSockets::ReliabilityChannel, "room") do |registration|
            adapter.install_channel_listener("room", registration) { |sender, _| list_of_calls << "retry #{sender}" }
          end
          adapter.subscriber_count("room").should eq 2_u8
          adapter.publish("room", "final", message)
          list_of_calls.should eq ["original before", "original during", "original after", "original final", "retry final"]
        ensure
          adapter.try &.resume.close
        end

        it "checks the concrete join after queuing and isolates classes sharing a path" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          adapter = Amber::WebSockets::QueuedDeliveryAdapter.new
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          other = Amber::WebSockets::AlternateSocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          WebSockets::ClientSockets.add_client_socket(socket)
          WebSockets::ClientSockets.add_client_socket(other)
          begin
            server.adapter_based_pubsub = adapter
            join = %({"event":"join","topic":"ws_chat:1"}).to_slice
            send_chat = %({"event":"message","topic":"ws_chat:1"}).to_slice
            other.on_text_bytes(join)
            other.on_text_bytes(send_chat)
            adapter.deliver
            other.list_of_events.should eq ["alternate"]
            socket.on_text_bytes(join)
            socket.on_text_bytes(send_chat)
            adapter.subscriber_count("ws_chat").should eq 2_u8
            socket.list_of_events.should be_empty
            adapter.deliver
            socket.list_of_events.should eq ["ws_chat"]
            socket.on_text_bytes(send_chat)
            socket.on_text_bytes(%({"event":"leave","topic":"ws_chat:1"}).to_slice)
            socket.subscribed_to_topic?("ws_chat:1").should be_false
            adapter.deliver
            socket.list_of_events.should eq ["ws_chat"]
            other.on_text_bytes(send_chat)
            adapter.deliver
            other.list_of_events.should eq ["alternate", "alternate"]
          ensure
            server.adapter_based_pubsub = previous
            socket.disconnect!
            other.disconnect!
          end
        end

        {false, true}.each do |removes_all|
          it "retires the queued listener after #{removes_all ? "complete" : "single-path"} removal while still joined" do
            server = Amber::Server.instance
            previous = server.adapter_based_pubsub
            adapter = Amber::WebSockets::QueuedDeliveryAdapter.new
            socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
            WebSockets::ClientSockets.add_client_socket(socket)
            begin
              server.adapter_based_pubsub = adapter
              socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
              chat = %({"event":"message","topic":"ws_chat:1"}).to_slice
              socket.on_text_bytes(chat)
              adapter.deliver
              socket.list_of_events.should eq ["ws_chat"]
              socket.on_text_bytes(chat)
              adapter.subscriber_count("ws_chat").should eq 1_u8
              removes_all ? adapter.remove_all_channel_listeners : adapter.remove_channel_listeners("ws_chat")
              adapter.subscriber_count("ws_chat").should eq 0_u8
              socket.subscribed_to_topic?("ws_chat:1").should be_true
              adapter.deliver
              socket.list_of_events.should eq ["ws_chat"]
              socket.on_text_bytes(chat)
              adapter.subscriber_count("ws_chat").should eq 1_u8
              adapter.deliver
              socket.list_of_events.should eq ["ws_chat", "ws_chat"]
            ensure
              server.adapter_based_pubsub = previous
              socket.disconnect!
            end
          end
        end

        it "removes the membership before a failed leave can release a queued callback" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          adapter = Amber::WebSockets::QueuedDeliveryAdapter.new
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          WebSockets::ClientSockets.add_client_socket(socket)
          begin
            server.adapter_based_pubsub = adapter
            socket.on_text_bytes(%({"event":"join","topic":"ws_leave:queued"}).to_slice)
            socket.on_text_bytes(%({"event":"message","topic":"ws_leave:queued"}).to_slice)
            socket.subscribed_to_topic?("ws_leave:queued").should be_true
            WebSockets::ChannelSubscriberCounts.count("ws_leave:queued").should eq 1_u8
            before_delivery = [] of Bool
            socket.during_error = -> {
              before_delivery << socket.subscribed_to_topic?("ws_leave:queued")
              before_delivery << WebSockets::Presence.has_socket?("ws_leave", socket.id)
              before_delivery << (WebSockets::ChannelSubscriberCounts.count("ws_leave:queued") > 0_u8)
              adapter.deliver
            }
            leave = %({"event":"leave","topic":"ws_leave:queued"}).to_slice
            socket.on_text_bytes(leave)
            before_delivery.should eq [false, false, false]
            socket.list_of_events.should eq ["channel IO::Error channel leave failed"]
            socket.on_text_bytes(leave)
            socket.list_of_events.should eq ["channel IO::Error channel leave failed"]
            WebSockets::ChannelSubscriberCounts.count("ws_leave:queued").should eq 0_u8
          ensure
            server.adapter_based_pubsub = previous
            socket.disconnect!
          end
        end

        it "restores only the removed listeners on the same adapter" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          adapter = Amber::WebSockets::InlineDeliveryAdapter.new
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          WebSockets::ClientSockets.add_client_socket(socket)
          begin
            server.adapter_based_pubsub = adapter
            socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
            socket.on_text_bytes(%({"event":"join","topic":"ws_dm:1"}).to_slice)
            chat = %({"event":"message","topic":"ws_chat:1"}).to_slice
            direct = %({"event":"message","topic":"ws_dm:1"}).to_slice
            socket.on_text_bytes(chat)
            socket.on_text_bytes(direct)
            adapter.subscriber_count("ws_chat").should eq 1_u8
            adapter.remove_channel_listeners("ws_chat")
            adapter.subscriber_count("ws_chat").should eq 0_u8
            adapter.subscriber_count("ws_dm").should eq 1_u8
            socket.on_text_bytes(chat)
            socket.on_text_bytes(direct)
            adapter.subscriber_count("ws_chat").should eq 1_u8
            adapter.subscriber_count("ws_dm").should eq 1_u8
            adapter.remove_all_channel_listeners
            adapter.subscriber_count("ws_chat").should eq 0_u8
            adapter.subscriber_count("ws_dm").should eq 0_u8
            socket.on_text_bytes(direct)
            adapter.subscriber_count("ws_dm").should eq 1_u8
            adapter.clear_all_subscriptions
            adapter.subscriber_count("ws_dm").should eq 0_u8
            socket.on_text_bytes(direct)
            adapter.subscriber_count("ws_dm").should eq 1_u8
            socket.list_of_events.should eq ["ws_chat", "ws_dm", "ws_chat", "ws_dm", "ws_dm", "ws_dm"]
          ensure
            server.adapter_based_pubsub = previous
            socket.disconnect!
          end
        end

        it "removes a partially installed listener before the waiting sender retries" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          adapter = Amber::WebSockets::InterruptedAdapter.new
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          WebSockets::ClientSockets.add_client_socket(socket)
          begin
            server.adapter_based_pubsub = adapter
            socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
            chat = %({"event":"message","topic":"ws_chat:1"}).to_slice
            adapter.subscriber_count("ws_chat").should eq 0_u8
            first = spawn { socket.on_text_bytes(chat) }
            wait_until { adapter.attempts == 1_u8 }
            adapter.subscriber_count("ws_chat").should eq 1_u8
            adapter.publish("ws_chat", socket.id, Amber::WebSockets::Decoders::JsonDecoder.new.decode(String.new(chat)))
            socket.list_of_events.should be_empty
            second = spawn { socket.on_text_bytes(chat) }
            Fiber.yield
            second.dead?.should be_false
            adapter.attempts.should eq 1_u8
            socket.list_of_events.should be_empty
            adapter.resume.send(nil)
            wait_until { first.dead? && second.dead? }
            adapter.attempts.should eq 2_u8
            adapter.subscriber_count("ws_chat").should eq 1_u8
            socket.list_of_hook_errors.size.should eq 2_u8
            socket.list_of_hook_errors.each(&.should(be(adapter.failure)))
            socket.list_of_events.should eq ["channel IO::Error failed after installing listener", "channel_message IO::Error failed after installing listener", "ws_chat"]
            socket.on_text_bytes(chat)
            socket.list_of_events.size.should eq 4_u8
            adapter.attempts.should eq 2_u8
          ensure
            adapter.resume.close
            server.adapter_based_pubsub = previous
            socket.disconnect!
          end
        end

        it "delivers both paths, opaque payloads and the original error on the fallback adapter" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          WebSockets::ClientSockets.add_client_socket(socket)
          begin
            server.adapter_based_pubsub = nil
            Amber::Server.pubsub_adapter.should be_a(Amber::WebSockets::Adapters::MemoryAdapter)
            {"ws_chat", "ws_dm", "ws_retry", "ws_errors"}.each do |path|
              socket.on_text_bytes(%({"event":"join","topic":"#{path}:1"}).to_slice)
            end
            socket.on_text_bytes(%({"event":"message","topic":"ws_chat:1"}).to_slice)
            wait_until { socket.list_of_events.size == 1_u8 }
            socket.on_text_bytes("deliver-token".to_slice)
            wait_until { socket.list_of_events.size == 2_u8 }
            socket.on_text_bytes(%({"event":"message","topic":"ws_errors:1"}).to_slice)
            wait_until { socket.list_of_hook_errors.size == 2_u8 }
            socket.list_of_hook_errors.each(&.should(be(socket.original_error)))
            socket.on_text_bytes(%({"event":"leave","topic":"ws_chat:1"}).to_slice)
            socket.on_text_bytes(%({"event":"message","topic":"ws_chat:1"}).to_slice)
            socket.on_text_bytes(%({"event":"message","topic":"ws_dm:1"}).to_slice)
            wait_until { socket.list_of_events.size >= 5_u8 }
            socket.list_of_events.should eq ["ws_chat", %({"event":"message","topic":"ws_retry:1","payload":[null,{"custom":true}],"ref":"token"}), "channel IO::Error channel delivery failed", "channel_message IO::Error channel delivery failed", "ws_dm"]
            socket.list_of_hook_errors.size.should eq 2_u8
          ensure
            server.adapter_based_pubsub = previous
            socket.disconnect!
          end
        end
      end

      context "an adapter whose removal methods carry no type restrictions" do
        {false, true}.each do |removes_all|
          it "retires the registration after #{removes_all ? "complete" : "single-path"} removal so the next message reinstalls it" do
            server = Amber::Server.instance
            previous = server.adapter_based_pubsub
            adapter = Amber::WebSockets::UnrestrictedRemovalAdapter.new
            socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
            WebSockets::ClientSockets.add_client_socket(socket)
            begin
              server.adapter_based_pubsub = adapter
              socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
              chat = %({"event":"message","topic":"ws_chat:1"}).to_slice
              socket.on_text_bytes(chat)
              socket.list_of_events.should eq ["ws_chat"]
              adapter.storage.subscriber_count("ws_chat").should eq 1_u8
              removes_all ? adapter.remove_all_channel_listeners : adapter.remove_channel_listeners("ws_chat")
              adapter.list_of_removed_paths.should eq [removes_all ? "*" : "ws_chat"]
              adapter.storage.subscriber_count("ws_chat").should eq 0_u8
              socket.on_text_bytes(chat)
              adapter.storage.subscriber_count("ws_chat").should eq 1_u8
              socket.list_of_events.should eq ["ws_chat", "ws_chat"]
            ensure
              server.adapter_based_pubsub = previous
              socket.disconnect!
            end
          end
        end
      end

      context "just past the boundary: an adapter raises during removal" do
        {false, true}.each do |removes_all|
          {false, true}.each do |removes_first|
            it "recovers once when #{removes_all ? "all paths" : "one path"} fail #{removes_first ? "after" : "before"} removal" do
              server = Amber::Server.instance
              previous = server.adapter_based_pubsub
              adapter = Amber::WebSockets::FailedRemovalAdapter.new
              adapter.removes_first = removes_first
              socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
              WebSockets::ClientSockets.add_client_socket(socket)
              begin
                server.adapter_based_pubsub = adapter
                socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
                socket.on_text_bytes(%({"event":"join","topic":"ws_dm:1"}).to_slice)
                chat = %({"event":"message","topic":"ws_chat:1"}).to_slice
                direct = %({"event":"message","topic":"ws_dm:1"}).to_slice
                socket.on_text_bytes(chat)
                socket.on_text_bytes(direct)
                socket.list_of_events.should eq ["ws_chat", "ws_dm"]
                adapter.storage.subscriber_count("ws_chat").should eq 1_u8
                adapter.storage.subscriber_count("ws_dm").should eq 1_u8
                failure = expect_raises(IO::Error) do
                  removes_all ? adapter.remove_all_channel_listeners : adapter.remove_channel_listeners("ws_chat")
                end
                failure.should be adapter.failure
                failure.message.should eq "backend removal failed"
                adapter.storage.subscriber_count("ws_chat").should eq(removes_first ? 0_u8 : 1_u8)
                adapter.storage.subscriber_count("ws_dm").should eq(removes_first && removes_all ? 0_u8 : 1_u8)
                # Publish directly so no socket dispatch can repair the
                # registrations before we observe their retired state.
                decoder = WebSockets::Decoders::JsonDecoder.new
                adapter.storage.publish("ws_chat", socket.id, decoder.decode(String.new(chat)))
                socket.list_of_events.should eq ["ws_chat", "ws_dm"]
                adapter.storage.publish("ws_dm", socket.id, decoder.decode(String.new(direct)))
                expected = ["ws_chat", "ws_dm"]
                expected << "ws_dm" unless removes_all
                socket.list_of_events.should eq expected
                socket.on_text_bytes(chat)
                expected << "ws_chat"
                socket.list_of_events.should eq expected
                socket.on_text_bytes(direct)
                expected << "ws_dm"
                socket.list_of_events.should eq expected
                adapter.storage.publish("ws_chat", socket.id, decoder.decode(String.new(chat)))
                expected << "ws_chat"
                socket.list_of_events.should eq expected
                adapter.storage.publish("ws_dm", socket.id, decoder.decode(String.new(direct)))
                expected << "ws_dm"
                socket.list_of_events.should eq expected
                socket.on_text_bytes(chat)
                socket.on_text_bytes(direct)
                expected << "ws_chat" << "ws_dm"
                socket.list_of_events.should eq expected
                adapter.storage.subscriber_count("ws_chat").should eq(removes_first ? 1_u8 : 2_u8)
                adapter.storage.subscriber_count("ws_dm").should eq(!removes_first && removes_all ? 2_u8 : 1_u8)
              ensure
                server.adapter_based_pubsub = previous
                socket.disconnect!
              end
            end
          end
        end
      end

      context "just past the boundary: an incomplete message envelope" do
        {"array-token", " [ ] "}.each do |input|
          it "keeps the original #{input.inspect} when custom routing fails, then delivers again" do
            server = Amber::Server.instance
            previous = server.adapter_based_pubsub
            socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
            WebSockets::ClientSockets.add_client_socket(socket)
            begin
              server.adapter_based_pubsub = Amber::WebSockets::InlineDeliveryAdapter.new
              socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
              socket.on_text_bytes(input.to_slice)
              socket.list_of_hook_errors.size.should eq 1_u8
              failure = socket.list_of_hook_errors.first.should be_a(WebSockets::Decoders::DecoderError)
              failure.raw_message.should eq input
              failure.message.should eq "Failed to decode JSON message: expected an object"
              socket.list_of_events.should eq ["message_decoding #{failure.class} #{failure.message}"]
              socket.subscribed_to_topic?("ws_chat:1").should be_true
              socket.on_text_bytes(%({"event":"message","topic":"ws_chat:1"}).to_slice)
              socket.list_of_events.should eq ["message_decoding #{failure.class} #{failure.message}", "ws_chat"]
              socket.list_of_hook_errors.size.should eq 1_u8
            ensure
              server.adapter_based_pubsub = previous
              socket.disconnect!
            end
          end
        end

        {"", "  ", "null", "[]", "true", "37", %("text")}.each do |input|
          it "reports the exact invalid JSON root #{input.inspect} and preserves the next delivery" do
            server = Amber::Server.instance
            previous = server.adapter_based_pubsub
            socket = Amber::WebSockets::AlternateSocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
            WebSockets::ClientSockets.add_client_socket(socket)
            begin
              server.adapter_based_pubsub = Amber::WebSockets::InlineDeliveryAdapter.new
              socket.on_text_bytes(%({"event":"join","topic":"ws_chat:root"}).to_slice)
              socket.on_text_bytes(input.to_slice)
              socket.list_of_events.should eq ["message_decoding"]
              socket.list_of_failures.size.should eq 1_u8
              failure = socket.list_of_failures.first.should be_a(WebSockets::Decoders::DecoderError)
              reason = input.blank? ? "empty input" : "expected an object"
              failure.message.should eq "Failed to decode JSON message: #{reason}"
              failure.raw_message.should eq input
              socket.subscribed_to_topic?("ws_chat:root").should be_true
              socket.on_text_bytes(%({"event":"message","topic":"ws_chat:root"}).to_slice)
              socket.list_of_events.should eq ["message_decoding", "alternate"]
              socket.list_of_failures.size.should eq 1_u8
            ensure
              server.adapter_based_pubsub = previous
              socket.disconnect!
            end
          end
        end

        it "reports malformed standard JSON once and delivers the next valid message" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          socket = Amber::WebSockets::AlternateSocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          WebSockets::ClientSockets.add_client_socket(socket)
          begin
            server.adapter_based_pubsub = Amber::WebSockets::InlineDeliveryAdapter.new
            socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
            socket.subscribed_to_topic?("ws_chat:1").should be_true
            socket.on_text_bytes("!".to_slice)
            socket.list_of_events.should eq ["message_decoding"]
            socket.list_of_failures.size.should eq 1_u8
            error = socket.list_of_failures.first.should be_a(WebSockets::Decoders::DecoderError)
            error.raw_message.should eq "!"
            error.message.should eq "Failed to decode JSON message: Unexpected char '!' at line 1, column 1"
            socket.subscribed_to_topic?("ws_chat:1").should be_true
            socket.on_text_bytes(%({"event":"message","topic":"ws_chat:1"}).to_slice)
            socket.list_of_events.should eq ["message_decoding", "alternate"]
            socket.list_of_failures.size.should eq 1_u8
          ensure
            server.adapter_based_pubsub = previous
            socket.disconnect!
          end
        end

        {"join", "message", "leave"}.each do |operation|
          it "leaves membership intact when #{operation} omits the topic (default decoder)" do
            server = Amber::Server.instance
            previous = server.adapter_based_pubsub
            socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
            WebSockets::ClientSockets.add_client_socket(socket)
            Amber::WebSockets::ReliabilitySocket.uses_default_decoder = true
            begin
              server.adapter_based_pubsub = Amber::WebSockets::InlineDeliveryAdapter.new
              socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
              socket.subscribed_to_topic?("ws_chat:1").should be_true
              socket.on_text_bytes(%({"event":"#{operation}"}).to_slice)
              socket.list_of_events.should eq [%(channel_#{operation} KeyError Missing hash key: "topic")]
              socket.list_of_hook_errors.size.should eq 1_u8
              socket.list_of_hook_errors.first.should be_a(KeyError)
              socket.subscribed_to_topic?("ws_chat:1").should be_true
              socket.on_text_bytes(%({"event":"message","topic":"ws_chat:1"}).to_slice)
              socket.list_of_events.should eq [%(channel_#{operation} KeyError Missing hash key: "topic"), "ws_chat"]
              socket.list_of_hook_errors.size.should eq 1_u8
            ensure
              Amber::WebSockets::ReliabilitySocket.uses_default_decoder = false
              server.adapter_based_pubsub = previous
              socket.disconnect!
            end
          end

          it "refuses a custom decoder's #{operation} without a topic at decoding and leaves membership intact" do
            server = Amber::Server.instance
            previous = server.adapter_based_pubsub
            socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
            WebSockets::ClientSockets.add_client_socket(socket)
            begin
              server.adapter_based_pubsub = Amber::WebSockets::InlineDeliveryAdapter.new
              socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
              socket.on_text_bytes(%({"event":"#{operation}"}).to_slice)
              refusal = %(message_decoding Amber::WebSockets::Decoders::DecoderError Failed to decode JSON message: missing "topic")
              socket.list_of_events.should eq [refusal]
              socket.list_of_hook_errors.first.as(WebSockets::Decoders::DecoderError).raw_message.should eq %({"event":"#{operation}"})
              socket.subscribed_to_topic?("ws_chat:1").should be_true
              socket.on_text_bytes(%({"event":"message","topic":"ws_chat:1"}).to_slice)
              socket.list_of_events.should eq [refusal, "ws_chat"]
            ensure
              server.adapter_based_pubsub = previous
              socket.disconnect!
            end
          end
        end

        {"null", "17", "[]", "{}"}.each do |value|
          it "distinguishes #{value} from omitted routing fields in every operation (default decoder)" do
            socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
            WebSockets::ClientSockets.add_client_socket(socket)
            Amber::WebSockets::ReliabilitySocket.uses_default_decoder = true
            begin
              socket.on_text_bytes(%({"event":#{value}}).to_slice)
              {"join", "message", "leave"}.each do |event|
                socket.on_text_bytes(%({"event":"#{event}","topic":#{value}}).to_slice)
              end
              socket.list_of_events.should eq ["subscription_dispatch TypeCastError WebSocket event must be a string", "channel_join TypeCastError WebSocket topic must be a string", "channel_message TypeCastError WebSocket topic must be a string", "channel_leave TypeCastError WebSocket topic must be a string"]
              socket.list_of_hook_errors.size.should eq 4_u8
              socket.list_of_hook_errors.each(&.should(be_a(TypeCastError)))
            ensure
              Amber::WebSockets::ReliabilitySocket.uses_default_decoder = false
              socket.disconnect!
            end
          end

          it "refuses #{value} as a custom decoder's event or topic at decoding" do
            socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
            WebSockets::ClientSockets.add_client_socket(socket)
            begin
              socket.on_text_bytes(%({"event":#{value},"topic":"ws_chat:1"}).to_slice)
              socket.on_text_bytes(%({"event":"join","topic":#{value}}).to_slice)
              socket.list_of_events.should eq [
                %(message_decoding Amber::WebSockets::Decoders::DecoderError Failed to decode JSON message: "event" must be a string),
                %(message_decoding Amber::WebSockets::Decoders::DecoderError Failed to decode JSON message: "topic" must be a string),
              ]
            ensure
              socket.disconnect!
            end
          end
        end

        it "ignores an absent event and reports a missing message topic exactly once (default decoder)" do
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          Amber::WebSockets::ClientSockets.add_client_socket(socket)
          Amber::WebSockets::ReliabilitySocket.uses_default_decoder = true
          begin
            socket.on_text_bytes(%({"topic":"ws_chat:1"}).to_slice)
            socket.list_of_events.should be_empty
            socket.on_text_bytes(%({"event":"message"}).to_slice)
            socket.list_of_events.should eq [%(channel_message KeyError Missing hash key: "topic")]
            socket.list_of_hook_errors.size.should eq 1_u8
            socket.list_of_hook_errors.first.should be_a(KeyError)
          ensure
            Amber::WebSockets::ReliabilitySocket.uses_default_decoder = false
            socket.disconnect!
          end
        end

        it "refuses a custom decoder's message without an event at decoding" do
          socket = Amber::WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          Amber::WebSockets::ClientSockets.add_client_socket(socket)
          begin
            socket.on_text_bytes(%({"topic":"ws_chat:1"}).to_slice)
            socket.list_of_events.should eq [%(message_decoding Amber::WebSockets::Decoders::DecoderError Failed to decode JSON message: missing "event")]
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
      {false, true}.each do |hook_raises|
        it "releases both joined paths after a leave failure (error hook raises: #{hook_raises})" do
          server, peer = start_socket_server(Amber::WebSockets::ReliabilitySocket, run_client: false)
          begin
            socket = registered_server_socket(Amber::WebSockets::ReliabilitySocket)
            socket.list_of_throwing_hooks << :channel if hook_raises
            {"ws_leave", "ws_dm"}.each do |path|
              WebSockets::Presence.has_socket?(path, socket.id).should be_false
              WebSockets::ChannelSubscriberCounts.count("#{path}:disconnect").should eq 0_u8
              peer.send(%({"event":"join","topic":"#{path}:disconnect"}))
              wait_until { WebSockets::Presence.has_socket?(path, socket.id) }
              WebSockets::Presence.has_socket?(path, socket.id).should be_true
              WebSockets::ChannelSubscriberCounts.count("#{path}:disconnect").should eq 1_u8
            end
            socket.list_of_events.should be_empty
            peer.@ws.send("p".to_slice, HTTP::WebSocket::Protocol::Opcode::PING, HTTP::WebSocket::Protocol::Flags::None)
            wait_until { socket.socket.closed? && socket.list_of_events.size >= 2_u8 }
            socket.socket.closed?.should be_true
            WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should be_false
            {"ws_leave", "ws_dm"}.each do |path|
              WebSockets::Presence.has_socket?(path, socket.id).should be_false
              WebSockets::ChannelSubscriberCounts.count("#{path}:disconnect").should eq 0_u8
              socket.subscribed_to_topic?("#{path}:disconnect").should be_false
            end
            socket.list_of_hook_errors.size.should eq 1_u8
            socket.list_of_hook_errors.first.should be_a(IO::Error)
            socket.list_of_hook_errors.first.message.should eq "channel leave failed"
            socket.list_of_events.should eq ["channel IO::Error channel leave failed", "disconnected"]
            socket.disconnect!
            socket.list_of_events.should eq ["channel IO::Error channel leave failed", "disconnected"]
          ensure
            peer.@ws.@io.close
            server.close
          end
        end
      end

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

    context "just past the boundary: an adapter's text is not a whole message" do
      {
        { %({"event":"message"}), %(missing "topic") },
        { %({"topic":"ws_chat:1"}), %(missing "event") },
        { %({"event":"message","topic":null}), %("topic" must be a string) },
        { %({"event":"message","topic":17}), %("topic" must be a string) },
        { %({"event":"message","topic":["ws_chat:1"]}), %("topic" must be a string) },
        { %({"event":"message","topic":{"nested":"ws_chat:1"}}), %("topic" must be a string) },
        {"[]", "expected an object"},
        {"", "empty input"},
      }.each do |input, reason|
        it "refuses #{input.inspect} at Message.parse, before any listener, and delivers the next publication" do
          server = Amber::Server.instance
          previous = server.adapter_based_pubsub
          adapter = WebSockets::InlineDeliveryAdapter.new
          socket = WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
          WebSockets::ClientSockets.add_client_socket(socket)
          begin
            server.adapter_based_pubsub = adapter
            socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
            message = %({"event":"message","topic":"ws_chat:1"})
            socket.on_text_bytes(message.to_slice)
            socket.list_of_events.should eq ["ws_chat"]

            # A backend that carries text parses each message back with Message.parse.
            error = expect_raises(WebSockets::Decoders::DecoderError, "Failed to decode JSON message: #{reason}") do
              WebSockets::Message.parse(input)
            end
            error.raw_message.should eq input
            socket.list_of_events.should eq ["ws_chat"]
            socket.list_of_hook_errors.should be_empty
            adapter.subscriber_count("ws_chat").should eq 1_u8

            adapter.publish("ws_chat", socket.id, WebSockets::Message.parse(message))
            socket.list_of_events.should eq ["ws_chat", "ws_chat"]
            socket.list_of_hook_errors.should be_empty
            adapter.subscriber_count("ws_chat").should eq 1_u8
          ensure
            server.adapter_based_pubsub = previous
            socket.disconnect!
          end
        end
      end
    end

    context "just past the boundary: a valid topic reaches the other joined listener" do
      it "ignores the mismatched reply and keeps both bindings live" do
        server = Amber::Server.instance
        previous = server.adapter_based_pubsub
        adapter = WebSockets::InlineDeliveryAdapter.new
        socket = WebSockets::ReliabilitySocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
        WebSockets::ClientSockets.add_client_socket(socket)
        begin
          server.adapter_based_pubsub = adapter
          socket.on_text_bytes(%({"event":"join","topic":"ws_chat:1"}).to_slice)
          socket.on_text_bytes(%({"event":"join","topic":"ws_dm:1"}).to_slice)
          chat = %({"event":"message","topic":"ws_chat:1"})
          direct = %({"event":"message","topic":"ws_dm:1"})
          socket.on_text_bytes(chat.to_slice)
          socket.on_text_bytes(direct.to_slice)

          check_bindings = -> {
            socket.list_of_hook_errors.should be_empty
            socket.subscribed_to_topic?("ws_chat:1").should be_true
            socket.subscribed_to_topic?("ws_dm:1").should be_true
            adapter.subscriber_count("ws_chat").should eq 1_u8
            adapter.subscriber_count("ws_dm").should eq 1_u8
          }
          socket.list_of_events.should eq ["ws_chat", "ws_dm"]
          check_bindings.call

          # Both topics are joined through the same class. Only the listener path differs.
          decoder = WebSockets::Decoders::JsonDecoder.new
          ::Log.capture("*", :warn) do |logs|
            adapter.publish("ws_chat", socket.id, decoder.decode(direct))
            logs.empty
          end
          socket.list_of_events.should eq ["ws_chat", "ws_dm"]
          check_bindings.call

          adapter.publish("ws_chat", socket.id, decoder.decode(chat))
          adapter.publish("ws_dm", socket.id, decoder.decode(direct))
          socket.list_of_events.should eq ["ws_chat", "ws_dm", "ws_chat", "ws_dm"]
          check_bindings.call
        ensure
          server.adapter_based_pubsub = previous
          socket.disconnect!
        end
      end
    end
  end
end
