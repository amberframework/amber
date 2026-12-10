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
      property subscriptions = Hash(String, Channel).new

      def dispatch(client_socket, message)
        event = message["event"]?
        return unless event

        case event
        when "join"    then join client_socket, message
        when "message" then message client_socket, message
        when "leave"   then leave client_socket, message
        else
          Log.error { "Uncaptured event #{event}" }
        end
      rescue ex : Exception
        Log.error(exception: ex) { "Error dispatching event '#{message["event"]?}' for socket #{client_socket.id}: #{ex.message}" }
        client_socket.handle_error(ex, "subscription_dispatch")
      end

      # Leaves every channel the socket has joined, as a "leave" event for
      # each would, so each channel's `handle_leave` and `after_leave` run
      # and the socket's presence is untracked. Called once when the socket
      # disconnects.
      def leave_every_channel(client_socket) : Nil
        list_of_joined_channels = subscriptions.values
        subscriptions.clear
        list_of_joined_channels.each(&.unsubscribe_from_channel(client_socket))
      end

      private def join(client_socket, message)
        return if subscriptions[message["topic"]]?
        if channel = client_socket.class.get_topic_channel(WebSockets.topic_path(message["topic"]))
          add_subscription(client_socket, message["topic"].as_s, channel, message)
        end
      rescue ex : Exception
        Log.error(exception: ex) { "Error joining channel #{message["topic"]?}: #{ex.message}" }
        client_socket.handle_error(ex, "channel_join")
      end

      # Joins *channel* (its `handle_joined`, presence and `after_join`) and
      # stores the subscription. Every path that adds a subscription or
      # presence goes through here. A join can yield (a `handle_joined` that
      # queries a database), and the socket's disconnect cleanup can start
      # meanwhile and leave every channel before this one is stored; so once
      # the cleanup has started, the join is undone, and nothing a
      # disconnecting socket adds outlives it.
      private def add_subscription(client_socket, topic : String, channel : Channel, message) : Nil
        if join_error = channel.error_refusing_join(client_socket, message, topic)
          # Refused by the channel's `handle_joined`: the socket stays
          # unsubscribed, its own error hook hears about it, and its client
          # is told, so a client library can tell a refusal from a lost join.
          client_socket.handle_error(join_error, "channel_join")
          tell_client_join_refused(client_socket, topic)
          return
        end
        subscriptions[topic] = channel
        return unless client_socket.disconnecting?

        # The cleanup may already have taken this subscription and left it.
        if added_channel = subscriptions.delete(topic)
          added_channel.unsubscribe_from_channel(client_socket)
        end
      end

      # Sends the client `{"event":"join_refused","topic":...}`. It says
      # only that the join was refused: the reason stays on the server.
      private def tell_client_join_refused(client_socket, topic : String) : Nil
        client_socket.socket.send({"event" => "join_refused", "topic" => topic}.to_json)
      rescue ex : IO::Error
        Log.debug(exception: ex) { "The client refused the join of #{topic} was gone" }
      end

      private def message(client_socket, message)
        if channel = subscriptions[message["topic"].as_s]?
          channel.dispatch(client_socket, message)
        end
      rescue ex : Exception
        topic = message["topic"]?.try(&.as_s) || "unknown"
        if channel = subscriptions[topic]?
          channel.on_error(ex, client_socket)
        end
        Log.error(exception: ex) { "Error handling message in channel #{topic}: #{ex.message}" }
        client_socket.handle_error(ex, "channel_message")
      end

      private def leave(client_socket, message)
        if channel = subscriptions[message["topic"].as_s]?
          channel.unsubscribe_from_channel(client_socket)
          subscriptions.delete(message["topic"].as_s)
        end
      rescue ex : Exception
        Log.error(exception: ex) { "Error leaving channel #{message["topic"]?}: #{ex.message}" }
        client_socket.handle_error(ex, "channel_leave")
      end
    end
  end
end
