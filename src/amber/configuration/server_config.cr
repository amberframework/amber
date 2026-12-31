require "yaml"
require "../exceptions/configuration_error"
require "../support/trusted_proxy_network"
require "./http2_config"
require "./request_slots_config"

module Amber::Configuration
  # The HTTPS listener's settings, under `server.ssl`. Amber speaks TLS 1.3
  # only, on Beryl (`require "amber/tls"`); these name the certificate files
  # and the server's preferences within TLS 1.3.
  class SSLConfig
    include YAML::Serializable

    # TLS 1.3 cipher suites Amber's TLS can run, by their IANA names.
    LIST_OF_SUPPORTED_CIPHER_SUITES = ["TLS_AES_128_GCM_SHA256", "TLS_CHACHA20_POLY1305_SHA256", "TLS_AES_256_GCM_SHA384"]

    # Key exchange groups Amber's TLS can run, by their IANA names.
    LIST_OF_SUPPORTED_KEY_EXCHANGE_GROUPS = ["X25519MLKEM768", "x25519", "secp256r1"]

    # AES-128-GCM first: x86_64 and arm64 server CPUs have AES instructions,
    # and it is the cheapest of the three per record.
    DEFAULT_CIPHER_SUITES = ["TLS_AES_128_GCM_SHA256", "TLS_CHACHA20_POLY1305_SHA256", "TLS_AES_256_GCM_SHA384"]

    # X25519MLKEM768 first: the hybrid of ML-KEM-768 and X25519
    # (draft-ietf-tls-ecdhe-mlkem) holds against an attacker who records
    # traffic today and has a quantum computer later, and current browsers
    # send a key share for it. A client that supports the hybrid but sent no
    # key share for it gets one HelloRetryRequest; a client that does not
    # list it gets X25519, the cheapest classical exchange, in the same
    # round trip.
    DEFAULT_KEY_EXCHANGE_GROUPS = ["X25519MLKEM768", "x25519", "secp256r1"]

    # One ticket per full handshake: a client resumes with one, and each
    # extra ticket is another record written on every new connection.
    DEFAULT_SESSION_TICKET_COUNT = 1

    # The most session tickets the server may send after one handshake.
    LARGEST_SESSION_TICKET_COUNT = 16

    property key_file : String? = nil
    property cert_file : String? = nil

    # The cipher suites the server accepts, most preferred first. The server
    # picks the first one in this list that the client offers.
    @[YAML::Field(key: "cipher_suites")]
    property list_of_cipher_suites : Array(String) = DEFAULT_CIPHER_SUITES.dup

    # The key exchange groups the server accepts, most preferred first.
    @[YAML::Field(key: "key_exchange_groups")]
    property list_of_key_exchange_groups : Array(String) = DEFAULT_KEY_EXCHANGE_GROUPS.dup

    # How many session tickets the server sends after a full handshake, so a
    # returning client can resume without one. 0 sends none.
    property session_ticket_count : Int32 = DEFAULT_SESSION_TICKET_COUNT

    def initialize
    end

    def is_enabled? : Bool
      !key_file.nil? && !cert_file.nil?
    end

    # The messages that refuse the two files, `key_file` first; none when the
    # server may start. Without either file the server speaks plain HTTP. As
    # soon as one of them is set, blank included, both must name a path, so an
    # app that asks for HTTPS never serves plain HTTP instead.
    def self.list_of_file_refusals(key_file : String?, cert_file : String?) : Array(String)
      return [] of String if key_file.nil? && cert_file.nil?

      { {"key_file", key_file}, {"cert_file", cert_file} }.compact_map do |setting, path|
        next unless path.nil? || path.blank?
        "server.ssl.#{setting} is #{path ? "empty" : "not set"}; HTTPS needs both server.ssl.key_file and server.ssl.cert_file. " \
        "Set both, or leave both out to serve plain HTTP"
      end
    end

    # Raises `Amber::Exceptions::ConfigurationError` listing every setting
    # Amber's TLS cannot run: one of the two files without the other, an empty
    # cipher suite or group list, a name it does not know, or a session ticket
    # count outside 0 to 16. A single refusal keeps its own message.
    def validate! : Nil
      list_of_refusals = self.class.list_of_file_refusals(key_file, cert_file).map do |message|
        Amber::Exceptions::ConfigurationError.new(message)
      end
      add_name_refusal(list_of_refusals, "cipher_suites", list_of_cipher_suites, LIST_OF_SUPPORTED_CIPHER_SUITES)
      add_name_refusal(list_of_refusals, "key_exchange_groups", list_of_key_exchange_groups, LIST_OF_SUPPORTED_KEY_EXCHANGE_GROUPS)
      unless session_ticket_count.in?(0..LARGEST_SESSION_TICKET_COUNT)
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.ssl.session_ticket_count must be between 0 and #{LARGEST_SESSION_TICKET_COUNT}, got #{session_ticket_count}"
        )
      end
      Amber::Exceptions::ConfigurationError.raise_collected(list_of_refusals)
    end

    private def add_name_refusal(list_of_refusals : Array(Amber::Exceptions::ConfigurationError), key : String,
                                 list_of_names : Array(String), list_of_supported_names : Array(String)) : Nil
      if list_of_names.empty?
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.ssl.#{key} must name at least one of #{list_of_supported_names.join(", ")}"
        )
      elsif unknown_name = list_of_names.find { |name| !list_of_supported_names.includes?(name) }
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.ssl.#{key} entry #{unknown_name.inspect} is not one of #{list_of_supported_names.join(", ")}"
        )
      end
    end
  end

  class ServerConfig
    include YAML::Serializable

    # Loopback only: a reverse proxy on the same host (Caddy, nginx) is
    # trusted out of the box, and nothing else is.
    DEFAULT_TRUSTED_PROXIES = ["127.0.0.0/8", "::1"]

    # `trusted_proxy_headers` value for proxies that write `X-Forwarded-For`
    # and `X-Forwarded-Proto` (Caddy, nginx, HAProxy, cloud load balancers).
    TRUSTED_PROXY_HEADERS_X_FORWARDED = "x-forwarded"

    # `trusted_proxy_headers` value for proxies that write the RFC 7239
    # `Forwarded` header instead.
    TRUSTED_PROXY_HEADERS_FORWARDED = "forwarded"

    LIST_OF_TRUSTED_PROXY_HEADERS = [TRUSTED_PROXY_HEADERS_X_FORWARDED, TRUSTED_PROXY_HEADERS_FORWARDED]

    property host : String = "localhost"
    # The TCP port to listen on, 1 to 65535. Read through `PortConverter`,
    # so a YAML value outside that range is refused as the settings load.
    @[YAML::Field(converter: Amber::Configuration::ServerConfig::PortConverter)]
    property port : Int32 = 3000

    # Reads `server.port` from YAML as a whole number from 1 to 65535, so a
    # value outside that is refused with the setting's own message instead
    # of failing later at bind time.
    module PortConverter
      # Reads *node* as an `Int64` and returns it through
      # `ServerConfig.port_within_range`, which raises
      # `Amber::Exceptions::ConfigurationError` outside the range. A
      # non-integer raises `YAML::ParseException`.
      def self.from_yaml(context : YAML::ParseContext, node : YAML::Nodes::Node) : Int32
        ServerConfig.port_within_range(Int64.new(context, node))
      end

      # Writes *value* as a plain YAML integer.
      def self.to_yaml(value : Int32, yaml : YAML::Nodes::Builder) : Nil
        value.to_yaml(yaml)
      end
    end

    # Returns *value* as a `server.port`, or raises
    # `Amber::Exceptions::ConfigurationError` when it is below 1 or above
    # 65535 (`UInt16::MAX`). The YAML converter, the `AMBER_SERVER_PORT`
    # override, `validate!` and `check_connection_settings!` read through it.
    # The setting stays an `Int32` (`Amber::Environment::Settings#port` is
    # public as `Int32`); the listener takes it as a `UInt16`.
    def self.port_within_range(value : Int64) : Int32
      unless value.in?(1_i64..UInt16::MAX.to_i64)
        raise Amber::Exceptions::ConfigurationError.new("server.port must be between 1 and 65535, got #{value}")
      end
      value.to_i32
    end

    property port_reuse : Bool = true
    property process_count : Int32 = 1
    property secret_key_base : String = ""

    @[YAML::Field(key: "ssl")]
    property ssl : SSLConfig = SSLConfig.new

    @[YAML::Field(key: "http2")]
    property http2 : HTTP2Config = HTTP2Config.new

    # Response buffers from a pool mapped once per process (`RequestSlotsConfig`).
    @[YAML::Field(key: "request_slots")]
    property request_slots : RequestSlotsConfig = RequestSlotsConfig.new

    # The `trusted_proxies` list as written in YAML. Requests never read it;
    # they read `@trusted_proxy_snapshot`, which is rebuilt from it at load
    # and on every assignment.
    @[YAML::Field(key: "trusted_proxies")]
    @list_of_trusted_proxy_notations : Array(String) = DEFAULT_TRUSTED_PROXIES.dup

    # Which forwarding headers the trusted proxies write: `"x-forwarded"`
    # (the default) or `"forwarded"`. See `#trusted_proxy_headers=`.
    @[YAML::Field(key: "trusted_proxy_headers")]
    @trusted_proxy_headers : String = TRUSTED_PROXY_HEADERS_X_FORWARDED

    # Path of a UNIX socket to listen on instead of `host` and `port`, for a
    # reverse proxy on the same machine (`reverse_proxy unix//run/app.sock`
    # in Caddy). While it is set, every UNIX socket peer counts as a trusted
    # proxy: such a connection is local by construction, and the socket
    # file's permissions decide who may open it.
    property unix_socket : String? = nil

    # Starting size of the garbage collector's heap, in MiB, that the server
    # grows the heap to before it takes requests (see
    # `Amber::Server::GrowHeapToStartingSize`). 0 leaves the collector's own
    # starting size, a few hundred KiB.
    property gc_initial_heap_mib : Int32 = 0

    # Whether each connection the server accepts on `host` and `port`, plain
    # HTTP or TLS, gets `TCP_NODELAY`. On by default: a small write then goes
    # out at once instead of waiting for the ACK of the write before it, which
    # a Linux peer delays up to 40 ms. Turn it off only for a server that sends
    # few, large responses. A UNIX socket (`unix_socket`) has no such delay.
    property? tcp_nodelay : Bool = true

    # Listen backlog of every listener: how many connections the kernel queues
    # for the server before it accepts them. Crystal's own default is 128,
    # which a burst of new clients overflows; Linux then drops their SYNs and
    # each client retries a second or more later. Linux caps the value at
    # `net.core.somaxconn` (4,096 since kernel 5.4), macOS at
    # `kern.ipc.somaxconn`.
    DEFAULT_LISTEN_BACKLOG = 4_096_u16

    # Reads `server.listen_backlog` from YAML as a whole number from 1 to
    # 65535, so a value outside that is refused with the setting's own
    # message instead of a YAML type error. See decision 0056.
    module ListenBacklogConverter
      # Reads *node* as an `Int64` (an integer, YAML digit separators, or an
      # alias of an `Int64`) and returns it through
      # `ServerConfig.listen_backlog_within_range`, which raises
      # `Amber::Exceptions::ConfigurationError` outside 1 to 65535. A
      # non-integer raises `YAML::ParseException`.
      def self.from_yaml(context : YAML::ParseContext, node : YAML::Nodes::Node) : UInt16
        ServerConfig.listen_backlog_within_range(Int64.new(context, node))
      end

      # Writes *value* as a plain YAML integer.
      def self.to_yaml(value : UInt16, yaml : YAML::Nodes::Builder) : Nil
        value.to_yaml(yaml)
      end
    end

    # Returns *value* as a `server.listen_backlog`, or raises
    # `Amber::Exceptions::ConfigurationError` when it is below 1 or above
    # 65535 (`UInt16::MAX`). The YAML converter, the
    # `AMBER_SERVER_LISTEN_BACKLOG` override and `check_connection_settings!`
    # read through it.
    def self.listen_backlog_within_range(value : Int64) : UInt16
      unless value.in?(1_i64..UInt16::MAX.to_i64)
        raise Amber::Exceptions::ConfigurationError.new(
          "server.listen_backlog must be between 1 and #{UInt16::MAX}, got #{value}"
        )
      end
      value.to_u16
    end

    # 0: no connection limit, so an app that does not set
    # `server.max_connections` behaves as before. Apps generated by Amber CLI
    # set 3,000, sized for the smallest DigitalOcean droplet (1 vCPU, 512 MB)
    # serving TLS: each idle TLS connection on Beryl costs the process about
    # 61 KiB (37 KiB of it is plain HTTP's), the droplet has room for about
    # 3,900 to 4,300 of them, and a server that held 4,500 was killed for
    # running out of memory a few minutes later (Round 28, AC1).
    DEFAULT_MAX_CONNECTIONS = 0_u32

    # The largest `server.max_connections`: `Int32::MAX`. The connection
    # limit holds one slot per connection in a `Channel`, whose capacity is
    # an `Int32`, and neither Linux nor macOS lets one process hold more open
    # files than that. See decision 0055.
    LARGEST_MAX_CONNECTIONS = Int32::MAX.to_u32

    # Reads `server.max_connections` from YAML as a whole number from 0 to
    # `LARGEST_MAX_CONNECTIONS`, so a negative or too large value is refused
    # with the setting's own message instead of a YAML type error.
    module MaxConnectionsConverter
      # Reads *node* as an `Int64` (an integer, YAML digit separators, or an
      # alias of an `Int64`) and returns it through
      # `ServerConfig.max_connections_within_range`, which raises
      # `Amber::Exceptions::ConfigurationError` outside 0 to
      # `LARGEST_MAX_CONNECTIONS`. A non-integer raises `YAML::ParseException`.
      def self.from_yaml(context : YAML::ParseContext, node : YAML::Nodes::Node) : UInt32
        ServerConfig.max_connections_within_range(Int64.new(context, node))
      end

      # Writes *value* as a plain YAML integer.
      def self.to_yaml(value : UInt32, yaml : YAML::Nodes::Builder) : Nil
        value.to_yaml(yaml)
      end
    end

    # Returns *value* as a `server.max_connections`, or raises
    # `Amber::Exceptions::ConfigurationError` when it is below 0 or above
    # `LARGEST_MAX_CONNECTIONS`. The YAML converter, the
    # `AMBER_SERVER_MAX_CONNECTIONS` override and `check_connection_settings!`
    # read through it.
    def self.max_connections_within_range(value : Int64) : UInt32
      unless value.in?(0_i64..LARGEST_MAX_CONNECTIONS.to_i64)
        raise Amber::Exceptions::ConfigurationError.new(
          "server.max_connections must be between 0 (no limit) and #{LARGEST_MAX_CONNECTIONS}, got #{value}"
        )
      end
      value.to_u32
    end

    # How many connections the kernel queues for the server before it accepts
    # them. See `DEFAULT_LISTEN_BACKLOG`.
    @[YAML::Field(converter: Amber::Configuration::ServerConfig::ListenBacklogConverter)]
    property listen_backlog : UInt16 = DEFAULT_LISTEN_BACKLOG

    # The most connections the server process holds open at once, over plain
    # HTTP, TLS and `unix_socket` together. At the limit the server stops
    # accepting: new connections wait in the listen backlog until an open one
    # closes, so memory stays bounded instead of growing until the kernel
    # kills the process. 0 removes the limit; the largest is
    # `LARGEST_MAX_CONNECTIONS`. See `DEFAULT_MAX_CONNECTIONS`.
    @[YAML::Field(converter: Amber::Configuration::ServerConfig::MaxConnectionsConverter)]
    property max_connections : UInt32 = DEFAULT_MAX_CONNECTIONS

    # 150 seconds: how long an idle HTTP/1.1 keep-alive connection stays open
    # when an app does not set `server.keep_alive_timeout_seconds`.
    #
    # It sits above how long common reverse proxies keep an idle pooled
    # connection to their upstream: Caddy's `reverse_proxy` 2 minutes, nginx's
    # `keepalive_timeout` in an `upstream` block 60 s, an AWS Application Load
    # Balancer 60 s. A proxy that pools upstream connections must close an
    # idle one before the app does. When the app closes first, the proxy can
    # send a request on a connection the app is shutting down, and it answers
    # the client with a 502 for any request it cannot safely retry. Behind a
    # proxy whose upstream idle timeout is 150 s or more, set
    # `keep_alive_timeout_seconds` above it, or lower the proxy's. Cloudflare
    # keeps an idle origin connection 900 s and that cannot be changed, so an
    # app Cloudflare reaches directly sets 905 or more; with Caddy between
    # them, the app faces Caddy's 2-minute pool and 150 is safe.
    #
    # It stays under how long browsers keep an idle socket (Chrome about
    # 300 s), so a burst of visitors who leave stops costing memory (about 57
    # to 61 KiB per idle TLS connection on Beryl) a few minutes later instead
    # of whenever each browser gives up. Through 2.0.0-beta.18 the default
    # was 0: an app that did not set it held idle connections forever.
    DEFAULT_KEEP_ALIVE_TIMEOUT_SECONDS = 150

    # Seconds a keep-alive connection may wait for the first byte of its
    # next request before the server closes it; without
    # `request_head_timeout_seconds`, also how long a new connection may take
    # to send its first request. See `DEFAULT_KEEP_ALIVE_TIMEOUT_SECONDS`.
    # Every server Amber builds applies it, HTTP/1.1-only or serving HTTP/2
    # too, on every listener; HTTP/2 connections use
    # `server.http2.idle_timeout_seconds` instead, and a connection upgraded
    # to a WebSocket has no keep-alive deadline. 0 turns it off, so an idle
    # connection is held for as long as its client keeps it open.
    property keep_alive_timeout_seconds : Int32 = DEFAULT_KEEP_ALIVE_TIMEOUT_SECONDS

    # Seconds a keep-alive connection may wait for its next request while
    # the server holds at least 90% of `max_connections` open: under that
    # pressure the server closes idle keep-alive connections after this long
    # instead of `keep_alive_timeout_seconds`, so idle clients give their
    # slots to new ones waiting in the listen backlog. 0 (the default)
    # turns it off. It needs `max_connections` above 0.
    property keep_alive_timeout_under_pressure_seconds : Int32 = 0

    # Seconds a whole request head may take to arrive: from accept for a
    # connection's first request (its TLS handshake included), and from the
    # first byte of each later one. It is a wall-clock deadline: a client
    # that sends nothing, or sends its head a byte at a time, over HTTP or
    # HTTPS, is closed at the deadline, so it cannot hold a
    # `max_connections` slot. 0 (the default) sets none; apps generated by
    # Amber CLI set 10.
    property request_head_timeout_seconds : Int32 = 0

    # Seconds a whole request body may take to arrive, from the end of its
    # head: a client that sends its body slowly is closed at the deadline.
    # 0 (the default) sets none; apps generated by Amber CLI set 30. The
    # app's own work on a request has no deadline.
    property request_body_timeout_seconds : Int32 = 0

    # A progress deadline, in seconds, for writing each response: it starts
    # at the response's first write and is extended by this much each time
    # the client accepts another 64 KiB. A large download or a stream that
    # keeps moving goes on; a client that stops reading, or reads slower
    # than 64 KiB per this many seconds, is closed. 0 (the default) sets
    # none; apps generated by Amber CLI set 30. WebSocket and HTTP/2
    # connections have no deadline from these settings; `server.http2`'s own
    # timeouts apply to HTTP/2.
    property write_timeout_seconds : Int32 = 0

    # The garbage collector's free space divisor, set before the server takes
    # requests (see `Amber::Server::SetCollectorFreeSpaceDivisor`). The
    # collector lets the heap grow by about heap size / divisor before it
    # collects again; 1 lets it grow to about twice the live data, so it
    # collects less often and holds more memory. 0 leaves the collector's own
    # value (3, or what `GC_FREE_SPACE_DIVISOR` set).
    property gc_free_space_divisor : Int32 = 0

    # A ceiling on the garbage collector's heap, in MiB, set before the
    # server takes requests (see `Amber::Server::CapCollectorHeap`). Past it
    # an allocation fails and the process stops, so a supervisor restarts
    # it, rather than the kernel killing a process on a small machine. 0 (the
    # default) sets no ceiling. At least `gc_initial_heap_mib` when both are
    # set.
    property gc_max_heap_mib : Int32 = 0

    # Turns on the collector's incremental, generational mode before the
    # server takes requests (see `Amber::Server::EnableIncrementalCollection`):
    # most collections then mark only what changed since the last one.
    property? gc_incremental : Bool = false

    # With `gc_incremental`, how long one step of a collection aims to take,
    # in milliseconds; the collector splits a collection into steps of about
    # this length. 0 (the default) keeps whole, generational collections.
    property gc_pause_target_ms : Int32 = 0

    # The validated, parsed form of `trusted_proxies`. Nothing changes it
    # after it is built: an assignment builds a new one and replaces the
    # reference, so a request running on another thread sees either the old
    # list or the new one, never a list in the middle of an edit.
    private class TrustedProxySnapshot
      getter list_of_notations : Array(String)
      getter list_of_networks : Slice(Amber::Support::TrustedProxyNetwork)

      # Parses *list_of_notations*, raising
      # `Amber::Exceptions::ConfigurationError` naming the first entry that is
      # not an IP address or CIDR block, or that trusts every address.
      def self.parse(list_of_notations : Array(String)) : self
        list_of_networks = list_of_notations.map do |notation|
          network = Amber::Support::TrustedProxyNetwork.parse(notation)
          if network.covers_every_address?
            raise Amber::Exceptions::ConfigurationError.new(
              "server.trusted_proxies entry #{notation.inspect} trusts every address, so any client could " \
              "choose its own scheme and address; list the proxy's own addresses or network instead"
            )
          end
          network
        end
        new(list_of_notations.dup, Amber::Support::TrustedProxyNetwork.read_only_slice(list_of_networks))
      end

      private def initialize(@list_of_notations : Array(String), @list_of_networks : Slice(Amber::Support::TrustedProxyNetwork))
      end
    end

    @[YAML::Field(ignore: true)]
    @trusted_proxy_snapshot : TrustedProxySnapshot = TrustedProxySnapshot.parse(DEFAULT_TRUSTED_PROXIES)

    def initialize
    end

    # Validates the forwarding settings read from YAML, so a bad entry fails
    # while the settings load rather than on a request.
    def after_initialize
      @trusted_proxy_snapshot = TrustedProxySnapshot.parse(@list_of_trusted_proxy_notations)
      self.class.check_trusted_proxy_headers!(@trusted_proxy_headers)
    end

    # Returns a copy of the IP addresses and CIDR blocks of the reverse
    # proxies allowed to report the client's scheme and address. Assign a new
    # list to change it; editing the returned array changes nothing.
    #
    # ```yaml
    # server:
    #   trusted_proxies:
    #     - "127.0.0.1"
    #     - "10.0.0.0/8"
    # ```
    def trusted_proxies : Array(String)
      @trusted_proxy_snapshot.list_of_notations.dup
    end

    # Replaces the trusted proxy list. Raises
    # `Amber::Exceptions::ConfigurationError` when an entry is not an IP
    # address or CIDR block, or is a `/0` block that trusts every address.
    def trusted_proxies=(list_of_notations : Array(String)) : Array(String)
      snapshot = TrustedProxySnapshot.parse(list_of_notations)
      @list_of_trusted_proxy_notations = snapshot.list_of_notations.dup
      @trusted_proxy_snapshot = snapshot
      list_of_notations
    end

    # Returns the trusted proxies parsed into networks, as a read-only slice
    # of the current snapshot: writing to it raises.
    def trusted_proxy_networks : Slice(Amber::Support::TrustedProxyNetwork)
      @trusted_proxy_snapshot.list_of_networks
    end

    # Returns which forwarding headers the trusted proxies write:
    # `"x-forwarded"` (`X-Forwarded-For` and `X-Forwarded-Proto`, the default)
    # or `"forwarded"` (RFC 7239 `Forwarded`). Amber reads only that family,
    # because a proxy passes the other family through from the client
    # unchanged, so believing it would let the client choose its own address
    # and scheme.
    def trusted_proxy_headers : String
      @trusted_proxy_headers
    end

    # Sets which forwarding headers the trusted proxies write. Raises
    # `Amber::Exceptions::ConfigurationError` for a value other than
    # `"x-forwarded"` or `"forwarded"`.
    def trusted_proxy_headers=(header_family : String) : String
      self.class.check_trusted_proxy_headers!(header_family)
      @trusted_proxy_headers = header_family
    end

    # Returns `true` when the trusted proxies write the RFC 7239 `Forwarded`
    # header rather than the `X-Forwarded-*` headers.
    def reads_forwarded_header? : Bool
      @trusted_proxy_headers == TRUSTED_PROXY_HEADERS_FORWARDED
    end

    # :nodoc:
    def self.check_trusted_proxy_headers!(header_family : String) : Nil
      return if LIST_OF_TRUSTED_PROXY_HEADERS.includes?(header_family)

      raise Amber::Exceptions::ConfigurationError.new(
        "server.trusted_proxy_headers must be one of #{LIST_OF_TRUSTED_PROXY_HEADERS.join(", ")}, got #{header_family.inspect}"
      )
    end

    # Returns `true` when the server listens on `unix_socket` rather than TCP.
    def listens_on_unix_socket? : Bool
      socket_path = unix_socket
      !socket_path.nil? && !socket_path.empty?
    end

    # Raises `Amber::Exceptions::ConfigurationError` when a server listening
    # on `unix_socket` would also terminate TLS or run a *process_count* other
    # than 1, listing both when both hold.
    # `Amber::Server#run` calls it with the effective settings before it
    # forks or binds.
    def self.check_unix_socket!(terminates_tls : Bool, process_count : Int32) : Nil
      list_of_refusals = [] of Amber::Exceptions::ConfigurationError
      if terminates_tls
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.unix_socket cannot be combined with server.ssl; terminate TLS at the proxy"
        )
      end

      unless process_count == 1
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.unix_socket requires server.process_count 1, got #{process_count}"
        )
      end

      Amber::Exceptions::ConfigurationError.raise_collected(list_of_refusals)
    end

    # Raises `Amber::Exceptions::ConfigurationError` listing every port,
    # connection, collector, TLS, request-slot or HTTP/2 setting outside its
    # range; a single refusal keeps its own message. `validate!` runs the same checks
    # when the settings load, and `Amber::Server#start` and
    # `BuildHTTPServer#perform` run this method, so a value changed in
    # `config/settings.cr` is checked too.
    def check_connection_settings! : Nil
      list_of_refusals = [] of Amber::Exceptions::ConfigurationError
      Amber::Exceptions::ConfigurationError.collect(list_of_refusals) do
        self.class.port_within_range(@port.to_i64)
      end
      collect_connection_setting_refusals(list_of_refusals)
      Amber::Exceptions::ConfigurationError.collect(list_of_refusals) { http2.validate! }
      Amber::Exceptions::ConfigurationError.raise_collected(list_of_refusals)
    end

    # Adds a refusal to *list_of_refusals* for each setting other than
    # `port` that `check_connection_settings!` refuses (`validate!` checks
    # `port` first, in its own place in the list).
    private def collect_connection_setting_refusals(list_of_refusals : Array(Amber::Exceptions::ConfigurationError)) : Nil
      unless @gc_free_space_divisor >= 0
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.gc_free_space_divisor must be 0 or more, got #{@gc_free_space_divisor}"
        )
      end

      unless @gc_max_heap_mib >= 0
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.gc_max_heap_mib must be 0 or more, got #{@gc_max_heap_mib}"
        )
      end

      if @gc_max_heap_mib > 0 && @gc_max_heap_mib < @gc_initial_heap_mib
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.gc_max_heap_mib (#{@gc_max_heap_mib}) must be at least server.gc_initial_heap_mib (#{@gc_initial_heap_mib})"
        )
      end

      unless @gc_pause_target_ms >= 0
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.gc_pause_target_ms must be 0 or more, got #{@gc_pause_target_ms}"
        )
      end

      # A `UInt16` is never above 65535; a value set in `config/settings.cr`
      # can still be 0.
      Amber::Exceptions::ConfigurationError.collect(list_of_refusals) do
        self.class.listen_backlog_within_range(@listen_backlog.to_i64)
      end

      # A value set in `config/settings.cr` can be past the largest.
      Amber::Exceptions::ConfigurationError.collect(list_of_refusals) do
        self.class.max_connections_within_range(@max_connections.to_i64)
      end

      unless @keep_alive_timeout_seconds >= 0
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.keep_alive_timeout_seconds must be 0 (none) or more, got #{@keep_alive_timeout_seconds}"
        )
      end

      unless @keep_alive_timeout_under_pressure_seconds >= 0
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.keep_alive_timeout_under_pressure_seconds must be 0 (off) or more, got #{@keep_alive_timeout_under_pressure_seconds}"
        )
      end

      if @keep_alive_timeout_under_pressure_seconds > 0 && @max_connections == 0
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.keep_alive_timeout_under_pressure_seconds needs server.max_connections above 0"
        )
      end

      unless @write_timeout_seconds >= 0
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.write_timeout_seconds must be 0 (none) or more, got #{@write_timeout_seconds}"
        )
      end

      unless @request_body_timeout_seconds >= 0
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.request_body_timeout_seconds must be 0 (none) or more, got #{@request_body_timeout_seconds}"
        )
      end

      unless @request_head_timeout_seconds >= 0
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.request_head_timeout_seconds must be 0 (none) or more, got #{@request_head_timeout_seconds}"
        )
      end

      Amber::Exceptions::ConfigurationError.collect(list_of_refusals) { ssl.validate! }
      Amber::Exceptions::ConfigurationError.collect(list_of_refusals) { request_slots.validate! }
    end

    # Raises `Amber::Exceptions::ConfigurationError` listing every `server`
    # setting it refuses, including the connection, HTTP/2, TLS and request
    # slot settings, so one boot reports them all; a single refusal keeps its
    # own message. In production a blank `secret_key_base` is refused too.
    def validate!(environment : Amber::Environment::Env? = nil) : Nil
      list_of_refusals = [] of Amber::Exceptions::ConfigurationError

      Amber::Exceptions::ConfigurationError.collect(list_of_refusals) do
        self.class.port_within_range(@port.to_i64)
      end

      unless @gc_initial_heap_mib >= 0
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.gc_initial_heap_mib must be 0 or more, got #{@gc_initial_heap_mib}"
        )
      end

      collect_connection_setting_refusals(list_of_refusals)

      unless @process_count >= 1
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.process_count must be at least 1, got #{@process_count}"
        )
      end

      if environment && environment.production?
        if @secret_key_base.blank?
          list_of_refusals << Amber::Exceptions::ConfigurationError.new(
            "server.secret_key_base must be set in production"
          )
        end
      end

      if !@secret_key_base.blank? && @secret_key_base.bytesize < Amber::Environment::Settings::MINIMUM_SECRET_BYTESIZE
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "server.secret_key_base must be at least #{Amber::Environment::Settings::MINIMUM_SECRET_BYTESIZE} bytes, got #{@secret_key_base.bytesize}"
        )
      end

      Amber::Exceptions::ConfigurationError.collect(list_of_refusals) { http2.validate! }

      if listens_on_unix_socket?
        # Below 1 the process_count refusal above already names the value, so
        # the UNIX-socket check is given 1 and does not report it a second time.
        counted_processes = @process_count >= 1 ? @process_count : 1
        Amber::Exceptions::ConfigurationError.collect(list_of_refusals) do
          self.class.check_unix_socket!(ssl.is_enabled?, counted_processes)
        end
      end

      { {"key_file", ssl.key_file}, {"cert_file", ssl.cert_file} }.each do |setting, path|
        # `ssl.validate!` has already refused a blank path.
        next if path.nil? || path.blank? || File.exists?(path)
        list_of_refusals << Amber::Exceptions::ConfigurationError.new("server.ssl.#{setting} does not exist: #{path}")
      end

      Amber::Exceptions::ConfigurationError.raise_collected(list_of_refusals)
    end
  end
end
