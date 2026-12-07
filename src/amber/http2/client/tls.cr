require "beryl"

# Only reopens the client: an app that requires "amber/tls" without
# "amber/http2" (the TLS listener or the mailer alone) builds none of
# HTTP/2. The rest of `Client` comes with "amber/http2".

module Amber::HTTP2
  # TLS for `Client`, on Beryl (TLS 1.3). `require "amber/tls"` brings it
  # in; without it a client created with `tls: true` raises
  # `Amber::Exceptions::TLSNotCompiledIn` when it connects.
  class Client
    # :nodoc:
    alias BerylTLS = ::Beryl::TLS

    # The TLS settings of new connections: the trust store and any client
    # certificate. Nil uses a context that checks the server against the
    # Mozilla roots. When the context offers no ALPN protocols, the client
    # sets `LIST_OF_ALPN_PROTOCOLS` on it.
    property tls_context : BerylTLS::Context::Client? = nil

    # Creates a client for *host* on *port* over TLS with *tls* as its
    # context. *options* are the named options of `new`.
    def self.new(host : String, port : Int32?, tls : BerylTLS::Context::Client, **options) : self
      client = new(host, port, true, **options)
      client.tls_context = tls
      client
    end

    # Creates a client for *host* on port 443 over TLS with *tls* as its
    # context.
    def self.new(host : String, *, tls : BerylTLS::Context::Client, **options) : self
      new(host, nil, tls, **options)
    end

    # Creates a client for the origin of *uri* over TLS with *tls* as its
    # context.
    def self.new(uri : URI, tls : BerylTLS::Context::Client, **options) : self
      host = uri.host.presence
      raise ArgumentError.new("The URI #{uri} has no host") unless host
      new(host, uri.port, tls, **options)
    end

    # Runs the TLS handshake over *tcp_socket* and returns the TLS socket
    # with the protocol the server picked in ALPN, if any.
    private def open_beryl_tls(tcp_socket : TCPSocket) : {IO, String?}
      context = @tls_context || BerylTLS::Context::Client.new
      context.list_of_alpn_protocols = LIST_OF_ALPN_PROTOCOLS.dup if context.list_of_alpn_protocols.empty?
      socket = BerylTLS::Socket::Client.new(tcp_socket, context, sync_close: true, hostname: dns_host)
      # A failed record then raises an `IO::Error`, which the connection's
      # fibers handle as a lost connection.
      socket.is_raising_io_errors = true
      {socket, socket.alpn_protocol}
    rescue error : BerylTLS::Error
      tcp_socket.close
      raise ConnectionFailedError.new("TLS with #{@host}:#{@port} failed: #{error.message}", cause: error)
    end
  end
end

module Amber::HTTP2
  class Client
    class HTTP1Session
      # Whether Beryl holds bytes the server sent unread: decrypted
      # application data, or a received record it has not opened yet
      # (`Beryl::TLS::Socket#holds_unread_bytes?`, which never reads or
      # blocks). `holds_no_unread_bytes?` checks the kernel receive queue
      # and the TCP read buffer as well.
      private def tls_socket_holds_unread_bytes?(socket : ::Beryl::TLS::Socket) : Bool
        socket.holds_unread_bytes?
      end
    end
  end
end
