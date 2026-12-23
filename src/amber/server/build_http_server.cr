require "../http2"
require "./connection_limit"
require "./connection_timeouts"
require "./request_slot_pool"

module Amber
  class Server
    # Builds the `Amber::HTTP2::DualProtocolServer` the app's `server`
    # settings describe: HTTP/2 from `server.http2` (HTTP/1.1 only when it is
    # off), the connection limit from `server.max_connections`, the HTTP/1.1
    # deadlines from `server.keep_alive_timeout_seconds`,
    # `request_head_timeout_seconds`, `request_body_timeout_seconds`,
    # `write_timeout_seconds` and `keep_alive_timeout_under_pressure_seconds`,
    # and the request slot pool from `server.request_slots`. With
    # `max_connections` above 0 it first raises the open file limit to fit
    # them. It checks the connection settings first and logs the limits it
    # applies.
    #
    # In production it raises `Amber::Exceptions::ConfigurationError` when the
    # app has no `secret_key_base`, or only a blank one. In every other
    # environment it logs a warning: the process signs cookies with a random
    # secret.
    #
    # `Server#start` runs it. A program that binds its own listeners, such as
    # a plain listener and a TLS listener in one process, runs it too and
    # binds every listener on the one server it returns, so each listener is
    # held to the same limits. With `max_connections` above 0, each bound
    # listener holds one connection slot while it waits to accept: every
    # idle listener but the one accepting keeps a slot parked, so with k
    # listeners a busy one serves at most `max_connections - (k - 1)`
    # connections at once, and binding more listeners than
    # `max_connections` raises `Amber::Exceptions::ConfigurationError`.
    #
    # ```
    # server = Amber::Server::BuildHTTPServer.new(handler, Amber.settings.server).perform
    # Amber::Server.bind_tcp_listener(server, "127.0.0.1", 3000, true, true)
    # Amber::TLS::Backend.bind_listener(server, "0.0.0.0", 2053, key_file, cert_file, true, true)
    # server.listen
    # ```
    struct BuildHTTPServer
      getter handler : HTTP::Handler
      getter server_settings : Configuration::ServerConfig

      def initialize(@handler : HTTP::Handler, @server_settings : Configuration::ServerConfig)
      end

      def perform : Amber::HTTP2::DualProtocolServer
        Server.check_secret_key_base!
        Amber.settings.check_session_and_secrets!
        server_settings.check_connection_settings!
        Server.warn_about_a_random_secret_key_base
        Server.warn_about_per_process_sign_outs
        max_connections = Server.effective_max_connections(server_settings.max_connections)
        timeouts = ConnectionTimeouts.from_server_config(server_settings)
        Log.info { Server.describe_connection_settings(max_connections, server_settings.listen_backlog, timeouts) }
        request_slots = server_settings.request_slots
        request_slot_pool = Server.build_request_slot_pool(request_slots, max_connections)
        buffer_bytesize = request_slot_pool ? request_slot_pool.buffer_bytesize : request_slots.buffer_bytesize
        connection_limit = ConnectionLimit.new(max_connections) if max_connections > 0
        Amber::HTTP2::DualProtocolServer.new(handler, server_settings.http2, request_slot_pool, buffer_bytesize,
          connection_limit: connection_limit, timeouts: timeouts)
      end
    end
  end
end
