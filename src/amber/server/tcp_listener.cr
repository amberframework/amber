require "socket"

module Amber
  class Server
    # Converts the server port before any HTTP or HTTPS listener binds.
    # Zero requests a free port. Values outside UInt16 raise ArgumentError.
    def self.port_for_binding(port : Int32) : UInt16
      unless port.in?(0..UInt16::MAX.to_i32)
        raise ArgumentError.new("server.port must be between 0 and 65535 to bind, got #{port}")
      end
      port.to_u16
    end

    # The `TCPServer` Amber's plain-HTTP listener accepts connections on. When
    # `tcp_nodelay?` (`server.tcp_nodelay`, on by default), each accepted
    # socket gets `TCP_NODELAY`, so a small write (a WebSocket message, a short
    # response) goes out at once instead of waiting for the ACK of the write
    # before it, which a peer delaying its ACKs holds back for up to 40 ms on
    # Linux.
    #
    # ```
    # listener = Amber::Server::TCPListener.new("0.0.0.0", 3000, reuse_port: true)
    # listener.tcp_nodelay = Amber.settings.server.tcp_nodelay?
    # http_server.bind(listener)
    # ```
    class TCPListener < TCPServer
      property? tcp_nodelay : Bool = true

      # The backlog this listener asked the kernel for (`server.listen_backlog`).
      # The kernel caps the queue it keeps at `kern.ipc.somaxconn` (macOS) or
      # `net.core.somaxconn` (Linux).
      getter listen_backlog : UInt16

      # Binds *host* and *port* (0 picks a free port) with a listen queue of
      # *backlog*, which `listen(2)` gets as an `int`.
      def initialize(host : String, port : UInt16, backlog : UInt16 = SOMAXCONN.to_u16, dns_timeout : Time::Span? = nil, reuse_port : Bool = false)
        @listen_backlog = backlog
        super(host, port, backlog.to_i32, dns_timeout, reuse_port)
      end

      # Binds *port* on every interface (`::`). Overrides `TCPServer.new(port,
      # backlog, reuse_port)` with the same parameters, so every call of that
      # form, an `Int32` backlog included, reaches the `UInt16` constructor.
      # *backlog* runs from 0 to 65535 and *port* from 0 to 65535; anything
      # else raises `ArgumentError` before anything binds.
      def self.new(port : Int, backlog = SOMAXCONN, reuse_port = false) : self
        new("::", port_of(port), backlog_of(backlog), reuse_port: reuse_port)
      end

      # Binds *host* and *port*, yields the listener and closes it when the
      # block returns. Returns the block's value. Overrides
      # `TCPServer.open(host, port, backlog, reuse_port)` with the same
      # parameters, so an `Int32` backlog reaches the `UInt16` constructor.
      # *backlog* and *port* run from 0 to 65535; anything else raises
      # `ArgumentError` before anything binds. The parameters keep
      # `TCPServer.open`'s restrictions so this replaces it; a *host* that is
      # not a `String` does not compile.
      def self.open(host, port, backlog = SOMAXCONN, reuse_port = false, & : self -> T) : T forall T
        listener = new(host, port_of(port), backlog_of(backlog), reuse_port: reuse_port)
        begin
          yield listener
        ensure
          listener.close
        end
      end

      # Binds *port* on every interface (`::`), yields the listener and closes
      # it when the block returns. Returns the block's value. Overrides
      # `TCPServer.open(port, backlog, reuse_port)` with the same parameters.
      def self.open(port : Int, backlog = SOMAXCONN, reuse_port = false, & : self -> T) : T forall T
        open("::", port, backlog, reuse_port) { |listener| yield listener }
      end

      # Returns *backlog* as the `UInt16` `listen(2)` gets, or raises
      # `ArgumentError` when it is below 0 or above 65535.
      private def self.backlog_of(backlog : Int) : UInt16
        unless backlog.in?(0..UInt16::MAX)
          raise ArgumentError.new("TCPListener backlog must be between 0 and 65535, got #{backlog}")
        end
        backlog.to_u16
      end

      # Returns *port* as a `UInt16`, or raises `ArgumentError` when it is
      # below 0 or above 65535.
      private def self.port_of(port : Int) : UInt16
        unless port.in?(0..UInt16::MAX)
          raise ArgumentError.new("TCPListener port must be between 0 and 65535, got #{port}")
        end
        port.to_u16
      end

      def accept? : TCPSocket?
        socket = super
        set_tcp_nodelay(socket) if socket && tcp_nodelay?
        socket
      end

      # A connection the peer has already reset can refuse the option; its
      # own first read or write reports that, so the accept goes on.
      private def set_tcp_nodelay(socket : TCPSocket) : Nil
        socket.tcp_nodelay = true
      rescue ::Socket::Error
      end
    end
  end
end
