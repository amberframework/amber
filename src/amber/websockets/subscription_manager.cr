require "./channel_delivery"

module Amber
  module WebSockets
    # `SubscriptionManager` manages the list of channel subscriptions for the socket connection.
    # Also handles dispatching actions (messages) to the appropriate channel.
    #
    # Errors in one channel are isolated and do not affect other channels or crash
    # the socket connection. Errors are forwarded to the channel's `on_error` callback
    # and to the socket's `handle_error` method for reporting.
    struct SubscriptionManager
      Log = ::Log.for(self)

      # The `reason` of a join refused because the socket holds
      # `websockets.max_channels_per_socket` channels.
      REASON_TOO_MANY_CHANNELS = "too_many_channels"

      # The `reason` of a join refused because the topic holds
      # `websockets.max_subscribers_per_channel` sockets.
      REASON_CHANNEL_FULL = "channel_full"

      # The reply to a refused join:
      # `{"event":"join_refused","topic":"chat:42","reason":"channel_full"}`,
      # with no `reason` when the channel's `handle_joined` refused it.
      struct JoinRefusedReply
        include JSON::Serializable

        getter event : String = "join_refused"
        getter topic : String
        @[JSON::Field(emit_null: false)]
        getter reason : String?

        def initialize(@topic : String, @reason : String? = nil)
        end
      end

      property subscriptions = Hash(String, Channel).new

      # Routes a decoded event to the joined channel on its concrete topic.
      def dispatch(client_socket : ClientSocket, message : ChannelDelivery) : Nil
        return unless event = message.event

        case event
        when "join"    then join client_socket, message
        when "message" then message client_socket, message
        when "leave"   then leave client_socket, message
        else
          Log.error { "Uncaptured event #{event}" }
        end
      rescue ex : Exception
        Log.error(exception: ex) { "Error dispatching event for socket #{client_socket.id}: #{ex.message}" }
        client_socket.handle_error(ex, "subscription_dispatch")
      end

      # Leaves every channel the socket has joined, as a "leave" event for
      # each would, so each channel's `handle_leave` and `after_leave` run
      # and the socket's presence is untracked. Called once when the socket
      # disconnects.
      def leave_every_channel(client_socket) : Nil
        list_of_joined_subscriptions = subscriptions.to_a
        subscriptions.clear
        # Every place is given back before any channel hears of the leave,
        # so a channel callback that raises cannot keep a place taken.
        list_of_joined_subscriptions.each { |topic, _channel| ChannelSubscriberCounts.give_back_place_in(topic) }
        list_of_joined_subscriptions.each { |_topic, channel| channel.unsubscribe_from_channel(client_socket) }
      end

      private def join(client_socket : ClientSocket, message : ChannelDelivery) : Nil
        topic = message.topic || raise KeyError.new("Missing hash key: \"topic\"")
        return if subscriptions.has_key?(topic)
        if channel = client_socket.class.get_topic_channel(WebSockets.topic_path(topic))
          add_subscription(client_socket, topic, channel, message)
        end
      rescue ex : Exception
        Log.error(exception: ex) { "Error joining channel #{topic}: #{ex.message}" }
        client_socket.handle_error(ex, "channel_join")
      end

      # Joins *channel* (its `handle_joined`, presence and `after_join`) and
      # stores the subscription. Every path that adds a subscription or
      # presence goes through here. A join can yield (a `handle_joined` that
      # queries a database), and the socket's disconnect cleanup can start
      # meanwhile and leave every channel before this one is stored; so once
      # the cleanup has started, the join is undone, and nothing a
      # disconnecting socket adds outlives it.
      #
      # Before the channel hears of the join, it is refused when the socket
      # already holds `websockets.max_channels_per_socket` channels, or the
      # topic already holds `websockets.max_subscribers_per_channel` sockets
      # (see `ChannelSubscriberCounts`). Each stored subscription holds one
      # place in its topic, given back whenever it is removed.
      private def add_subscription(client_socket : ClientSocket, topic : String, channel : Channel, message : ChannelDelivery) : Nil
        websockets_config = Amber.settings.websockets
        if subscriptions.size >= websockets_config.max_channels_per_socket
          Log.debug { "Socket #{client_socket.id} holds #{subscriptions.size} channels; the join of #{topic} was refused" }
          tell_client_join_refused(client_socket, topic, REASON_TOO_MANY_CHANNELS)
          return
        end
        unless ChannelSubscriberCounts.take_place_in?(topic, websockets_config.max_subscribers_per_channel)
          Log.debug { "Channel #{topic} is full; the join of socket #{client_socket.id} was refused" }
          tell_client_join_refused(client_socket, topic, REASON_CHANNEL_FULL)
          return
        end

        # The place is given back whatever the join raises (a channel's
        # `on_error` can raise while it hears of a refusal), so no join
        # keeps a place it did not store.
        begin
          join_error = message.request_join(channel, client_socket, topic)
        rescue ex : Exception
          ChannelSubscriberCounts.give_back_place_in(topic)
          raise ex
        end
        if join_error
          # Refused by the channel's `handle_joined`: the socket stays
          # unsubscribed, its own error hook hears about it, and its client
          # is told, so a client library can tell a refusal from a lost join.
          ChannelSubscriberCounts.give_back_place_in(topic)
          client_socket.handle_error(join_error, "channel_join")
          tell_client_join_refused(client_socket, topic)
          return
        end
        subscriptions[topic] = channel
        return unless client_socket.disconnecting?

        # The cleanup may already have taken this subscription and left it.
        if added_channel = subscriptions.delete(topic)
          ChannelSubscriberCounts.give_back_place_in(topic)
          added_channel.unsubscribe_from_channel(client_socket)
        end
      end

      # Sends the client `{"event":"join_refused","topic":...}`. A join the
      # channel's `handle_joined` refused carries no reason: that reason
      # stays on the server. A join refused by a limit names the limit in
      # `reason`, so the client knows to leave a channel or try later.
      private def tell_client_join_refused(client_socket, topic : String, reason : String? = nil) : Nil
        client_socket.socket.send(JoinRefusedReply.new(topic, reason).to_json)
      rescue ex : Amber::TLS::WireError
        Log.debug(exception: ex) { "The client refused the join of #{topic} was gone" }
      end

      private def message(client_socket : ClientSocket, message : ChannelDelivery) : Nil
        topic = message.topic || raise KeyError.new("Missing hash key: \"topic\"")
        if channel = subscriptions[topic]?
          channel.dispatch(client_socket, message)
        end
      rescue ex : Exception
        if channel
          channel.report_delivery_error(ex, client_socket)
        else
          client_socket.handle_error(ex, "channel_message")
        end
        Log.error(exception: ex) { "Error handling message in channel #{topic}: #{ex.message}" }
      end

      private def leave(client_socket : ClientSocket, message : ChannelDelivery) : Nil
        topic = message.topic || raise KeyError.new("Missing hash key: \"topic\"")
        if channel = subscriptions.delete(topic)
          # A leave callback may yield to a pending publication. Retire the
          # membership first, as leave_every_channel does on disconnect.
          ChannelSubscriberCounts.give_back_place_in(topic)
          channel.unsubscribe_from_channel(client_socket)
        end
      rescue ex : Exception
        Log.error(exception: ex) { "Error leaving channel #{topic}: #{ex.message}" }
        client_socket.handle_error(ex, "channel_leave")
      end
    end
  end
end
