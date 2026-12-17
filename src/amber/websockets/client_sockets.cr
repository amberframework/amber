require "beryl/crypto"

module Amber
  module WebSockets
    #
    # Manages the entire collection of ClientSockets.  Manages periodic timers for socket connections (heartbeat).
    # Also manages disconnected connection state for reconnection recovery.
    #
    module ClientSockets
      extend self
      Log = ::Log.for(self)

      @@client_sockets = Hash(String, ClientSocket).new
      @@client_sockets_mutex = Mutex.new

      # The pub/sub topic a session's end is announced on, for the other
      # server processes that share the pub/sub adapter.
      SESSION_ENDED_TOPIC = "amber:websockets:session_ended"

      # The event of a session-end announcement; its payload is the ended
      # session's digest, a string.
      SESSION_ENDED_EVENT = "session_ended"

      # The pub/sub adapter this process listens to for announced session ends.
      @@session_end_adapter : Amber::Adapters::PubSubAdapter?

      # Tracks recently disconnected connections for reconnection recovery.
      # Keys are connection_id values, values hold the disconnect time, buffered messages,
      # and the list of topic subscriptions the socket had.
      @@disconnected_connections = Hash(String, DisconnectedConnection).new
      @@disconnected_mutex = Mutex.new

      # `session_digest` of each session that was destroyed or given a new id,
      # with the time this process learned it. See `end_connections_of_session`.
      @@ended_session_digests = Hash(String, Time).new

      # Maximum number of messages to buffer per disconnected connection.
      @@max_message_buffer_size : UInt32 = ClientSocket::DEFAULT_MESSAGE_BUFFER_SIZE.to_u32

      # How long a disconnected connection can be reconnected.
      @@reconnect_window : Time::Span = ClientSocket::RECONNECT_WINDOW

      def add_client_socket(client_socket)
        listen_for_announced_session_ends
        @@client_sockets_mutex.synchronize { @@client_sockets[client_socket.id] = client_socket }

        # At each heartbeat: close the connection when its session has ended,
        # otherwise send ping and receive pong control frames, to prevent
        # stale connections: https://tools.ietf.org/html/rfc6455#section-5.5.2
        spawn do
          while client_socket && !client_socket.socket.closed?
            sleep Amber.settings.websockets.heartbeat_interval_seconds.seconds
            # A peer can finish closing while this fiber sleeps. A failure
            # during the write itself still belongs to ClientSocket#beat.
            break if client_socket.socket.closed?
            client_socket.heartbeat
          end
        end
      end

      def remove_client_socket(client_socket)
        @@client_sockets_mutex.synchronize { @@client_sockets.delete(client_socket.id) }
      end

      def client_sockets
        @@client_sockets
      end

      def get_subscribers_for_topic(topic)
        @@client_sockets_mutex.synchronize do
          @@client_sockets.select do |_, client_socket|
            # Check if the client socket is subscribed to this specific topic
            client_socket.subscribed_to_topic?(topic.to_s)
          end
        end
      end

      # Stores the state of a disconnected connection so it can be recovered
      # when the client reconnects within the reconnection window. A
      # connection with no `ClientSocket#recovery_identity` has no owner to
      # recover it, so nothing is stored for it.
      def track_disconnection(client_socket)
        recovery_identity = client_socket.recovery_identity
        return if recovery_identity.nil?
        return if client_socket.session_ended?

        @@disconnected_mutex.synchronize do
          return if ended_digest?(session_digest(recovery_identity))

          @@disconnected_connections[client_socket.connection_id] = DisconnectedConnection.new(
            connection_id: client_socket.connection_id,
            disconnected_at: Time.utc,
            list_of_subscribed_topics: Array(String).new,
            list_of_buffered_messages: Array(String).new,
            recovery_identity: recovery_identity
          )
        end

        # Schedule cleanup after the reconnection window expires
        spawn do
          sleep @@reconnect_window
          @@disconnected_mutex.synchronize do
            if entry = @@disconnected_connections[client_socket.connection_id]?
              if Time.utc - entry.disconnected_at >= @@reconnect_window
                @@disconnected_connections.delete(client_socket.connection_id)
              end
            end
          end
        end
      end

      # Buffers a message for a disconnected connection. If the buffer is full,
      # the oldest message is dropped.
      def buffer_message(connection_id : String, message : String) : Nil
        @@disconnected_mutex.synchronize do
          if entry = @@disconnected_connections[connection_id]?
            return if @@max_message_buffer_size == 0_u32
            messages = entry.list_of_buffered_messages
            messages.shift if messages.size >= @@max_message_buffer_size
            messages << message
          end
        end
      end

      # Takes the entry of a disconnected connection, with its buffered
      # messages, for the client that reconnects. Returns the entry when
      # *connection_id* is found, is still within the reconnection window and
      # was recorded for *recovery_identity* (see
      # `ClientSocket#recovery_identity`); otherwise returns nil. A nil
      # identity names no owner and never matches. An entry recorded for
      # another identity is left as it is, for its owner. Call it only for a
      # connection that `on_connect` has accepted.
      def recover_connection(connection_id : String, recovery_identity : String?) : DisconnectedConnection?
        return nil if recovery_identity.nil?

        # Crystal 1.20 needs a concrete block result for Mutex#synchronize.
        recovered : DisconnectedConnection? = nil
        @@disconnected_mutex.synchronize do
          recovered = take_recoverable_connection(connection_id, recovery_identity, Time.utc)
          nil
        end
        recovered
      end

      # Both the owner check and the removal run under the disconnected
      # registry lock. An entry expires exactly at the end of its window.
      private def take_recoverable_connection(connection_id : String, recovery_identity : String, now : Time) : DisconnectedConnection?
        return nil if ended_digest?(session_digest(recovery_identity))

        entry = @@disconnected_connections[connection_id]?
        return nil unless entry
        if now - entry.disconnected_at >= @@reconnect_window
          @@disconnected_connections.delete(connection_id)
          return nil
        end
        return nil unless entry.recovery_identity == recovery_identity

        @@disconnected_connections.delete(connection_id)
        entry
      end

      # Ends the WebSocket connections of the session *session_id* names.
      # The session stores call it when a session is destroyed or given a
      # new id.
      #
      # In this process, from this moment: every open connection that was
      # opened with that session is closed with code 1008 (policy
      # violation), every disconnected connection recorded for it is
      # forgotten, a handshake still in progress with it is closed when it
      # completes, and for one reconnection window nothing is recorded for
      # it and nothing is recovered with it. The closes run in fibers of
      # their own, so the request that ended the session never waits on a
      # socket.
      #
      # In the other processes: when a pub/sub adapter is configured, the end
      # is announced on `SESSION_ENDED_TOPIC` and each process does the same
      # on receiving it. Without one, a connection in another process ends at
      # its next message or heartbeat when the session store is shared (see
      # `Amber::Router::Session::AbstractStore#id_from_request_live?`), and
      # lives until it disconnects when the session is kept in the cookie.
      def end_connections_of_session(session_id : String?) : Nil
        return if session_id.nil?

        digest = session_digest(session_id)
        end_connections_of_digest(digest)
        announce_session_end(digest)
      end

      # What a session's end is matched and announced by: the SHA-256 digest
      # of the id in hexadecimal, so the session id itself never travels
      # through the pub/sub adapter. Beryl computes it, so a build with
      # `-Dwithout_openssl` has it too.
      def session_digest(session_id : String) : String
        ::Beryl::Crypto::V1::SHA256.digest(session_id.to_slice).hexstring
      end

      # Whether this process learned, within the reconnection window, that
      # the session *session_id* names was destroyed or given a new id.
      def session_ended?(session_id : String) : Bool
        digest = session_digest(session_id)
        @@disconnected_mutex.synchronize { ended_digest?(digest) }
      end

      private def end_connections_of_digest(digest : String) : Nil
        @@disconnected_mutex.synchronize do
          now = Time.utc
          @@ended_session_digests.reject! { |_digest, ended_at| now - ended_at >= @@reconnect_window }
          @@ended_session_digests[digest] = now
          @@disconnected_connections.reject! { |_connection_id, entry| session_digest(entry.recovery_identity) == digest }
        end

        list_of_sockets_to_close = @@client_sockets_mutex.synchronize do
          @@client_sockets.values.select { |client_socket| client_socket.session_digest_at_handshake == digest }
        end
        list_of_sockets_to_close.each do |client_socket|
          spawn { client_socket.disconnect_for_ended_session }
        end
      end

      # Call it holding `@@disconnected_mutex`.
      private def ended_digest?(digest : String) : Bool
        ended_at = @@ended_session_digests[digest]?
        !ended_at.nil? && Time.utc - ended_at < @@reconnect_window
      end

      # Tells the other server processes, when a pub/sub adapter is
      # configured. A failing adapter is logged: it never fails the request
      # that ended the session.
      # collar: none, end_connections_of_session calls it; authorization_boundaries_spec.cr covers the announcement, its event and digest, and ignored announcements
      private def announce_session_end(digest : String) : Nil
        if pubsub_adapter = Amber::Server.instance.adapter_based_pubsub
          pubsub_adapter.publish(SESSION_ENDED_TOPIC, "amber", Message.new(SESSION_ENDED_EVENT, SESSION_ENDED_TOPIC, digest))
        end
      rescue ex : Exception
        Log.error(exception: ex) { "Could not announce a session's end to the other server processes" }
      end

      # Subscribes, once per pub/sub adapter, to the session ends the other
      # server processes announce.
      private def listen_for_announced_session_ends : Nil
        pubsub_adapter = Amber::Server.instance.adapter_based_pubsub
        return if pubsub_adapter.nil? || pubsub_adapter.same?(@@session_end_adapter)

        @@session_end_adapter = pubsub_adapter
        pubsub_adapter.subscribe(SESSION_ENDED_TOPIC) do |_sender_id, message|
          if digest = announced_session_digest(message)
            end_connections_of_digest(digest)
          end
        end
      rescue ex : Exception
        Log.error(exception: ex) { "Could not listen for the session ends other server processes announce" }
      end

      # The session digest an announcement carries, or nil when *message* is
      # not a session-end announcement with a string payload.
      private def announced_session_digest(message : Message) : String?
        return unless message.event == SESSION_ENDED_EVENT
        message.payload_as(String)
      rescue JSON::ParseException
        nil
      end

      # Returns whether a disconnected connection exists for the given connection_id.
      def has_disconnected_connection?(connection_id : String) : Bool
        @@disconnected_mutex.synchronize do
          @@disconnected_connections.has_key?(connection_id)
        end
      end

      # Configures the reconnection window duration.
      def reconnect_window=(duration : Time::Span)
        @@reconnect_window = duration
      end

      # Accepts the existing signed setting at the validation boundary.
      def max_message_buffer_size=(size : Int32) : UInt32
        if size < 0
          raise ArgumentError.new("WebSocket message buffer size must be nonnegative, got #{size}")
        end
        configure_message_capacity(size.to_u32)
      end

      # Configures zero through Int32::MAX entries, the Array size limit.
      # Shrinking retains the newest messages. Zero discards every queued message.
      def max_message_buffer_size=(size : UInt32) : UInt32
        configure_message_capacity(size)
      end

      private def configure_message_capacity(size : UInt32) : UInt32
        if size > Int32::MAX
          raise ArgumentError.new("WebSocket message buffer size must be at most #{Int32::MAX}, got #{size}")
        end
        @@disconnected_mutex.synchronize do
          if size < @@max_message_buffer_size
            @@disconnected_connections.each_value do |entry|
              messages = entry.list_of_buffered_messages
              while messages.size > size
                messages.shift
              end
            end
          end
          @@max_message_buffer_size = size
        end
      end

      # Clears all disconnected connection state. Useful for testing.
      def clear_disconnected_connections
        @@disconnected_mutex.synchronize do
          @@disconnected_connections.clear
          @@ended_session_digests.clear
        end
      end
    end

    # Holds the state of a disconnected connection for recovery.
    record DisconnectedConnection,
      connection_id : String,
      disconnected_at : Time,
      list_of_subscribed_topics : Array(String),
      list_of_buffered_messages : Array(String),
      # Who the connection belonged to, as its socket's `recovery_identity`
      # gave it when it disconnected.
      recovery_identity : String
  end
end
