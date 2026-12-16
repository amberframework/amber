require "./cluster"
require "./ssl"
require "./tcp_listener"
require "./connection_limit"
require "./build_http_server"
require "./raise_open_file_limit"
require "./set_collector_free_space_divisor"

module Amber
  class Server
    Log = ::Log.for(self)
    include Amber::DSL::Server
    alias WebSocketAdapter = WebSockets::Adapters::MemoryAdapter.class
    property pubsub_adapter : WebSocketAdapter = WebSockets::Adapters::MemoryAdapter
    property adapter_based_pubsub : Amber::Adapters::PubSubAdapter? = nil
    getter handler = Pipe::Pipeline.new
    getter router = Router::Router.new

    def self.instance
      @@instance ||= new
    end

    def self.start
      instance.run
    end

    # Configure should probably be deprecated in favor of settings.
    def self.configure(&)
      with self yield instance.settings
    end

    def self.pubsub_adapter
      # Return adapter-based pub/sub if configured, otherwise fallback to legacy
      if instance.adapter_based_pubsub
        instance.adapter_based_pubsub.not_nil!
      else
        instance.pubsub_adapter.instance
      end
    end

    # Initialize adapters based on configuration
    def initialize_adapters
      # Initialize pub/sub adapter based on configuration
      pubsub_config = settings.pubsub
      adapter_name = pubsub_config[:adapter]

      if adapter_name && adapter_name != "legacy"
        @adapter_based_pubsub = Amber::Adapters::AdapterFactory.create_pubsub_adapter(adapter_name)
      end
    end

    def self.router
      instance.router
    end

    def self.handler
      instance.handler
    end

    # Returns all registered routes as structured data for introspection.
    def self.all_routes : Array(Router::RouteInfo)
      instance.router.all_routes
    end

    def initialize
      initialize_adapters
    end

    @project_name : String?

    # Returns the app name with every character that is not a letter, number,
    # mark or underscore replaced by `_`, downcased.
    def project_name
      @project_name ||= settings.name.gsub { |char| Support::TextMatching.word_character?(char) ? char : '_' }.downcase
    end

    def run
      check_listener_settings!
      thread_count = settings.process_count
      if Cluster.master? && thread_count > 1
        thread_count.times { Cluster.fork }
        sleep
      else
        start
      end
    end

    def start
      check_listener_settings!
      time = Time.local
      # Each process applies its own collector settings: a worker started by `run` reaches
      # this method too.
      server_settings = settings.server
      ApplyCollectorSettings.new(server_settings).perform
      Log.info { "#{paint(version, :light_cyan)} serving application \"#{settings.name.capitalize}\" at #{paint(host_url, :light_cyan).mode(:underline)}" }
      handler.prepare_pipelines
      Amber::Jobs.auto_start
      server = build_http_server(server_settings)

      if socket_path = unix_socket_path
        self.class.bind_unix_socket(server, socket_path, listen_backlog: server_settings.listen_backlog)
      elsif ssl_enabled?
        bind_tls_listener(server)
      else
        self.class.bind_tcp_listener(server, settings.host, settings.port, settings.port_reuse, server_settings.tcp_nodelay?, server_settings.listen_backlog)
      end

      # Crystal does not implement Signal#trap on Windows. Windows services and
      # console processes are stopped by their host, so only install Amber's
      # graceful Ctrl-C handler on platforms where the runtime supports it.
      {% unless flag?(:win32) %}
        Signal::INT.trap do
          Signal::INT.reset
          Log.info { "Shutting down Amber" }
          server.close
        end
      {% end %}

      loop do
        begin
          Log.info { "Server started in #{paint(Amber.env, :yellow)}." }
          Log.info { paint("Startup Time #{Time.local - time}", :white) }
          server.listen
          break
        rescue e : IO::Error
          Log.error(exception: e) { "Restarting server..." }
          sleep 1.second
        end
      end
    end

    # :nodoc:
    #
    # Logs a warning when this process signs cookies with a random secret.
    def self.warn_about_a_random_secret_key_base : Nil
      return if Amber.settings.has_a_configured_secret_key_base?

      Log.warn do
        "No secret_key_base is set, so this process signs cookies with a random one. " \
        "Sessions end when it stops and other processes refuse them; set AMBER_SERVER_SECRET_KEY_BASE or server.secret_key_base."
      end
    end

    # :nodoc:
    #
    # Logs a warning when a sign-out reaches only the process that handled
    # it: more than one process, sessions in the cookie, and the revoked
    # session list in each process's own `memory` adapter.
    def self.warn_about_per_process_sign_outs : Nil
      settings = Amber.settings
      return unless settings.process_count > 1
      return unless {:signed_cookie, :encrypted_cookie}.includes?(settings.session[:store])
      return unless settings.session[:adapter] == "memory"

      Log.warn do
        "This app runs #{settings.process_count} processes with cookie sessions and session.adapter memory, " \
        "so a sign-out revokes the session only in the process that handled it; set session.adapter to a shared adapter such as Redis."
      end
    end

    def version
      "Amber #{Amber::VERSION}"
    end

    # Returns the `Amber::HTTP2::DualProtocolServer` for this process, built
    # from *server_settings* around the app's handler by `BuildHTTPServer`,
    # so every limit in *server_settings* applies to it. With the defaults an
    # idle HTTP/1.1 keep-alive connection is closed after
    # `Configuration::ServerConfig::DEFAULT_KEEP_ALIVE_TIMEOUT_SECONDS`.
    def build_http_server(server_settings : Configuration::ServerConfig) : Amber::HTTP2::DualProtocolServer
      BuildHTTPServer.new(handler, server_settings).perform
    end

    # See `.build_request_slot_pool`.
    def build_request_slot_pool(request_slots : Configuration::RequestSlotsConfig, max_connections : UInt32) : RequestSlotPool?
      self.class.build_request_slot_pool(request_slots, max_connections)
    end

    # Maps this process's request slot pool when `server.request_slots` is
    # on, sized from *max_connections* unless `count` is set, and starts its
    # trim fiber. Returns `nil` with request slots off. Each process (every
    # cluster worker included) maps its own.
    # collar: none, the instance `#build_request_slot_pool` passes through to it; request_slot_pool_spec.cr "#build_request_slot_pool" drives it, and ".count_for" holds the sizing edges
    def self.build_request_slot_pool(request_slots : Configuration::RequestSlotsConfig, max_connections : UInt32) : RequestSlotPool?
      unless request_slots.enabled?
        Log.info { describe_request_slots(request_slots, nil) }
        return nil
      end

      count = request_slots.count || RequestSlotPool.count_for(max_connections)
      pool = RequestSlotPool.new(count, request_slots.buffer_bytesize.to_u32, request_slots.poison_on_release?)
      pool.start_trimming(request_slots.trim_interval)
      Log.info { describe_request_slots(request_slots, pool) }
      pool
    end

    # The line the server logs at start for *request_slots*: the slot
    # count, buffer size and address space *pool* reserves, or that request
    # slots are off.
    def self.describe_request_slots(request_slots : Configuration::RequestSlotsConfig, pool : RequestSlotPool?) : String
      if pool
        "Request slots: #{pool.count} slots of #{pool.buffer_bytesize} bytes, #{(pool.region_bytesize / (1024 * 1024)).round(1)} MiB of address space reserved"
      else
        "Request slots: off (one #{request_slots.buffer_bytesize}-byte response buffer per HTTP/1.1 connection, pooled outputs on HTTP/2)"
      end
    end

    # See `.effective_max_connections`.
    def effective_max_connections(max_connections : UInt32) : UInt32
      self.class.effective_max_connections(max_connections)
    end

    # Raises the open file limit to fit *max_connections* and returns the
    # limit the server keeps. When the hard limit is too low to raise it far
    # enough, the limit shrinks to the files available, with one warning, so
    # accepts never fail with "Too many open files".
    # collar: none, reads and raises this process's real open file limit; the lowering and its warning are `.fit_connections_to`'s, collared in connection_limit_spec.cr ".fit_connections_to"
    def self.effective_max_connections(max_connections : UInt32) : UInt32
      return 0_u32 if max_connections == 0

      files_besides = RaiseOpenFileLimit::FILES_BESIDES_CONNECTIONS
      open_file_limit = RaiseOpenFileLimit.new(max_connections.to_i64 + files_besides).perform
      fit_connections_to(max_connections, open_file_limit)
    end

    # `.connections_fitting`, logging one warning when it lowers
    # *max_connections* to fit *open_file_limit*.
    def self.fit_connections_to(max_connections : UInt32, open_file_limit : Int64) : UInt32
      fitting_connections = connections_fitting(max_connections, open_file_limit)
      if fitting_connections < max_connections
        Log.warn { "server.max_connections lowered from #{max_connections} to #{fitting_connections} to fit the open file limit of #{open_file_limit}; raise LimitNOFILE to allow more" }
      end
      fitting_connections
    end

    # The most of *max_connections* that fit in *open_file_limit* open files,
    # leaving `RaiseOpenFileLimit::FILES_BESIDES_CONNECTIONS` (or a quarter of
    # a smaller limit) for the rest of the server, so a low limit still
    # leaves most of its files to connections instead of collapsing to one.
    # A negative *open_file_limit* means the platform has no such limit.
    def self.connections_fitting(max_connections : UInt32, open_file_limit : Int64) : UInt32
      return max_connections if open_file_limit < 0

      files_besides = {RaiseOpenFileLimit::FILES_BESIDES_CONNECTIONS.to_i64, open_file_limit // 4}.min
      room = {open_file_limit - files_besides, 1_i64}.max
      {max_connections.to_i64, room}.min.to_u32
    end

    # The line the server logs at start for its connection limit, listen
    # backlog and HTTP/1.1 deadlines.
    def self.describe_connection_settings(max_connections : UInt32, listen_backlog : UInt16, timeouts : ConnectionTimeouts) : String
      limit = max_connections == 0 ? "none" : max_connections.to_s
      keep_alive = describe_timeout(timeouts.keep_alive)
      request_head = describe_timeout(timeouts.request_head)
      request_body = describe_timeout(timeouts.request_body)
      write = describe_timeout(timeouts.write)
      keep_alive_under_pressure = describe_timeout(timeouts.keep_alive_under_pressure)
      "Connections: limit #{limit}, listen backlog #{listen_backlog}, keep-alive idle timeout #{keep_alive} (#{keep_alive_under_pressure} at #{ConnectionReaper::PRESSURE_PERCENT}% of the limit), request head deadline #{request_head}, request body deadline #{request_body}, response write deadline #{write}"
    end

    private def self.describe_timeout(timeout : Time::Span?) : String
      if timeout
        "#{timeout.total_seconds.to_i}s"
      else
        "none"
      end
    end

    def host_url
      if socket_path = unix_socket_path
        "unix://#{socket_path}"
      else
        "#{scheme}://#{settings.host}:#{settings.port}"
      end
    end

    # The `server.unix_socket` path, when the server listens on one.
    private def unix_socket_path : String?
      server_config = settings.server
      server_config.unix_socket if server_config.listens_on_unix_socket?
    end

    # Raises `Amber::Exceptions::ConfigurationError` before the server forks
    # or binds when `server.unix_socket` is combined with TLS or with more
    # than one process. The settings are read as they stand at start, after
    # the environment file, `AMBER_*` variables and `config/settings.cr`.
    #
    # In production it raises the same error when no `secret_key_base` is
    # configured, or only a blank one. In every environment it raises it for
    # a secret or a session lifetime `Settings#check_session_and_secrets!`
    # refuses.
    #
    # It also raises `Amber::Exceptions::TLSNotCompiledIn` when the settings
    # ask for TLS (`server.ssl`, or the `smtp` mailer with `use_tls` or
    # `use_implicit_tls`) and the
    # app does not require `amber/tls`, so the app stops at start instead of
    # at its first HTTPS connection or email.
    def check_listener_settings! : Nil
      # Settings changed in config/settings.cr after they loaded are checked here.
      settings.server.check_connection_settings!
      self.class.check_secret_key_base!
      settings.check_session_and_secrets!
      if unix_socket_path
        Amber::Configuration::ServerConfig.check_unix_socket!(settings.server_terminates_tls?, settings.process_count)
      end
      return if Amber::TLS.compiled_in?

      raise Amber::Exceptions::TLSNotCompiledIn.new(Amber::TLS::LISTENER) if ssl_enabled?
      mailer = settings.mailer
      if mailer.adapter_symbol == :smtp && (mailer.smtp.use_tls || mailer.smtp.use_implicit_tls)
        raise Amber::Exceptions::TLSNotCompiledIn.new(Amber::TLS::STARTTLS)
      end
    end

    # :nodoc:
    #
    # Raises `Amber::Exceptions::ConfigurationError` in production when no
    # `secret_key_base` is configured, or only a blank one. `run` and `start`
    # check it before they fork or bind, and `BuildHTTPServer` checks it for a
    # program that binds its own listeners.
    def self.check_secret_key_base! : Nil
      return if Amber.settings.has_a_configured_secret_key_base?
      return unless Amber.env.production?

      raise Amber::Exceptions::ConfigurationError.new(
        "server.secret_key_base is not set. Amber signs login cookies with it, so the server does not start in production without one. " \
        "Run `openssl rand -hex 32` once and set the result as AMBER_SERVER_SECRET_KEY_BASE, the same value for every process and host of this app."
      )
    end

    # Binds the HTTPS listener from `server.ssl`. Without `require "amber/tls"`
    # it raises `Amber::Exceptions::TLSNotCompiledIn`; `check_listener_settings!`
    # has already raised it before the server forks.
    private def bind_tls_listener(server : HTTP::Server) : Nil
      key_file = settings.ssl_key_file
      cert_file = settings.ssl_cert_file
      raise Amber::Exceptions::ConfigurationError.new("server.ssl needs both key_file and cert_file") unless key_file && cert_file

      # Expanded when this method is instantiated, after every file is
      # required, so `require "amber/tls"` may come before or after
      # `require "amber"`.
      {% if Amber::TLS.has_constant?(:Backend) %}
        server_settings = settings.server
        list_of_alpn_protocols = server_settings.http2.enabled? ? Amber::TLS::LIST_OF_ALPN_PROTOCOLS : Amber::TLS::LIST_OF_HTTP1_ALPN_PROTOCOLS
        Amber::TLS::Backend.bind_listener(server, settings.host, settings.port, key_file, cert_file, settings.port_reuse,
          tcp_nodelay: server_settings.tcp_nodelay?, list_of_alpn_protocols: list_of_alpn_protocols,
          listen_backlog: server_settings.listen_backlog, ssl_settings: server_settings.ssl)
      {% else %}
        raise Amber::Exceptions::TLSNotCompiledIn.new(Amber::TLS::LISTENER)
      {% end %}
    end

    # Binds *server* to *host*:*port* over plain HTTP on a `TCPListener`, which
    # sets `TCP_NODELAY` on each accepted connection when *tcp_nodelay* is true,
    # with a listen backlog of *listen_backlog*. Returns the address it listens
    # on. *port* runs from 0 (any free port) to 65535; anything else raises
    # `ArgumentError` before anything binds.
    def self.bind_tcp_listener(server : HTTP::Server, host : String, port : Int32, reuse_port : Bool, tcp_nodelay : Bool,
                               listen_backlog : UInt16 = Amber::Configuration::ServerConfig::DEFAULT_LISTEN_BACKLOG) : Socket::IPAddress
      unless port.in?(0..UInt16::MAX.to_i32)
        raise ArgumentError.new("server.port must be between 0 and 65535 to bind, got #{port}")
      end
      listener = TCPListener.new(host, port.to_u16, backlog: listen_backlog, reuse_port: reuse_port)
      listener.tcp_nodelay = tcp_nodelay
      begin
        server.bind(listener)
      rescue error
        listener.close
        raise error
      end
      listener.local_address
    end

    # Access mode of the socket file `server.unix_socket` creates: its owner
    # and group may connect, and no one else. Every peer on the socket is a
    # trusted proxy, so a wider mode would let any local user forge the
    # scheme and client address.
    UNIX_SOCKET_MODE = 0o660

    # Access mode of the `<socket>.lock` file that serializes binds: only the
    # server's own user may open it, so no one else can hold the lock.
    UNIX_SOCKET_LOCK_MODE = 0o600

    # :nodoc:
    #
    # Binds *server* to the UNIX socket at *socket_path*, replacing a socket
    # file a stopped server left behind. The check, the removal and the bind
    # run under an exclusive lock on `<socket_path>.lock`, so two servers
    # starting on one path at once cannot both see the old socket as stale
    # and one remove the socket the other has just bound. The socket is
    # created with `UNIX_SOCKET_MODE`, so no connection is accepted under a
    # wider mode first, with a listen backlog of *listen_backlog*.
    def self.bind_unix_socket(server : HTTP::Server, socket_path : String, lock_timeout : Time::Span = UNIX_SOCKET_LOCK_TIMEOUT,
                              listen_backlog : UInt16 = Amber::Configuration::ServerConfig::DEFAULT_LISTEN_BACKLOG) : Socket::UNIXAddress
      {% if flag?(:win32) %}
        raise Socket::BindError.new("server.unix_socket is not supported on Windows")
      {% else %}
        lock_path = "#{socket_path}.lock"
        check_unix_socket_lock_file(lock_path, File.info?(lock_path, follow_symlinks: false))
        lock_file = open_unix_socket_lock(lock_path)
        begin
          check_unix_socket_lock_file(lock_path, lock_file.info)
          hold_unix_socket_lock(lock_file, lock_path, lock_timeout) do
            remove_stale_unix_socket(socket_path)
            bind_unix_socket_with_mode(server, socket_path, listen_backlog)
          end
        ensure
          lock_file.close
        end
      {% end %}
    end

    # Opens the lock file at *lock_path* for appending, creating it with
    # `UNIX_SOCKET_LOCK_MODE`, in one step that neither follows a symlink nor
    # waits: a symlink, or a FIFO no process reads, put at the path after the
    # check fails the start with `Socket::BindError` instead of redirecting
    # or blocking it.
    private def self.open_unix_socket_lock(lock_path : String) : IO::FileDescriptor
      open_flags = LibC::O_WRONLY | LibC::O_CREAT | LibC::O_APPEND | LibC::O_NOFOLLOW | LibC::O_NONBLOCK | LibC::O_CLOEXEC
      file_descriptor = LibC.open(lock_path.check_no_null_byte, open_flags, UNIX_SOCKET_LOCK_MODE)
      if file_descriptor < 0
        raise Socket::BindError.new("server.unix_socket lock file #{lock_path} cannot be opened: #{Errno.value.message}")
      end

      IO::FileDescriptor.new(handle: file_descriptor)
    end

    # How long a start waits for another start to release the bind lock
    # before it fails with `Socket::BindError`.
    UNIX_SOCKET_LOCK_TIMEOUT = 10.seconds

    # :nodoc:
    #
    # Raises `Socket::BindError` unless *lock_info*, the lock file at
    # *lock_path*, is absent or a regular file this process's user owns and
    # no group or other user may open. A wider mode is refused rather than
    # narrowed: narrowing would not close a descriptor another user already
    # holds, which could keep the lock forever. It
    # runs on the path before the file is opened, so a symlink, a FIFO (whose
    # open would block) or another user's file fails the start with this
    # error, and again on the opened descriptor, in case the path was
    # replaced in between.
    def self.check_unix_socket_lock_file(lock_path : String, lock_info : File::Info?) : Nil
      return unless lock_info

      unless lock_info.type.file?
        raise Socket::BindError.new("server.unix_socket lock file #{lock_path} is not a regular file")
      end
      unless lock_info.owner_id == LibC.getuid.to_s
        raise Socket::BindError.new("server.unix_socket lock file #{lock_path} belongs to another user")
      end
      return if lock_info.permissions.value & 0o077 == 0

      raise Socket::BindError.new("server.unix_socket lock file #{lock_path} may be opened by other users; delete it and start again")
    end

    # Interval between attempts to take a lock another start holds.
    UNIX_SOCKET_LOCK_RETRY_INTERVAL = 50.milliseconds

    # Runs the block while holding an exclusive lock on *lock_file*. A start
    # that cannot take the lock within *lock_timeout*, because another
    # process holds it, raises `Socket::BindError` instead of waiting
    # forever.
    private def self.hold_unix_socket_lock(lock_file : IO::FileDescriptor, lock_path : String, lock_timeout : Time::Span, & : -> Socket::UNIXAddress) : Socket::UNIXAddress
      attempts_left = (lock_timeout / UNIX_SOCKET_LOCK_RETRY_INTERVAL).ceil.to_i
      loop do
        begin
          lock_file.flock_exclusive(blocking: false)
          break
        rescue error : IO::Error
          raise error unless error.os_error == Errno::EWOULDBLOCK
          if attempts_left <= 0
            raise Socket::BindError.new("server.unix_socket lock file #{lock_path} is held by another process")
          end
          attempts_left -= 1
          sleep UNIX_SOCKET_LOCK_RETRY_INTERVAL
        end
      end

      begin
        yield
      ensure
        lock_file.flock_unlock
      end
    end

    # Binds with a process umask that leaves the socket file at
    # `UNIX_SOCKET_MODE`, then restores the umask. The umask is
    # process-wide; this runs once, at start, before requests are served.
    # collar: none, private; the backlog's range is `ServerConfig.listen_backlog_within_range`'s, and unix_socket_listener_spec.cr ".bind_unix_socket" drives it
    private def self.bind_unix_socket_with_mode(server : HTTP::Server, socket_path : String, listen_backlog : UInt16) : Socket::UNIXAddress
      previous_umask = LibC.umask(0o777 & ~UNIX_SOCKET_MODE)
      begin
        unix_server = UNIXServer.new(socket_path, backlog: listen_backlog.to_i32)
        begin
          server.bind(unix_server)
        rescue error
          unix_server.close
          raise error
        end
        unix_server.local_address
      ensure
        LibC.umask(previous_umask)
      end
    end

    # :nodoc:
    #
    # A previous run leaves its socket file behind, and binding over it fails.
    # Only a socket that no server accepts connections on is removed: a socket
    # another running server still listens on raises `Socket::BindError`
    # instead of being taken over, and any other file at the path is left
    # alone so that the bind reports the conflict.
    def self.remove_stale_unix_socket(socket_path : String) : Nil
      socket_info = File.info?(socket_path, follow_symlinks: false)
      return unless socket_info
      return unless socket_info.type.socket?

      if unix_socket_accepts_connections?(socket_path)
        raise Socket::BindError.new("server.unix_socket #{socket_path} is in use by another running server")
      end

      File.delete(socket_path)
    end

    # Returns `true` when a server accepts connections on *socket_path*, and
    # `false` when the socket refuses them, which is what a socket file left
    # behind by a stopped server does.
    private def self.unix_socket_accepts_connections?(socket_path : String) : Bool
      probe = UNIXSocket.new(socket_path)
      probe.close
      true
    rescue error : Socket::ConnectError
      raise error unless error.os_error == Errno::ECONNREFUSED

      false
    end

    def ssl_enabled?
      settings.ssl_key_file && settings.ssl_cert_file
    end

    def scheme
      ssl_enabled? ? "https" : "http"
    end

    def settings
      Amber.settings
    end

    private def paint(value, color)
      Support::LogColor.paint(value, color, settings.logging.colorize)
    end
  end
end
