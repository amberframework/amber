# TLS for an Amber app: the HTTPS listener (`server.ssl.key_file` and
# `server.ssl.cert_file`) and the SMTP mailer's TLS (STARTTLS with
# `smtp.use_tls`, implicit TLS with `smtp.use_implicit_tls`).
#
# Beryl serves TLS 1.3 by default. Build with -Duse_openssl to select the
# fallback for HTTPS and SMTP. It also accepts TLS 1.2 for mail.
# An app that terminates TLS itself adds these requires to config/application.cr:
#
# ```
# require "amber"
# require "amber/tls"
# ```

require "http/server"
require "beryl"
require "./server/ssl"
require "./server/tcp_listener"
require "./configuration/server_config"
require "./server/http_server_with_connection_limits"

{% if flag?(:use_openssl) %}
  {% if flag?(:without_openssl) %}
    {% raise "-Duse_openssl and -Dwithout_openssl contradict each other. Drop -Duse_openssl to serve TLS on Beryl, which needs no OpenSSL." %}
  {% end %}
  require "./tls/openssl_backend"
{% end %}

module Amber
  module TLS
    # The ALPN protocols the HTTPS listener offers, in order of preference:
    # HTTP/2, then HTTP/1.1. A client that offers no ALPN gets HTTP/1.1.
    LIST_OF_ALPN_PROTOCOLS = ["h2", "http/1.1"]

    # The ALPN protocols offered when `server.http2.enabled` is false.
    LIST_OF_HTTP1_ALPN_PROTOCOLS = ["http/1.1"]

    # Offers h2 only when the bound server can serve it.
    def self.protocols_for(server : HTTP::Server) : Array(String)
      server.is_a?(Amber::HTTP2::DualProtocolServer) && server.config.enabled? ? LIST_OF_ALPN_PROTOCOLS : LIST_OF_HTTP1_ALPN_PROTOCOLS
    end

    # Builds the selected backend's listener context once and discards it, so
    # a preference, certificate or key it cannot use stops the parent process
    # before jobs or workers start. `bind_listener` reports the same errors.
    def self.check_listener_settings!(ssl_settings : Amber::Configuration::SSLConfig) : Nil
      key_file = ssl_settings.key_file
      cert_file = ssl_settings.cert_file
      raise Amber::Exceptions::ConfigurationError.new("server.ssl needs both key_file and cert_file") unless key_file && cert_file

      Backend.server_context(key_file, cert_file, ssl_settings: ssl_settings)
    end

    # The refusal both backends give for a `server.ssl` file they cannot use.
    def self.unusable_file(setting : String, path : String, error : Exception) : Amber::Exceptions::ConfigurationError
      Amber::Exceptions::ConfigurationError.new("server.ssl.#{setting} cannot be used: #{path} (#{error.message})")
    end

    # Amber's TLS on Beryl: TLS 1.3, certificates verified against the
    # Mozilla roots (or a CA file the app names), no OpenSSL.
    module BerylBackend
      alias ProtocolError = ::Beryl::TLS::Error
      POLICY = BERYL_POLICY

      # Returns the server context for the PEM key and certificate chain
      # files, offering *list_of_alpn_protocols*, with the cipher suites, key
      # exchange groups and session ticket count of *ssl_settings*
      # (`server.ssl`). By default that is AES-128-GCM and X25519MLKEM768 preferred
      # and one session ticket per full handshake. The default ALPN list
      # offers `h2` first. `bind_listener` chooses a list for its server.
      def self.server_context(key_file : String, cert_file : String,
                              list_of_alpn_protocols : Array(String) = LIST_OF_ALPN_PROTOCOLS, *,
                              ssl_settings : Amber::Configuration::SSLConfig = Amber::Configuration::SSLConfig.new) : ::Beryl::TLS::Context::Server
        context = configured_context(ssl_settings)
        load_file("cert_file", cert_file) do
          context.certificate_chain = cert_file
        end
        load_file("key_file", key_file) do
          context.private_key = key_file
        end
        # Beryl reads a file without a certificate as an empty chain. Joining
        # the chain and the key here reports it now, not at the first handshake.
        load_file("cert_file", cert_file) do
          context.certified_key
        end
        context.alpn_protocols = list_of_alpn_protocols
        context
      end

      # Names the setting whose PEM file could not be read or decoded.
      private def self.load_file(setting : String, path : String, &) : Nil
        yield
      rescue error : ::Beryl::Error | ::File::Error | ArgumentError
        raise Amber::TLS.unusable_file(setting, path, error)
      end

      private def self.configured_context(ssl_settings : Amber::Configuration::SSLConfig) : ::Beryl::TLS::Context::Server
        ssl_settings.validate!
        context = ::Beryl::TLS::Context::Server.new
        context.list_of_cipher_suites = ssl_settings.list_of_cipher_suites.map { |suite_name| ::Beryl::TLS::CipherSuite.parse(suite_name) }
        context.list_of_groups = ssl_settings.list_of_key_exchange_groups.map { |group_name| ::Beryl::TLS::NamedGroup.parse(group_name) }
        context.session_ticket_count = ssl_settings.session_ticket_count
        context
      end

      # Binds *server* to *host*:*port* over TLS with the key and certificate
      # files, offering *list_of_alpn_protocols*, with the TLS settings of
      # *ssl_settings*. Each handshake runs in its connection's fiber, on its
      # first read, so a slow client never holds up the accept loop. Each
      # accepted connection gets `TCP_NODELAY` when *tcp_nodelay* is true,
      # and the kernel queues up to *listen_backlog* connections before the
      # server accepts them. By default only a dual-protocol server with
      # HTTP/2 enabled offers `h2`. An explicit protocol list takes priority.
      def self.bind_listener(server : HTTP::Server, host : String, port : Int32, key_file : String, cert_file : String, reuse_port : Bool,
                             tcp_nodelay : Bool = true,
                             list_of_alpn_protocols : Array(String) = Amber::TLS.protocols_for(server), *,
                             listen_backlog : UInt16 = Amber::Configuration::ServerConfig::DEFAULT_LISTEN_BACKLOG,
                             ssl_settings : Amber::Configuration::SSLConfig = Amber::Configuration::SSLConfig.new) : Socket::IPAddress
        binding_port = Amber::Server.port_for_binding(port)
        context = server_context(key_file, cert_file, list_of_alpn_protocols, ssl_settings: ssl_settings)
        tcp_server = Amber::Server::TCPListener.new(host, binding_port, backlog: listen_backlog, reuse_port: reuse_port)
        tcp_server.tcp_nodelay = false # Beryl applies the option when it wraps the socket.
        tls_server = ::Beryl::TLS::Server.new(tcp_server, context)
        tls_server.tcp_nodelay = tcp_nodelay
        server.bind(tls_server)
        tcp_server.local_address
      rescue error
        tcp_server.close if tcp_server
        raise error
      end

      # Starts TLS over *socket*, the connection to the mail server, checking
      # its certificate chain and *hostname*. The chain is verified against
      # the Mozilla roots, or against the certificates in *ca_certificates_file*
      # when one is given.
      def self.start_client_session(socket : IO, hostname : String, ca_certificates_file : String? = nil) : IO
        context = ::Beryl::TLS::Context::Client.new
        context.ca_certificates = ca_certificates_file if ca_certificates_file
        ::Beryl::TLS::Socket::Client.new(socket, context, sync_close: true, hostname: hostname)
      rescue error : ::Beryl::TLS::Error
        raise ClientSessionFailed.new(hostname, error.message.to_s, error.alert_description.protocol_version? ||
                                                                    error.alert_description.handshake_failure? ||
                                                                    error.alert_description.insufficient_security?, POLICY.mail_requirement)
      end
    end

    # The backend the HTTPS listener and the mailer use.
    {% if flag?(:use_openssl) %}
      alias Backend = OpenSSLBackend
    {% else %}
      alias Backend = BerylBackend
    {% end %}
  end
end

module Amber
  class Server
    module TCPSocketUnder
      # The socket under a Beryl TLS connection. The reaper shuts it down
      # rather than closing the TLS socket, whose close would first send
      # close_notify and could wait behind a write the client is not reading.
      # Beryl has no public accessor for it yet, so this reads its `@io`;
      # https://github.com/amberframework/beryl/issues/62 asks for one.
      def self.find(io : Beryl::TLS::Socket) : IO
        find(io.@io)
      end
    end
  end

  module HTTP2::PlaintextWait
    # Waits on Beryl's own plaintext: `peek` returns what is left of the
    # record opened last, opening the next one when none is left (empty at
    # the end of the stream), so the connection borrows a read buffer only
    # once bytes have arrived.
    def self.wait_for_plaintext(io : Beryl::TLS::Socket) : Int32?
      io.peek.size
    end
  end
end

require "./http2/client/tls"
