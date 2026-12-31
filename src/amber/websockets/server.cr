module Amber
  module WebSockets
    module Server
      extend self
      Log = ::Log.for(self)

      # Builds the upgrade handler for a socket route.
      # collar: none, extend self exposes .create_endpoint. The reconnect cases in authorization_boundaries_spec.cr drive it.
      def create_endpoint(path, app_socket)
        Log.info { "Socket listening at #{path}" }
        Handler.new(path) do |socket, context|
          # A client that reconnects names its earlier connection in the query.
          # The name is only kept here: every connection starts under an id
          # of its own, so `on_connect` never runs under an id its client
          # chose, and takes the earlier id (below) once it is authorized
          # and its owner matches.
          reconnection_id = context.request.query_params["connection_id"]?
          instance = app_socket.new(socket, context)

          # A refused connection is closed and nothing else happens to it: it
          # is never registered, reads no message, recovers nothing and gets
          # no `on_disconnect`.
          unless connection_authorized?(instance)
            socket.close(HTTP::WebSocket::CloseCode::PolicyViolation, "Unauthorized")
            next
          end

          # A connection whose session ended while `on_connect` ran (a
          # sign-out in another tab, say) is closed the same way.
          if instance.session_ended?
            socket.close(HTTP::WebSocket::CloseCode::PolicyViolation, "Session ended")
            next
          end

          recovered = nil
          if reconnection_id
            # Not this client's to recover (another owner, no owner, or
            # another connection took it first): it continues as the new
            # connection it already is, and the entry stays for its owner.
            recovered = ClientSockets.recover_connection(reconnection_id, instance.recovery_identity)
            instance.adopt_connection_id(reconnection_id) if recovered
          end

          ClientSockets.add_client_socket(instance)

          # Asked again now that the connection is registered: a session
          # that ended between the check above and the registration found
          # no connection to close, and one that ends from here on finds
          # this one.
          next if instance.disconnect_if_session_ended

          # If this is a reconnection, flush buffered messages and invoke callback
          if recovered
            recovered.list_of_buffered_messages.each do |buffered_msg|
              socket.send(buffered_msg)
            rescue ex : Amber::TLS::WireError
              Log.error(exception: ex) { "Failed to send buffered message during reconnection" }
            end
            instance.on_reconnect
          end

          # Text messages arrive as bytes; `ClientSocket#on_text_bytes`
          # makes a String only for a socket that does not read the bytes.
          if socket.is_a?(Connection)
            socket.on_text_bytes do |payload|
              instance.on_text_bytes(payload) unless instance.disconnect_if_session_ended
            end
          else
            socket.on_message do |message|
              instance.on_message(message) unless instance.disconnect_if_session_ended
            end
          end

          # Also fires when a read fails, for instance after the heartbeat has
          # closed a dead wire; the cleanup runs once either way.
          socket.on_close do
            instance.clean_up_after_disconnect
          end
        end
      end

      # Whether *instance*'s `on_connect` accepts the connection. An
      # `on_connect` that raises refuses it, and the error goes to the
      # socket's `handle_error`.
      private def connection_authorized?(instance) : Bool
        instance.authorized? ? true : false
      rescue ex : Exception
        Log.error(exception: ex) { "on_connect raised; the connection is refused" }
        instance.handle_error(ex, "on_connect")
        false
      end

      # Upgrades socket routes like `HTTP::WebSocketHandler`, but reads every
      # connection through a `BoundedProtocol`, so each message is capped at
      # `Amber.settings.params.max_websocket_message_bytes` while it arrives,
      # and hands each connection over as a `Connection`.
      #
      # It also accepts a WebSocket over HTTP/2 (RFC 8441): an extended
      # CONNECT with `:protocol websocket` is answered 200, with no
      # `Sec-WebSocket-Accept`, and the WebSocket frames then travel in the
      # stream's DATA frames. The socket route, the `ClientSocket` and its
      # channels are the same for both.
      class Handler < HTTP::WebSocketHandler
        def initialize(@path : String, &@proc : HTTP::WebSocket, HTTP::Server::Context -> Void)
          Amber::Server.router.add_socket_route(@path, self)
        end

        def call(context) : Nil
          request = context.request
          is_over_http2 = request.opens_websocket_over_http2?
          return call_next(context) unless is_over_http2 || Amber::Support::ConnectionHeader.upgrades_to_websocket?(request.headers)

          response = context.response
          # Before anything is switched: a page of another site may not open
          # this socket with the visitor's cookies (see `HandshakeOrigin`).
          unless HandshakeOrigin.new(Amber.settings.websockets).allows?(request)
            Log.warn { "Refused a WebSocket handshake at #{@path} from origin #{request.headers["Origin"]?.inspect}" }
            response.respond_with_status(:forbidden)
            return
          end

          version = request.headers["Sec-WebSocket-Version"]?
          unless version == HTTP::WebSocket::Protocol::VERSION
            response.status = :upgrade_required
            response.headers["Sec-WebSocket-Version"] = HTTP::WebSocket::Protocol::VERSION
            return
          end

          key = request.headers["Sec-WebSocket-Key"]?
          unless is_over_http2 || valid_handshake_key?(key)
            refuse_handshake(response)
            return
          end

          # RFC 6455 section 4.2.1: the opening handshake is a GET that carries
          # no body. Over HTTP/1.1 both matter at the upgrade decision. A
          # non-GET method means the request is not an opening handshake, so it
          # is refused rather than upgraded. A declared body would stay on the
          # connection after the headers, and `response.upgrade` would then read
          # those leftover bytes as WebSocket frames, so a handshake that
          # declares one is refused too. Each is judged by the headers the
          # request declares, before switching protocols, rather than by reading
          # the body. (Over HTTP/2 the pseudo-method is CONNECT — RFC 8441
          # extended CONNECT — and the body travels in DATA frames, so no bytes
          # are left on the connection to misread; neither check applies there.)
          unless is_over_http2
            host = request.headers["Host"]?
            if request.method != "GET" || !supports_upgrade?(request.version) || !host || host.strip.empty?
              refuse_handshake(response)
              return
            end

            declared_body_length = request.content_length
            if request.headers.has_key?("Transfer-Encoding") || (declared_body_length && declared_body_length > 0)
              refuse_handshake(response)
              return
            end
          end

          # Check the query before switching protocols, so an oversized query
          # is answered with 400 rather than after the 101 (or 200) response.
          request.query_params

          if is_over_http2
            # RFC 8441 section 5: a 2xx answers the extended CONNECT, and the
            # stream carries the WebSocket from then on.
            response.status = :ok
          elsif key
            response.status = :switching_protocols
            response.headers["Upgrade"] = "websocket"
            response.headers["Connection"] = "Upgrade"
            response.headers["Sec-WebSocket-Accept"] = HTTP::WebSocket::Protocol.key_challenge(key)
          end
          if protocol = sec_websocket_protocol(request)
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
            if io.is_a?(Amber::HTTP2::StreamTunnel)
              # A server drain closes the WebSocket with 1001 (Going Away)
              # at once; the client answers, `run` returns and the stream
              # ends, rather than waiting out the drain timeout.
              io.on_drain { ws_session.close(HTTP::WebSocket::CloseCode::GoingAway, "The server is shutting down") }
            end
            @proc.call(ws_session, context)
            ws_session.run
          end
        end

        # HTTP/1.x has a single minor digit. The stock parser currently
        # supports 1.0 and 1.1. Other request sources can pass a later 1.x.
        # HTTP/2 uses extended CONNECT instead of this Upgrade check.
        private def supports_upgrade?(version : String) : Bool
          version.bytesize == 8_u8 && version.starts_with?("HTTP/1.") && 49_u8 <= version.byte_at(7) <= 57_u8
        end

        # Preserve the headers already installed by the application pipeline.
        private def refuse_handshake(response : HTTP::Server::Response) : Nil
          response.status = :bad_request
          response.content_type = "text/plain"
          response.print "400 Bad Request\n"
        end

        # RFC 6455 section 4.2.1 requires a Base64 nonce of exactly 16
        # bytes. Check the encoded size before allocating the decoded bytes.
        private def valid_handshake_key?(key : String?) : Bool
          return false unless key && key.bytesize == 24 && key.ends_with?("==")

          nonce = Base64.decode(key)
          nonce.size == 16 && Base64.strict_encode(nonce) == key
        rescue Base64::Error
          false
        end
      end
    end

    # Helper method to get the path of a topic
    def self.topic_path(topic)
      topic.to_s.split(":")[0..-2].join(":")
    end
  end
end
