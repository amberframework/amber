require "./channel_bindings"

module Amber
  module WebSockets
    # Sockets subscribe to Channels, where the communication log is handled.  The channel provides functionality
    # to handle socket join `handle_joined` and socket messages `handle_message(msg)`.
    #
    # Example:
    #
    # ```
    # class ChatChannel < Amber::WebSockets::Channel
    #   def handle_joined(client_socket, message)
    #     # functionality when the user joins the channel, optional
    #   end
    #
    #   def handle_leave(client_socket)
    #     # functionality when the user leaves the channel, optional
    #   end
    #
    #   def after_join(client_socket)
    #     # called after handle_joined completes, optional
    #   end
    #
    #   def after_leave(client_socket)
    #     # called after handle_leave completes, optional
    #   end
    #
    #   def on_error(ex, client_socket)
    #     # called when an error occurs during message handling, optional
    #   end
    #
    #   # functionality when a socket sends a message to a channel, required
    #   def handle_message(client_socket, msg)
    #     rebroadcast!(msg)
    #   end
    # end
    # ```
    # Raised by `Channel#handle_joined` to refuse a join. Its message goes
    # to the application's error hooks and never to the client.
    class JoinRefused < Exception
      def initialize(message : String = "The join was refused")
        super(message)
      end
    end

    abstract class Channel
      Log = ::Log.for(self)

      @topic_path : String

      # The topic a socket joined through this instance (`"chat:lobby"`) and
      # the presence entry sent for that join. `SubscriptionManager` joins
      # each topic through its own instance, so the leave that follows reaches
      # the same topic, also when the socket is in several of the channel's
      # topics, which share one entry in `Presence`.
      @joined_topic : String?
      @joined_presence : Hash(String, String)?

      # The message this instance was created to handle.
      @received_message : Hash(String, JSON::Any)?

      abstract def handle_message(client_socket, msg)

      # Authorization happens here: raise `Amber::WebSockets::JoinRefused`
      # to refuse the join (any other error raised here refuses it too). A
      # refused socket is not subscribed to the topic, its client is sent a
      # `join_refused` event for the topic, and the error goes to `on_error`
      # and to the socket's `handle_error`. The value this method returns
      # decides nothing: only raising refuses.
      #
      # ```
      # def handle_joined(client_socket, message)
      #   raise Amber::WebSockets::JoinRefused.new unless member?(client_socket)
      # end
      # ```
      def handle_joined(client_socket, message); end

      def handle_leave(client_socket); end

      # Called after `handle_joined` completes successfully.
      # Override this to perform post-join logic such as sending welcome messages
      # or notifying other users.
      def after_join(client_socket); end

      # Called after `handle_leave` completes successfully.
      # Override this to perform cleanup logic after a user leaves a channel.
      def after_leave(client_socket); end

      # Called when an error occurs during message handling or channel callbacks.
      # Override this to implement custom error reporting or recovery logic.
      #
      # The default implementation logs the error.
      def on_error(ex : Exception, client_socket)
        Log.error(exception: ex) { "Error in channel #{@topic_path} for socket #{client_socket.id}: #{ex.message}" }
      end

      def initialize(@topic_path); end

      # Called when a socket subscribes to a channel. Returns whether the
      # socket joined: a `handle_joined` that raises refuses the join.
      def subscribe_to_channel(client_socket, message) : Bool
        error_refusing_join(client_socket, message).nil?
      end

      # Runs the join and returns nil when the socket joined, or the error
      # that refused it. `handle_joined` is where a channel authorizes a
      # join, by raising: the socket is then not subscribed, its presence is
      # not tracked and `after_join` does not run. An error raised after
      # `handle_joined` accepted (by `after_join`, say) is reported to
      # `on_error` and the socket stays joined, as before.
      #
      # :nodoc:
      def error_refusing_join(client_socket, message, topic : String = @topic_path) : Exception?
        begin
          handle_joined(client_socket, message)
        rescue ex : Exception
          on_error(ex, client_socket)
          return ex
        end
        begin
          @joined_topic = topic
          track_presence(client_socket, topic)
          after_join(client_socket)
        rescue ex : Exception
          on_error(ex, client_socket)
        end
        nil
      end

      # Retire the original presence before a leave hook can join again.
      # One channel's error hook must allow cleanup of the next membership.
      # collar: none, SubscriptionManager invokes this on leave and disconnect (reliability_spec.cr)
      def unsubscribe_from_channel(client_socket : ClientSocket) : Nil
        invoke_callback do
          untrack_presence(client_socket)
          handle_leave(client_socket)
          after_leave(client_socket)
        end
      rescue ex : DeliveryFailed
        original = ex.cause || raise ex
        begin
          invoke_callback { on_error(original, client_socket) }
        rescue err : DeliveryFailed
          Log.error(exception: err.cause || err) { "Channel leave error hook failed for #{client_socket.id}" }
        end
      end

      # Called from proc when message is returned from the pubsub service
      # This is a class method that handles message dispatch to instances
      def self.on_message(topic_path : String, client_socket_id : String, message : JSON::Any)
        if client_socket = ClientSockets.client_sockets[client_socket_id]?
          # Create a temporary channel instance to handle the message
          channel = new(topic_path)
          # Until the adapter supplies a valid topic, no application binding
          # owns the failure. End only this delivery and keep the listener.
          begin
            channel.remember_received_message(message)
          rescue error : Decoders::DecoderError | KeyError | TypeCastError
            Log.warn { "Rejected WebSocket adapter message: #{error.class}: #{error.message}" }
            return
          end
          return unless channel.joined_by?(client_socket)
          # Only the application callback belongs to these hooks. Both
          # receive its original exception, even when on_error raises.
          begin
            channel.invoke_callback { channel.handle_message(client_socket, message) }
          rescue failure : DeliveryFailed
            error = failure.cause || raise failure
            channel.report_delivery_error(error, client_socket)
          end
        end
        # Application hooks can return their own values. The adapter
        # listener always finishes with Nil, including on failure.
        nil
      end

      # Different socket classes may bind the same path to different
      # channels. A queued publication may also outlive its concrete join.
      # collar: none, Channel.on_message checks queued deliveries in reliability_spec.cr
      protected def joined_by?(sender : ClientSocket) : Bool
        topic = @joined_topic
        return false unless topic && WebSockets.topic_path(topic) == @topic_path
        sender.joined_binding?(topic, self.class)
      end

      # Distinguishes a handler failure from an adapter failure.
      private class DeliveryFailed < Exception
      end

      # Keeps the compatibility payload at the application callback boundary.
      # collar: none, Channel.on_message invokes the handler and both hooks (reliability_spec.cr)
      protected def invoke_callback(& : ->) : Nil
        yield
      rescue error : Exception
        raise DeliveryFailed.new("Channel callback failed", cause: error)
      end

      # Gives each hook the original failure once. A synchronous publisher
      # would otherwise report the hook's own exception as another delivery.
      # collar: none, exercised through socket dispatch and both throwing hooks in reliability_spec.cr
      protected def report_delivery_error(error : Exception, sender : ClientSocket) : Nil
        begin
          invoke_callback { on_error(error, sender) }
        rescue hook_error : DeliveryFailed
          Log.error(exception: hook_error.cause || hook_error) { "Channel error hook failed for #{sender.id}" }
        end
        begin
          invoke_callback { sender.handle_error(error, "channel_message") }
        rescue hook_error : DeliveryFailed
          Log.error(exception: hook_error.cause || hook_error) { "Socket error hook failed for #{sender.id}" }
        end
      end

      # Broadcasts a message to all subscribers of the given topic from outside
      # a channel instance. This is useful for sending messages from controllers,
      # background jobs, or other non-channel contexts.
      #
      # Example:
      #
      # ```
      # # From a controller action:
      # ChatChannel.broadcast_to("chat_room:lobby", "msg:new", {"message" => "Server announcement"})
      # ```
      def self.broadcast_to(channel_topic : String, event : String, payload : Hash(String, String))
        message = {
          "event"   => event,
          "topic"   => channel_topic,
          "payload" => payload,
        }
        send_to_subscribers(channel_topic, message.to_json)
      end

      # Sends *json* to every subscriber of *topic*. A subscriber whose send
      # fails (a closed socket, or an HTTP/2 stream reset after its client
      # took no bytes for the write timeout) is logged and skipped; the others
      # still receive it. The errors are the ones `ClientSocket#beat` rescues:
      # a TLS socket raises `Beryl::TLS::Error`, which is not an `IO::Error`.
      #
      # :nodoc:
      def self.send_to_subscribers(topic, json : String) : Nil
        {% begin %}
          {% wire_errors = Amber::TLS.has_constant?(:Backend) ? "IO::Error | ::Beryl::TLS::Error".id : "IO::Error".id %}
          ClientSockets.get_subscribers_for_topic(topic).each_value do |subscriber|
            begin
              subscriber.socket.send(json)
            rescue ex : {{wire_errors}}
              Log.error(exception: ex) { "Failed to send to socket #{subscriber.id} on #{topic}" }
            end
          end
        {% end %}
      end

      private def send_to_subscribers(topic, json : String) : Nil
        Channel.send_to_subscribers(topic, json)
      end

      # Returns the list of currently present sockets in this channel's topic.
      #
      # Each entry is a Hash with socket_id as key and metadata as value.
      # Metadata includes at minimum "socket_id" and "joined_at".
      def presence_list : Hash(String, Hash(String, String))
        Presence.list(@topic_path)
      end

      # Returns the number of sockets currently present in this channel's topic.
      def presence_count : Int32
        Presence.count(@topic_path)
      end

      # Class-level access to presence data for a given topic.
      def self.presence_list(topic_path : String) : Hash(String, Hash(String, String))
        Presence.list(topic_path)
      end

      # Resets presence tracking. Mainly useful for testing.
      def self.reset_presence
        Presence.reset
      end

      # Selects the current adapter for every dispatch. Each adapter keeps
      # its own registrations when the server changes adapters and back.
      # collar: none, socket dispatch exercises replacement, restoration and retry in reliability_spec.cr
      protected def adapter : Amber::Adapters::PubSubAdapter | WebSockets::Adapters::MemoryAdapter
        publisher = Amber::Server.pubsub_adapter
        path = @topic_path
        binding = self.class
        publisher.register_channel_once(binding, path) do |registration|
          if publisher.is_a?(Amber::Adapters::PubSubAdapter)
            publisher.install_channel_listener(path, registration) do |sender_id, message|
              binding.on_message(path, sender_id, message) if registration.active?
            end
          else
            listener = Proc(String, JSON::Any, Nil).new do |sender_id, message|
              binding.on_message(path, sender_id, message) if registration.active?
            end
            publisher.on_message(path, listener)
          end
          nil
        end
        publisher
      end

      # Sends *message* to the subscribers of a topic; the same as
      # `#rebroadcast!`.
      def broadcast!(message, topic = nil)
        rebroadcast!(message, topic)
      end

      # Sends *message* to the topic the channel names in *topic*, or, without
      # one, to the topic the sender joined (`"chat:lobby"`).
      #
      # Given the message `handle_message` received and no *topic*, it sends
      # that message as it is. Any other JSON value becomes the `payload` of a
      # `"message"` event.
      #
      # Outside a join or a message, as in `ChatChannel.new("chat")`, there is
      # no sender, so pass the topic.
      #
      # ```
      # def handle_message(client_socket, message)
      #   rebroadcast!(message)
      #   rebroadcast!(message["payload"], "chat:archive")
      # end
      # ```
      def rebroadcast!(message, topic = nil)
        destination = topic || @joined_topic || @topic_path
        if topic.nil? && received_message?(message)
          send_to_subscribers(destination, message.to_json)
        elsif topic.nil? && message.is_a?(Hash) && !message.is_a?(Hash(String, JSON::Any))
          internal_rebroadcast!(message)
        else
          formatted_message = {
            "event"   => "message",
            "topic"   => destination,
            "payload" => message,
          }
          internal_rebroadcast!(formatted_message)
        end
      end

      # Keeps the message a socket sent and the topic it sent it on.
      # `SubscriptionManager` dispatches a message only on a topic the socket
      # has joined.
      # collar: none, Channel.on_message uses this for the custom token and queued delivery cases in reliability_spec.cr
      protected def remember_received_message(message : JSON::Any) : Nil
        topic = ChannelDelivery.published_topic(message.to_json)
        received_message = message.as_h?
        return unless received_message

        @received_message = received_message
        @joined_topic = topic
      end

      # Whether *message* is the very message this instance received, as
      # `JSON::Any` or as its Hash.
      private def received_message?(message) : Bool
        received_message = @received_message
        return false unless received_message

        if message.is_a?(JSON::Any)
          message_hash = message.as_h?
          !message_hash.nil? && received_message.same?(message_hash)
        elsif message.is_a?(Hash(String, JSON::Any))
          received_message.same?(message)
        else
          false
        end
      end

      # Publishes a decoded delivery through this channel's declared binding.
      protected def dispatch(sender : ClientSocket, delivery : ChannelDelivery) : Nil
        delivery.publish_to(adapter, @topic_path, sender)
      end

      # Rebroadcast this message to all subscribers of the channel
      # example message: {"event" => "message", "topic" => "rooms:123", "subject" => "msg:new", "payload" => {"message" => "hello"}}
      protected def internal_rebroadcast!(message)
        send_to_subscribers(message["topic"], message.to_json)
      end

      # Tracks a client socket's presence in this channel and sends a
      # presence_diff event to the subscribers of *topic*, the topic it joined.
      private def track_presence(client_socket, topic : String)
        metadata = {
          "socket_id" => client_socket.id,
          "joined_at" => Time.utc.to_rfc3339,
        }

        Presence.track(@topic_path, client_socket.id, metadata)
        @joined_presence = metadata
        broadcast_presence_diff(topic, joins: {client_socket.id => metadata}, leaves: Hash(String, Hash(String, String)).new)
      end

      # Removes a client socket's presence from this channel and sends a
      # presence_diff event to the subscribers of the topic it joined through
      # this instance.
      private def untrack_presence(client_socket)
        removed_metadata = Presence.untrack(@topic_path, client_socket.id)
        joined_presence = @joined_presence
        @joined_presence = nil
        if joined_presence && joined_presence["socket_id"] == client_socket.id
          removed_metadata = joined_presence
        end

        unless removed_metadata.empty?
          broadcast_presence_diff(@joined_topic || @topic_path, joins: Hash(String, Hash(String, String)).new, leaves: {client_socket.id => removed_metadata})
        end
      end

      # Sends a presence_diff event with the joins and leaves to the
      # subscribers of *topic*.
      private def broadcast_presence_diff(topic : String, joins : Hash(String, Hash(String, String)), leaves : Hash(String, Hash(String, String)))
        message = {
          "event"   => "presence_diff",
          "topic"   => topic,
          "payload" => {
            "joins"  => joins,
            "leaves" => leaves,
          },
        }

        send_to_subscribers(topic, message.to_json)
      end
    end
  end
end
