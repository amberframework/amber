require "../server/request_loop"

module Amber::HTTP2
  # The `HTTP::Server` Amber starts: it serves HTTP/2 and HTTP/1.1 on the
  # same listeners.
  #
  # Each accepted connection goes through `PrefaceDetection`: a TLS
  # connection that picked `h2` in ALPN, or a plaintext one that opens with
  # the HTTP/2 preface, is served by a `ServeConnection`; every other
  # connection goes to Amber's HTTP/1.1 loop (`Amber::Server::RequestLoop`;
  # stdlib's processor before Crystal 1.22), which gives every request a
  # fresh response. With `server.http2.enabled` false every connection is
  # HTTP/1.1.
  #
  # `#close` drains the HTTP/2 connections (GOAWAY in two phases; open
  # requests finish), and `#listen` returns once they have closed, or once
  # `server.http2.drain_timeout_seconds` has passed and the rest were reset.
  #
  # ```
  # server = Amber::HTTP2::DualProtocolServer.new(handler, Amber.settings.server.http2)
  # server.bind_tcp("0.0.0.0", 3000)
  # server.listen
  # ```
  class DualProtocolServer < ::HTTP::Server
    Log = ::Log.for(self)

    getter config : Amber::Configuration::HTTP2Config
    getter policy : ConnectionPolicy

    @connections_lock : Mutex = Mutex.new
    @list_of_connections : Set(ServeConnection) = Set(ServeConnection).new
    @connections_drained : Channel(Nil) = Channel(Nil).new(1)
    # The local ports of listeners bound with `#bind_http2_only_tcp`. Set
    # before `#listen`, read-only after.
    @list_of_http2_only_ports : Array(Int32) = [] of Int32

    # The slot pool HTTP/1.1 and HTTP/2 responses take their buffers from, or `nil`
    # with `server.request_slots` off.
    getter request_slot_pool : Amber::Server::RequestSlotPool?

    # With *request_slot_pool* each HTTP/1.1 response and each HTTP/2 stream
    # takes its buffer from it; without one each HTTP/1.1 connection keeps
    # one buffer of *buffer_bytesize*, and HTTP/2 streams take pooled
    # outputs with buffers of that size.
    def initialize(handler : ::HTTP::Handler, @config : Amber::Configuration::HTTP2Config,
                   @request_slot_pool : Amber::Server::RequestSlotPool? = nil,
                   buffer_bytesize : Int32 = IO::DEFAULT_BUFFER_SIZE)
      super(handler)
      # Every HTTP/1.1 request gets a fresh response through Amber's own
      # loop (`Amber::Server::RequestLoop`); Crystal before 1.22 keeps
      # stdlib's processor.
      {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
        @processor = Amber::Server::RequestLoop.new(handler, @request_slot_pool, buffer_bytesize)
      {% end %}
      @http2_handler = handler
      @policy = ConnectionPolicy.new(@config)
      # With request slots on every HTTP/2 stream gets a fresh output whose
      # buffer is a slot; the pool serves only with them off.
      @response_pool = ResponsePool.new(buffer_bytesize: buffer_bytesize)
    end

    # Serves until the server is closed, then waits for the HTTP/2
    # connections to drain.
    def listen : Nil
      super
      wait_for_connections_to_drain
    end

    # Stops accepting connections and starts draining the HTTP/2 ones.
    # HTTP/1.1 connections finish the request they are on, as with
    # `HTTP::Server#close`.
    def close : Nil
      super
      list_of_connections = @connections_lock.synchronize { @list_of_connections.to_a }
      list_of_connections.each { |connection| drain(connection) }
    end

    # Binds a plaintext listener that speaks only HTTP/2 with prior
    # knowledge, for a proxy that is configured to send h2c: every
    # connection goes to the HTTP/2 loop, so one that does not open with the
    # preface is answered with GOAWAY PROTOCOL_ERROR instead of being read as
    # HTTP/1.1. Each accepted connection gets `TCP_NODELAY` when
    # *tcp_nodelay* is true. Returns the address it listens on.
    def bind_http2_only_tcp(host : String, port : Int32, reuse_port : Bool = false, tcp_nodelay : Bool = true) : Socket::IPAddress
      address = Amber::Server.bind_tcp_listener(self, host, port, reuse_port, tcp_nodelay)
      @list_of_http2_only_ports << address.port
      address
    end

    # Returns how many HTTP/2 connections are open.
    def http2_connection_count : Int32
      @connections_lock.synchronize { @list_of_connections.size }
    end

    private def handle_client(io : IO)
      return super unless @config.enabled?

      if io.is_a?(IO::Buffered)
        io.sync = false
      end

      if accepted_on_http2_only_listener?(io)
        serve_http2(io, Bytes.empty)
        return
      end

      detection = begin
        detect_protocol(io)
      rescue error : IO::Error
        Log.debug { "Connection ended before its protocol was known: #{error.message}" }
        close_quietly(io)
        return
      end

      if detection.http2?
        serve_http2(io, detection.list_of_early_bytes)
      elsif detection.list_of_early_bytes.empty?
        super
      else
        super(ReplayedIO.new(detection.list_of_early_bytes, io))
      end
    end

    private def accepted_on_http2_only_listener?(io : IO) : Bool
      return false if @list_of_http2_only_ports.empty?
      return false unless io.is_a?(TCPSocket)
      @list_of_http2_only_ports.includes?(io.local_address.port)
    rescue error : Socket::Error
      Log.debug { "Connection has no local address: #{error.message}" }
      false
    end

    # Detects the connection's protocol. On a plaintext socket the first
    # bytes are awaited as HTTP/1.1 awaits its first request; a preface that
    # has begun must be finished within `server.http2.preface_timeout_seconds`,
    # so a client that stops inside one cannot hold its fiber.
    private def detect_protocol(io : IO) : PrefaceDetection
      PrefaceDetection.detect(io, @config.serves_h2c?, @policy.preface_timeout)
    end

    # collar: none, private connection entry; driven over h2c by request_slot_http2_fuzz_spec.cr and dual_protocol_server_spec.cr
    private def serve_http2(io : IO, list_of_early_bytes : Bytes) : Nil
      connection = ServeConnection.new(io, @http2_handler, @policy, @response_pool, list_of_early_bytes, request_slot_pool: @request_slot_pool)
      track(connection)
      # Untracked as soon as it is over, even while a handler it serves
      # inline still runs; untracking twice is harmless.
      connection.when_over { untrack(connection) }
      begin
        connection.perform
      ensure
        untrack(connection)
        close_quietly(io)
      end
    end

    private def track(connection : ServeConnection) : Nil
      @connections_lock.synchronize { @list_of_connections << connection }
      # A connection accepted while the server was closing drains at once.
      drain(connection) if closed?
    end

    # Starts *connection*'s drain. One whose core refuses it is reset, so
    # the others still drain.
    private def drain(connection : ServeConnection) : Nil
      connection.start_drain
    rescue error : ::Mica::HTTP2::ConnectionStateError
      Log.debug { "HTTP/2 connection could not drain: #{error.message}" }
      connection.abort
    end

    private def untrack(connection : ServeConnection) : Nil
      @connections_lock.synchronize do
        @list_of_connections.delete(connection)
        if @list_of_connections.empty? && closed?
          select
          when @connections_drained.send(nil)
          else
          end
        end
      end
    end

    private def wait_for_connections_to_drain : Nil
      return if http2_connection_count == 0
      select
      when @connections_drained.receive
      when timeout(@policy.drain_timeout)
        list_of_connections = @connections_lock.synchronize { @list_of_connections.to_a }
        Log.warn { "Reset #{list_of_connections.size} HTTP/2 connection(s) still open after the drain timeout" }
        list_of_connections.each(&.abort)
      end
    end

    private def close_quietly(io : IO) : Nil
      io.close
    rescue error : IO::Error
      Log.debug { "Connection close: #{error.message}" }
    end
  end
end
