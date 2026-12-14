module Amber
  module WebSockets
    # `ClientSocket` struct maps a user to an [HTTP::WebSocket](https://crystal-lang.org/api/0.22.0/HTTP/WebSocket.html).  For every websocket connection
    # there will be an associated ClientSocket.  Authentication and authorization happen within the `ClientSocket`.  `ClientSocket` will subscribe to `Channel`s,
    # where incoming and outgoing messages are routed through.
    #
    # Example:
    #
    # ```
    # struct UserSocket < Amber::WebSockets::ClientSocket
    #   channel "user_channel:*", UserChannel
    #   channel "room_channel:*", RoomChannel
    #
    #   # Optional: override the default decoder
    #   def self.decoder
    #     Amber::WebSockets::Decoders::TextDecoder.new
    #   end
    #
    #   def on_connect
    #     return some_auth_method!
    #   end
    # end
    # ```
    abstract struct ClientSocket
      Log = ::Log.for(self)

      # Store channel classes (not instances) at class level
      @@registered_channel_classes = Array(NamedTuple(path: String, channel_class: Channel.class)).new

      MAX_SOCKET_IDLE_TIME = 100.seconds

      # Default reconnection window: how long a disconnected socket can reconnect
      # and recover buffered messages.
      RECONNECT_WINDOW = 60.seconds

      # Default maximum number of messages to buffer during a disconnection.
      DEFAULT_MESSAGE_BUFFER_SIZE = 100

      protected getter id : String
      getter socket : HTTP::WebSocket
      protected getter context : HTTP::Server::Context
      protected getter raw_params : Amber::Router::Params
      protected getter params : Amber::Validators::Params
      protected getter session : Amber::Router::Session::AbstractStore?
      protected getter cookies : Amber::Router::Cookies::Store?
      private property pongs = Array(Time).new
      private property pings = Array(Time).new

      # A stable identifier that persists across reconnections.
      # When a client reconnects, it can present its connection_id to
      # resume a previous session.
      getter connection_id : String

      # Each socket instance has its own channels (instances created from registered classes)
      property channels = Hash(String, Channel).new

      # Shared by every copy of this struct, so the disconnect cleanup runs
      # once per connection whichever copy reaches it first.
      @disconnect_latch = DisconnectLatch.new

      # The id of the session the handshake's cookie carried, when that
      # session existed at the handshake; nil for a handshake that brought
      # no session or one that had already ended. A connection with one is
      # closed with code 1008 when that session ends.
      protected getter session_id_at_handshake : String?

      # `ClientSockets.session_digest` of `session_id_at_handshake`: what a
      # session's end is matched and announced by.
      protected getter session_digest_at_handshake : String?

      # Records that a socket's disconnect cleanup has started. It is a class,
      # not part of the struct, so the copies of a `ClientSocket` held by
      # `ClientSockets`, the heartbeat fiber and the server's `on_close`
      # callback all share one latch.
      private class DisconnectLatch
        @claimed = Atomic(Bool).new(false)

        # Returns `true` for the first caller only.
        def claim : Bool
          !@claimed.swap(true)
        end

        # Returns whether the cleanup has started.
        def claimed? : Bool
          @claimed.get
        end
      end

      # Add a channel class for this socket type to register
      def self.channel(channel_path, channel_class)
        @@registered_channel_classes.push({path: channel_path, channel_class: channel_class})
      end

      def self.channels
        @@registered_channel_classes
      end

      def self.get_topic_channel(topic_path)
        topic_channels = @@registered_channel_classes.select { |ch| WebSockets.topic_path(ch[:path]) == topic_path }
        return topic_channels[0][:channel_class].new(topic_path) if !topic_channels.empty?
      end

      # Returns the decoder instance for this socket type.
      # Override in subclasses to use a different decoder.
      #
      # Example:
      #
      # ```
      # struct BinarySocket < Amber::WebSockets::ClientSocket
      #   def self.decoder
      #     Amber::WebSockets::Decoders::BinaryDecoder.new
      #   end
      # end
      # ```
      def self.decoder : Decoders::Decoder
        Decoders::JsonDecoder.new
      end

      # Helper method to get a channel instance for this socket
      def get_channel(path : String) : Channel?
        @channels[path]?
      end

      # Broadcast a message to all subscribers of the topic
      #
      # ```
      # UserSocket.broadcast("message", "chats_room:1", "msg:new", {"message" => "test"})
      # ```
      def self.broadcast(event : String, topic : String, subject : String, payload : Hash)
        if channel_class = get_topic_channel(WebSockets.topic_path(topic))
          # Create a temporary instance for broadcasting
          channel = channel_class.class.new(WebSockets.topic_path(topic))
          channel.rebroadcast!({
            "event"   => event,
            "topic"   => topic,
            "subject" => subject,
            "payload" => payload,
          })
        end
      end

      def initialize(@socket, @context)
        @id = UUID.random.to_s
        @connection_id = UUID.random.to_s
        @subscription_manager = SubscriptionManager.new
        @raw_params = @context.params
        @params = Amber::Validators::Params.new(@raw_params)

        # Instantiate channels for this socket from registered channel classes
        @@registered_channel_classes.each do |channel_info|
          topic_path = WebSockets.topic_path(channel_info[:path])
          @channels[topic_path] = channel_info[:channel_class].new(topic_path)
        end

        @socket.on_pong do
          @pongs.push(Time.utc)
          @pongs.delete_at(0) if @pongs.size > 3
        end

        bind_to_session_of_handshake
      end

      # Initialize with an existing connection_id for reconnection.
      def initialize(@socket, @context, @connection_id)
        @id = UUID.random.to_s
        @subscription_manager = SubscriptionManager.new
        @raw_params = @context.params
        @params = Amber::Validators::Params.new(@raw_params)

        # Instantiate channels for this socket from registered channel classes
        @@registered_channel_classes.each do |channel_info|
          topic_path = WebSockets.topic_path(channel_info[:path])
          @channels[topic_path] = channel_info[:channel_class].new(topic_path)
        end

        @socket.on_pong do
          @pongs.push(Time.utc)
          @pongs.delete_at(0) if @pongs.size > 3
        end

        bind_to_session_of_handshake
      end

      private def bind_to_session_of_handshake : Nil
        return if @context.session_untouched_and_absent?

        session_store = @context.session
        return unless session_store.id_from_request_live?

        if session_id = session_store.id_from_request
          @session_id_at_handshake = session_id
          @session_digest_at_handshake = ClientSockets.session_digest(session_id)
        end
      end

      # Whether the session this connection was opened with has ended: it
      # was destroyed or given a new id in this process
      # (`ClientSockets.end_connections_of_session`), another process
      # announced that, or the session store no longer has it. A connection
      # opened with no session has none to end. A store that cannot be read
      # counts as ended: the connection closes and the client connects again.
      protected def session_ended? : Bool
        session_id = @session_id_at_handshake
        return false if session_id.nil?
        return true if ClientSockets.session_ended?(session_id)

        !@context.session.id_from_request_live?
      rescue ex : Exception
        Log.error(exception: ex) { "Socket #{@id} could not ask the session store whether its session still exists; closing it" }
        true
      end

      # Closes the connection with code 1008 when its session has ended, and
      # returns whether it did.
      protected def disconnect_if_session_ended : Bool
        return false if @socket.closed? || disconnecting?
        return false unless session_ended?

        disconnect_for_ended_session
        true
      end

      # Takes the `connection_id` of the earlier connection this one has
      # recovered, so the client keeps the id it knows. Called only after
      # `ClientSockets.recover_connection` handed the entry over.
      protected def adopt_connection_id(connection_id : String) : Nil
        @connection_id = connection_id
      end

      # Authentication and authorization can happen here
      def on_connect : Bool
        true
      end

      # On socket disconnect functionality
      def on_disconnect; end

      # Who this connection belongs to, for connection recovery. A
      # reconnecting client recovers an earlier connection (its
      # `connection_id` and buffered messages) only when `on_connect` accepts
      # the new connection and this value, on the new connection, equals the
      # one the earlier connection had when it disconnected.
      #
      # The default is the id of the session the handshake's cookie carried.
      # So recovery belongs to one session: another visitor cannot recover
      # the connection, nor can anyone once that session is destroyed (at
      # sign-out) or given a new id (`regenerate_session!` at sign-in). A
      # connection opened with a session is closed with code 1008 when that
      # session ends, whatever this method returns. A
      # handshake that brought no session has no identity, nil, and nil
      # never matches: such a connection is not recoverable.
      #
      # Override it to bind recovery to something else, the signed-in user
      # across that user's sessions, say:
      #
      # ```
      # def recovery_identity : String?
      #   session["user_id"]?
      # end
      # ```
      #
      # Whatever it returns must be something only the owner's connections
      # have. A constant makes every connection of the socket the owner of
      # every other.
      def recovery_identity : String?
        @session_id_at_handshake
      end

      # Called when a previously disconnected socket reconnects within the
      # reconnection window. Override to restore channel state, send missed
      # data, or notify other users.
      def on_reconnect; end

      # Called when an error occurs at the socket level (outside of a channel).
      # Override to implement custom error reporting.
      #
      # The default implementation logs the error.
      def on_error(ex : Exception)
        Log.error(exception: ex) { "Socket error for #{@id}: #{ex.message}" }
      end

      # Override to implement custom error handling logic. This is a hook
      # that allows subclasses to report errors to external services.
      def handle_error(ex : Exception, context : String = "unknown")
        Log.error(exception: ex) { "Socket #{@id} error in #{context}: #{ex.message}" }
      end

      protected def session
        @session ||= @context.session
      end

      protected def cookies
        @cookies ||= @context.cookies
      end

      # Sends ping opcode to client : https://tools.ietf.org/html/rfc6455#section-5.5.2
      protected def beat
        # A failing socket raises `IO::Error`, or `Beryl::TLS::Error`
        # from a TLS socket in an app that requires `amber/tls`; both disconnect, so
        # neither escapes and kills the heartbeat fiber. Closing a dead socket
        # writes a close frame to the same wire, which raises again; by then the
        # disconnect cleanup has run and the wire is closed, so that error is
        # logged and dropped too. The macro is expanded when this method is
        # instantiated, after every file is required.
        {% begin %}
          {% wire_errors = Amber::TLS.has_constant?(:Backend) ? "IO::Error | ::Beryl::TLS::Error".id : "IO::Error".id %}
          begin
            @socket.ping
            @pings.push(Time.utc)
            @pings.delete_at(0) if @pings.size > 3
            check_alive!
          rescue ping_error : {{wire_errors}}
            Log.debug(exception: ping_error) { "Heartbeat ping failed for socket #{@id}; disconnecting it" }
            begin
              disconnect!
            rescue close_error : {{wire_errors}}
              Log.debug(exception: close_error) { "Close frame to the dead socket #{@id} failed" }
            end
          end
        {% end %}
      end

      protected def subscribed_to_topic?(topic)
        @subscription_manager.subscriptions.has_key?(topic.to_s)
      end

      # Rechecks membership when the adapter delivers a queued message.
      # collar: none, Channel#joined_by? checks leave and shared paths in reliability_spec.cr
      protected def joined_binding?(topic : String, binding : Channel.class) : Bool
        channel = @subscription_manager.subscriptions[topic]?
        return false unless channel
        !disconnecting? && channel.class == binding
      end

      # Closes the socket, then runs the disconnect cleanup. `close` marks the
      # socket closed before it writes the close frame, so a message read
      # while the cleanup runs (an `on_disconnect` that yields, for instance)
      # is ignored instead of rejoining a channel. When the wire is dead the
      # close frame raises; the server's protocol has then closed the wire
      # (see `BoundedProtocol#close`) and the cleanup still runs.
      protected def disconnect!
        @socket.close unless @socket.closed?
      ensure
        clean_up_after_disconnect
      end

      # Closes the socket with code 1008 (policy violation) because the
      # session it was opened with has ended, then runs the disconnect
      # cleanup. A wire that fails while the close frame is written, or an
      # `on_error` that raises, is logged: nothing reaches the caller.
      protected def disconnect_for_ended_session : Nil
        begin
          @socket.close(HTTP::WebSocket::CloseCode::PolicyViolation, "Session ended") unless @socket.closed?
        rescue ex : Exception
          Log.debug(exception: ex) { "Socket #{@id} failed while closing for an ended session" }
        end
        clean_up_after_disconnect
      rescue ex : Exception
        Log.error(exception: ex) { "Socket #{@id} failed in its disconnect cleanup for an ended session" }
      end

      # One heartbeat: closes the connection when its session has ended,
      # otherwise pings the client. See `websockets.heartbeat_interval_seconds`.
      protected def heartbeat : Nil
        beat unless disconnect_if_session_ended
      end

      # The one cleanup for a socket that has gone away, shared by the peer's
      # close (`on_close` in `Server.create_endpoint`) and the heartbeat's
      # `disconnect!`. It runs once per connection, whichever path is first:
      # it removes the socket from `ClientSockets` (so the presence leaves are
      # not sent back to it), leaves every subscribed channel (which untracks
      # presence), calls `on_disconnect` and records a reconnection entry.
      protected def clean_up_after_disconnect : Nil
        return unless @disconnect_latch.claim

        ClientSockets.remove_client_socket(self)
        begin
          @subscription_manager.leave_every_channel(self)
          on_disconnect
        rescue ex : Exception
          on_error(ex)
          handle_error(ex, "on_disconnect")
        ensure
          ClientSockets.track_disconnection(self)
        end
      end

      # Returns whether the disconnect cleanup has started. Anything added to
      # the socket after that point (see `SubscriptionManager`) is undone.
      protected def disconnecting? : Bool
        @disconnect_latch.claimed?
      end

      protected def authorized?
        on_connect
      end

      # Receives each text message as bytes: a view of the connection's
      # reused message buffer, valid only during this call (see
      # `Connection#on_text_bytes`). The default makes a String and calls
      # `#on_message`; a socket that can read the bytes in place overrides
      # this and allocates nothing per message.
      #
      # It is public, unlike `#on_message`, because Amber's socket endpoint
      # calls it and apps override it in their own namespace, where a
      # protected override could not be called from `Amber::WebSockets::Server`.
      def on_text_bytes(payload : Bytes) : Nil
        on_message(String.new(payload))
      end

      protected def on_message(message)
        if @socket.closed? || disconnecting?
          Log.error { "Ignoring message sent to closed socket" }
        else
          decoded = decode_message(message)
          @subscription_manager.dispatch self, decoded
        end
      rescue ex : Decoders::FrameTooLargeError
        on_error(ex)
        handle_error(ex, "message_decoding")
        @socket.close(HTTP::WebSocket::CloseCode::MessageTooBig, "Message too big") unless @socket.closed?
      rescue ex : Decoders::DecoderError
        on_error(ex)
        handle_error(ex, "message_decoding")
      rescue ex : Exception
        on_error(ex)
        handle_error(ex, "message_handling")
      end

      # Decodes routing fields before the subscription manager sees a message.
      protected def decode_message(message : String) : ChannelDelivery
        ChannelDelivery.new(self.class.decoder, message)
      end

      private def check_alive!
        return unless @pings.size == 3

        # disconnect if no pongs have been received
        #  or no pongs have been received beyond the threshold time
        if @pongs.empty? || (@pings.last - @pongs.first) > MAX_SOCKET_IDLE_TIME
          disconnect!
        end
      end
    end
  end
end
