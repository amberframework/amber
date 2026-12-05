module Amber
  module WebSockets
    module Server
      extend self
      Log = ::Log.for(self)

      def create_endpoint(path, app_socket)
        Log.info { "Socket listening at #{path}" }
        Handler.new(path) do |socket, context|
          # Check for a reconnection attempt via query parameter
          reconnection_id = context.request.query_params["connection_id"]?
          recovered = nil

          if reconnection_id
            recovered = ClientSockets.recover_connection(reconnection_id)
          end

          if recovered && reconnection_id
            instance = app_socket.new(socket, context, reconnection_id.not_nil!)
          else
            instance = app_socket.new(socket, context)
          end

          socket.close && next unless instance.authorized?

          ClientSockets.add_client_socket(instance)

          # If this is a reconnection, flush buffered messages and invoke callback
          if recovered
            recovered.list_of_buffered_messages.each do |buffered_msg|
              begin
                socket.send(buffered_msg)
              rescue ex : IO::Error
                Log.error(exception: ex) { "Failed to send buffered message during reconnection" }
              end
            end
            instance.on_reconnect
          end

          # Text messages arrive as bytes; `ClientSocket#on_text_bytes`
          # makes a String only for a socket that does not read the bytes.
          if socket.is_a?(Connection)
            socket.on_text_bytes do |payload|
              instance.on_text_bytes(payload)
            end
          else
            socket.on_message do |message|
              instance.on_message(message)
            end
          end

          # Also fires when a read fails, for instance after the heartbeat has
          # closed a dead wire; the cleanup runs once either way.
          socket.on_close do
            instance.clean_up_after_disconnect
          end
        end
      end

      # Upgrades socket routes like `HTTP::WebSocketHandler`, but reads every
      # connection through a `BoundedProtocol`, so each message is capped at
      # `Amber.settings.params.max_websocket_message_bytes` while it arrives,
      # and hands each connection over as a `Connection`.
      class Handler < HTTP::WebSocketHandler
        def initialize(@path : String, &@proc : HTTP::WebSocket, HTTP::Server::Context -> Void)
          Amber::Server.router.add_socket_route(@path, self)
        end

        def call(context) : Nil
          return call_next(context) unless websocket_upgrade_request?(context.request)

          response = context.response
          version = context.request.headers["Sec-WebSocket-Version"]?
          unless version == HTTP::WebSocket::Protocol::VERSION
            response.status = :upgrade_required
            response.headers["Sec-WebSocket-Version"] = HTTP::WebSocket::Protocol::VERSION
            return
          end

          key = context.request.headers["Sec-WebSocket-Key"]?
          unless key
            response.respond_with_status(:bad_request)
            return
          end

          # Check the query before switching protocols, so an oversized query
          # is answered with 400 rather than after the 101 response.
          context.request.query_params

          response.status = :switching_protocols
          response.headers["Upgrade"] = "websocket"
          response.headers["Connection"] = "Upgrade"
          response.headers["Sec-WebSocket-Accept"] = HTTP::WebSocket::Protocol.key_challenge(key)
          if protocol = sec_websocket_protocol(context.request)
            response.headers["Sec-WebSocket-Protocol"] = protocol
          end

          max_message_bytes = Amber.settings.params.max_websocket_message_bytes
          response.upgrade do |io|
            protocol_reader = BoundedProtocol.new(io, max_message_bytes, sync_close: false)
            # Keep this a `Connection`, never a plain `HTTP::WebSocket`: the
            # byte path (`ClientSocket#on_text_bytes`) depends on it, and
            # spec/amber/websockets/server_spec.cr (".create_endpoint hands
            # each connection to the socket as a Connection") is the spec
            # that fails if it changes. When a merge touches this line, keep
            # `Connection.new` and put the new code after it.
            ws_session = Connection.new(protocol_reader)
            @proc.call(ws_session, context)
            ws_session.run
          end
        end
      end
    end

    # Helper method to get the path of a topic
    def self.topic_path(topic)
      topic.to_s.split(":")[0..-2].join(":")
    end
  end
end
