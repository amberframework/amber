require "openssl"
require "../server/tcp_listener"

lib LibSSL
  fun ssl_ctx_check_private_key = SSL_CTX_check_private_key(ctx : SSLContext) : Int
end

# Provides HTTPS and SMTP on the system TLS library.
module Amber::TLS::OpenSSLBackend
  alias ProtocolError = ::OpenSSL::SSL::Error | ::Beryl::TLS::Error
  POLICY = Amber::TLS::FALLBACK_POLICY

  # SSL_CTX_set1_groups_list and the protocol bounds are macros in ssl.h.
  private SET_GROUPS_LIST       =  92
  private SET_MIN_PROTO_VERSION = 123
  private SET_MAX_PROTO_VERSION = 124

  # Crystal 1.22.0 turns on 0x80000BFF as "harmless workarounds". OpenSSL 3
  # reuses seven of those bits (0-3 and 7-9 in ssl.h). Two change how a
  # connection ends: with kernel TLS (bit 3), closing raises an error when the
  # client closed first, and bit 7 accepts a connection cut without a close
  # notification. Crystal 1.22.1 leaves them all off, and so does Amber.
  private REUSED_OPTION_BITS = ::OpenSSL::SSL::Options.new(0x38F)

  # Offers a list of protocols, where Crystal's own setter takes only one.
  class ServerContext < ::OpenSSL::SSL::Context::Server
    # Encodes the protocol names in server preference order (RFC 7301).
    def alpn_protocols=(list_of_protocols : Array(String)) : Nil
      return if list_of_protocols.empty?
      encoded = IO::Memory.new
      list_of_protocols.each do |protocol|
        unless protocol.bytesize.in?(1..255)
          raise Amber::Exceptions::ConfigurationError.new("list_of_alpn_protocols entries must contain 1 to 255 bytes")
        end
        encoded.write_byte(protocol.bytesize.to_u8)
        encoded.write(protocol.to_slice)
      end
      self.alpn_protocol = encoded.to_slice
    end
  end

  # Makes the named CA file the trust store while retaining peer verification.
  private class MailContext < ::OpenSSL::SSL::Context::Client
    # Selects the trust store for this connection.
    def initialize(@ca_file : String?)
      super()
    end

    # Loads system roots only when the caller supplied no trust store.
    def set_default_verify_paths : Nil
      if file = @ca_file
        self.ca_certificates = file
      else
        super
      end
    end
  end

  # Completes the handshake on the connection fiber, before ALPN detection.
  # The HTTP loops expect record failures as IO errors, just as on Beryl.
  class Connection < ::OpenSSL::SSL::Socket::Server
    @accepted = false

    # The standard HTTP server also calls accept after HTTP/1.1 detection.
    def accept : Nil
      return if @accepted
      super
      @accepted = true
    rescue error : ::OpenSSL::SSL::Error
      raise IO::Error.new(error.message, cause: error)
    end

    # Reads plaintext, including the first peek during protocol selection.
    def unbuffered_read(slice : Bytes) : Int32
      accept
      super
    rescue error : ::OpenSSL::SSL::Error
      raise IO::Error.new(error.message, cause: error)
    end

    # Reports failed record writes to the HTTP writer.
    def unbuffered_write(slice : Bytes) : Nil
      super
    rescue error : ::OpenSSL::SSL::Error
      raise IO::Error.new(error.message, cause: error)
    end

    # Reports a failed close notification to the HTTP cleanup path.
    def unbuffered_close : Nil
      super
    rescue error : ::OpenSSL::SSL::Error
      raise IO::Error.new(error.message, cause: error)
    end
  end

  # Leaves each accepted socket's handshake to its first reader.
  private class Listener < ::OpenSSL::SSL::Server
    private def new_ssl_socket(io : IO) : Connection
      Connection.new(io, context, sync_close: true, accept: false)
    end
  end

  # Builds the listener context from the same settings as Beryl.
  def self.server_context(key_file : String, cert_file : String,
                          list_of_alpn_protocols : Array(String) = Amber::TLS::LIST_OF_ALPN_PROTOCOLS, *,
                          ssl_settings : Amber::Configuration::SSLConfig = Amber::Configuration::SSLConfig.new) : ServerContext
    context = configured_context(ssl_settings)
    load_file("cert_file", cert_file) do
      context.certificate_chain = cert_file
    end
    load_file("key_file", key_file) do
      context.private_key = key_file
      # Loading refuses another certificate's key only when both keys have the
      # same type. This also refuses an RSA key beside an EC certificate.
      raise ::OpenSSL::Error.new("SSL_CTX_check_private_key") unless LibSSL.ssl_ctx_check_private_key(context) == 1
    end
    context.alpn_protocols = list_of_alpn_protocols
    context
  end

  # Names the setting whose PEM file OpenSSL refused.
  private def self.load_file(setting : String, path : String, &) : Nil
    yield
  rescue error : ::OpenSSL::Error
    raise Amber::TLS.unusable_file(setting, path, error)
  end

  private def self.configured_context(ssl_settings : Amber::Configuration::SSLConfig) : ServerContext
    ssl_settings.validate!
    context = ServerContext.new
    context.remove_options(REUSED_OPTION_BITS)
    set_versions(context, POLICY.listener_minimum)
    context.add_options(::OpenSSL::SSL::Options::CIPHER_SERVER_PREFERENCE)
    set_suites(context, ssl_settings.list_of_cipher_suites)
    groups = ssl_settings.list_of_key_exchange_groups.join(":") { |group| group == "secp256r1" ? "P-256" : group }
    unless LibSSL.ssl_ctx_ctrl(context, SET_GROUPS_LIST, 0, groups.to_unsafe) == 1
      raise Amber::Exceptions::ConfigurationError.new("OpenSSL cannot apply server.ssl.key_exchange_groups: #{groups}. Name groups this OpenSSL supports, such as x25519 and secp256r1, or drop -Duse_openssl.")
    end
    unless LibSSL.ssl_ctx_set_num_tickets(context, ssl_settings.session_ticket_count.to_u32) == 1
      raise Amber::Exceptions::ConfigurationError.new("OpenSSL cannot apply server.ssl.session_ticket_count")
    end
    context
  end

  # OpenSSL ignores unknown names in a mixed list. Check each one first.
  private def self.set_suites(context : ServerContext, list_of_suites : Array(String)) : Nil
    list_of_suites.each { |suite| context.cipher_suites = suite }
    context.cipher_suites = list_of_suites.join(":")
  rescue error : ::OpenSSL::Error
    raise Amber::Exceptions::ConfigurationError.new("OpenSSL cannot apply server.ssl.cipher_suites: #{error.message}")
  end

  private def self.set_versions(context : ::OpenSSL::SSL::Context, minimum : UInt16) : Nil
    unless LibSSL.ssl_ctx_ctrl(context, SET_MIN_PROTO_VERSION, minimum, nil) == 1 &&
           LibSSL.ssl_ctx_ctrl(context, SET_MAX_PROTO_VERSION, POLICY.maximum, nil) == 1
      raise Amber::Exceptions::ConfigurationError.new("OpenSSL cannot apply the required TLS versions")
    end
  end

  # Binds the TCP listener with the configured backlog and socket options.
  def self.bind_listener(server : HTTP::Server, host : String, port : Int32, key_file : String, cert_file : String, reuse_port : Bool,
                         tcp_nodelay : Bool = true,
                         list_of_alpn_protocols : Array(String) = Amber::TLS.protocols_for(server), *,
                         listen_backlog : UInt16 = Amber::Configuration::ServerConfig::DEFAULT_LISTEN_BACKLOG,
                         ssl_settings : Amber::Configuration::SSLConfig = Amber::Configuration::SSLConfig.new) : Socket::IPAddress
    binding_port = Amber::Server.port_for_binding(port)
    context = server_context(key_file, cert_file, list_of_alpn_protocols, ssl_settings: ssl_settings)
    tcp = Amber::Server::TCPListener.new(host, binding_port, backlog: listen_backlog, reuse_port: reuse_port)
    tcp.tcp_nodelay = tcp_nodelay
    server.bind(Listener.new(tcp, context))
    tcp.local_address
  rescue error
    tcp.close if tcp
    raise error
  end

  # Builds the mail client's context, trusting *ca_certificates_file* or the
  # system roots.
  def self.mail_context(ca_certificates_file : String? = nil) : ::OpenSSL::SSL::Context::Client
    context = MailContext.new(ca_certificates_file)
    context.remove_options(REUSED_OPTION_BITS)
    set_versions(context, POLICY.mail_minimum)
    context
  end

  # Checks the mail server's certificate chain and DNS name or IP address.
  def self.start_client_session(socket : IO, hostname : String, ca_certificates_file : String? = nil) : IO
    ::OpenSSL::SSL::Socket::Client.new(socket, mail_context(ca_certificates_file), sync_close: true, hostname: hostname)
  rescue error : ::OpenSSL::Error
    # OpenSSL names a refused version only in its message text.
    reason = error.message.to_s
    version_refused = {"unsupported protocol", "wrong version number", "protocol version"}.any? { |text| reason.includes?(text) }
    raise Amber::TLS::ClientSessionFailed.new(hostname, reason, version_refused, POLICY.mail_requirement)
  end
end

module Amber::Server::TCPSocketUnder
  # Reaches the transport for shutdown without waiting for a TLS close.
  def self.find(io : ::OpenSSL::SSL::Socket) : IO
    find(io.@bio.to_reference.io)
  end
end

module Amber::HTTP2::PlaintextWait
  # Waits in the socket's own buffer before borrowing an HTTP/2 buffer.
  def self.wait_for_plaintext(io : ::OpenSSL::SSL::Socket) : Int32?
    io.peek.size
  end
end
