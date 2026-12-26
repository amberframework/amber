require "../server/request_loop"
require "../server/connection_limit"
require "../server/connection_reaper"
require "../server/connection_timeouts"
require "../server/request_processor_with_deadlines"
require "../server/close_upgrade_after_failed_body"
require "../server/tcp_socket_under"
require "./pending_protocol_reads"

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
  # Every HTTP/1.1 connection, on every listener, is held to the same
  # limits:
  #
  # - With a *connection_limit*, every listener takes a slot before it
  #   accepts (`Amber::Server::ListenerWithConnectionLimit`), and the slot
  #   comes back when the connection's fiber ends: after a normal close, a
  #   handler that raised, a failed TLS handshake, or a deadline. A listener
  #   waiting to accept holds a slot too, so each listener beyond the first
  #   keeps one slot parked while it is idle, and `#bind` refuses more
  #   limited listeners than `max_connections`.
  # - With *timeouts*, each accepted connection gets an
  #   `Amber::Server::ConnectionDeadline`, and one
  #   `Amber::Server::ConnectionReaper` fiber per server shuts down the TCP
  #   socket of any connection past its deadline. HTTP/1.1 connections run
  #   through `Amber::Server::RequestProcessorWithDeadlines`, which moves the
  #   deadline as each request is read, handled and answered. A connection
  #   upgraded to a WebSocket, or found to be HTTP/2, has no deadline from
  #   this layer; `server.http2`'s own timeouts apply to HTTP/2.
  #
  # Built without *timeouts*, the server applies
  # `Amber::Server::ConnectionTimeouts.framework_default`: an idle HTTP/1.1
  # keep-alive connection is closed after
  # `Amber::Configuration::ServerConfig::DEFAULT_KEEP_ALIVE_TIMEOUT_SECONDS`.
  # Pass `Amber::Server::ConnectionTimeouts.new` to hold idle connections for
  # as long as their clients keep them.
  #
  # To build the server from the app's `server` settings, every limit
  # included, use `Amber::Server::BuildHTTPServer`; a process that binds
  # more than one listener binds them all on the server it returns.
  #
  # ```
  # server = Amber::Server::BuildHTTPServer.new(handler, Amber.settings.server).perform
  # server.bind_tcp("0.0.0.0", 3000)
  # server.listen
  # ```
  class DualProtocolServer < ::HTTP::Server
    Log = ::Log.for(self)

    getter config : Amber::Configuration::HTTP2Config
    getter policy : ConnectionPolicy

    @connections_lock : Mutex = Mutex.new
    @pending_protocol_reads = PendingProtocolReads.new
    @list_of_connections : Set(ServeConnection) = Set(ServeConnection).new
    @connections_drained : Channel(Nil) = Channel(Nil).new(1)
    # The local ports of listeners bound with `#bind_http2_only_tcp`. Set
    # before `#listen`, read-only after.
    @list_of_http2_only_ports : Array(Int32) = [] of Int32
    # How many listeners `#bind` wrapped in the connection limit. Set before
    # `#listen`, read-only after.
    @limited_listener_count : Int32 = 0

    # The slot pool HTTP/1.1 and HTTP/2 responses take their buffers from, or `nil`
    # with `server.request_slots` off.
    getter request_slot_pool : Amber::Server::RequestSlotPool?

    # The most connections held open at once, or `nil` for no limit.
    getter connection_limit : Amber::Server::ConnectionLimit?
    # The HTTP/1.1 deadlines every connection is held to.
    getter timeouts : Amber::Server::ConnectionTimeouts
    # The reaper, when any timeout is set.
    getter reaper : Amber::Server::ConnectionReaper?

    # With *request_slot_pool* each HTTP/1.1 response and each HTTP/2 stream
    # takes its buffer from it; without one each HTTP/1.1 connection keeps
    # one buffer of *buffer_bytesize*, and HTTP/2 streams take pooled
    # outputs with buffers of that size. *connection_limit* and *timeouts*
    # are the HTTP/1.1 limits described above; the reaper scans every
    # *reaper_interval*. *buffer_bytesize* runs from
    # `Amber::Server::RequestSlotPool::MIN_BUFFER_BYTESIZE` to
    # `MAX_BUFFER_BYTESIZE`; anything else raises `ArgumentError`.
    def initialize(handler : ::HTTP::Handler, @config : Amber::Configuration::HTTP2Config,
                   @request_slot_pool : Amber::Server::RequestSlotPool? = nil,
                   buffer_bytesize : UInt32 = Amber::Server::RequestSlotPool::DEFAULT_BUFFER_BYTESIZE,
                   *, @connection_limit : Amber::Server::ConnectionLimit? = nil,
                   @timeouts : Amber::Server::ConnectionTimeouts = Amber::Server::ConnectionTimeouts.framework_default,
                   reaper_interval : Time::Span = Amber::Server::ConnectionReaper::DEFAULT_INTERVAL)
      # Defense in depth: RequestProcessorWithDeadlines.new or RequestLoop.new (then ResponsePool.new) would refuse the same size.
      Amber::Server::RequestSlotPool.buffer_bytesize_within_range(buffer_bytesize)
      super(handler)
      if @timeouts.any?
        reaper = Amber::Server::ConnectionReaper.new(@timeouts, reaper_interval, @connection_limit)
        @reaper = reaper
        @processor = Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper, @request_slot_pool, buffer_bytesize)
      else
        # Every HTTP/1.1 request gets a fresh response through Amber's own
        # loop (`Amber::Server::RequestLoop`); Crystal before 1.22 keeps
        # stdlib's processor, with the app behind
        # `Amber::Server::CloseUpgradeAfterFailedBody`, since that processor
        # runs an upgrade handler without checking the request body.
        {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
          @processor = Amber::Server::RequestLoop.new(handler, @request_slot_pool, buffer_bytesize)
        {% else %}
          @processor = HTTP::Server::RequestProcessor.new(Amber::Server::CloseUpgradeAfterFailedBody.new(handler))
        {% end %}
      end
      @http2_handler = handler
      @policy = ConnectionPolicy.new(@config)
      # With request slots on every HTTP/2 stream gets a fresh output whose
      # buffer is a slot; the pool serves only with them off.
      @response_pool = ResponsePool.new(buffer_bytesize: buffer_bytesize)
    end

    # Binds *socket*, through `Amber::Server::ListenerWithConnectionLimit`
    # when there is a connection limit.
    #
    # Each limited listener holds one connection slot while it waits to
    # accept, so every idle listener but the one accepting keeps a slot
    # parked. With more listeners than `max_connections`, the idle ones
    # would hold every slot and a busy listener would never accept again, so
    # binding one more listener than `max_connections` closes *socket* and
    # raises `Amber::Exceptions::ConfigurationError`.
    def bind(socket : ::Socket::Server) : Nil
      limit = @connection_limit
      unless limit
        super(socket)
        return
      end

      limited_listener_count = @limited_listener_count + 1
      if limited_listener_count > limit.max_connections
        socket.close if socket.responds_to?(:close)
        raise Amber::Exceptions::ConfigurationError.new(
          "server.max_connections (#{limit.max_connections}) must be at least the number of listeners bound to one server " \
          "(#{limited_listener_count} with this one): each listener holds one connection slot while it waits to accept, " \
          "so the idle listeners would hold every slot and the busy one could not accept")
      end
      @limited_listener_count = limited_listener_count
      super(Amber::Server::ListenerWithConnectionLimit.new(socket, limit))
    end

    # Starts the reaper, serves until the server is closed, then waits for
    # the HTTP/2 connections to drain.
    def listen : Nil
      if reaper = @reaper
        reaper.start
      end
      super
      wait_for_connections_to_drain
    end

    # Stops accepting connections (releasing a listener waiting for a
    # connection slot), stops the reaper, and starts draining the HTTP/2
    # connections. HTTP/1.1 connections finish the request they are on, as
    # with `HTTP::Server#close`.
    def close : Nil
      if limit = @connection_limit
        limit.stop
      end
      if reaper = @reaper
        reaper.stop
      end
      super
      # No application response has begun during protocol selection.
      # Close the transport beneath TLS and let active requests drain.
      @pending_protocol_reads.close do |input|
        close_quietly(Amber::Server::TCPSocketUnder.find(input))
      end
      list_of_connections = @connections_lock.synchronize { @list_of_connections.to_a }
      list_of_connections.each { |connection| drain(connection) }
    end

    # Binds a plaintext listener that speaks only HTTP/2 with prior
    # knowledge, for a proxy that is configured to send h2c: every
    # connection goes to the HTTP/2 loop, and none is read as HTTP/1.1.
    #
    # A connection whose first bytes differ from the preface, or whose first
    # frame of a known type is not SETTINGS, is closed. A GOAWAY that arrives
    # carries PROTOCOL_ERROR, or FRAME_SIZE_ERROR for most frames of an invalid
    # length, such as a PING of 7 bytes. One that stops partway is closed with
    # GOAWAY NO_ERROR after `server.http2.preface_timeout_seconds`, or sooner
    # when a shorter `server.http2.header_timeout_seconds` ends a preface or
    # frame that has begun, or a shorter `server.http2.idle_timeout_seconds`
    # ends the silence.
    #
    # Each accepted connection gets `TCP_NODELAY` when *tcp_nodelay* is true.
    # Returns the address it listens on.
    def bind_http2_only_tcp(host : String, port : Int32, reuse_port : Bool = false, tcp_nodelay : Bool = true) : Socket::IPAddress
      address = Amber::Server.bind_tcp_listener(self, host, port, reuse_port, tcp_nodelay)
      @list_of_http2_only_ports << address.port
      address
    end

    # Returns how many HTTP/2 connections are open.
    def http2_connection_count : Int32
      @connections_lock.synchronize { @list_of_connections.size }
    end

    # Registers each connection with the reaper, and gives its connection
    # slot back when its fiber ends.
    protected def dispatch(io)
      limit = @connection_limit
      reaper = @reaper
      return super unless limit || reaper

      reaper.register(io, Amber::Server::TCPSocketUnder.find(io)) if reaper
      spawn do
        handle_client(io)
      ensure
        reaper.unregister(io) if reaper
        limit.give_back_slot if limit
      end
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
      @pending_protocol_reads.detect(io, @config.serves_h2c?, @policy.preface_timeout)
    end

    # An HTTP/2 connection runs under `server.http2`'s own idle, header and
    # write timeouts, and its requests run in stream fibers, so it has no
    # deadline from the HTTP/1.1 reaper.
    # collar: none, private connection entry; driven over h2c by request_slot_http2_fuzz_spec.cr and dual_protocol_server_spec.cr
    private def serve_http2(io : IO, list_of_early_bytes : Bytes) : Nil
      if reaper = @reaper
        if deadline = reaper.deadline_for(io)
          deadline.hand_off
        end
      end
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
