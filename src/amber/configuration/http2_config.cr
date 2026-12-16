require "yaml"
require "./interval_limit"

module Amber::Configuration
  # The `server.http2` settings: whether the server speaks HTTP/2, the limits
  # each HTTP/2 connection runs under and its timeouts.
  #
  # HTTP/2 is on by default. Over TLS the server offers `h2` and `http/1.1`
  # in ALPN and serves whichever the client picks. On a plain TCP listener or
  # a UNIX socket a connection that opens with the HTTP/2 preface is served
  # as HTTP/2 ("prior knowledge" h2c, as a proxy such as Caddy speaks it),
  # and any other connection as HTTP/1.1 (`h2c: false` turns that off).
  #
  # WebSockets run over HTTP/2 too (RFC 8441 extended CONNECT): the server
  # advertises SETTINGS_ENABLE_CONNECT_PROTOCOL, and a browser opens each
  # WebSocket as one stream of its HTTP/2 connection, reaching the same
  # socket routes and channels as an HTTP/1.1 Upgrade
  # (`extended_connect: false` turns that off, and browsers then open
  # WebSockets on a separate HTTP/1.1 connection).
  #
  # ```yaml
  # server:
  #   http2:
  #     enabled: true
  #     h2c: true
  #     extended_connect: true
  #     limits: public_server
  #     max_concurrent_streams: 100
  #     idle_timeout_seconds: 300
  # ```
  class HTTP2Config
    include YAML::Serializable

    # `limits` value for a server that faces the internet: the tight limits
    # of `Mica::HTTP2::ConnectionLimits::PUBLIC_SERVER`.
    LIMITS_PUBLIC_SERVER = "public_server"

    # `limits` value for a server that only a trusted proxy reaches: the
    # larger header and frame allowances of
    # `Mica::HTTP2::ConnectionLimits::INTERNAL_SERVER`.
    LIMITS_INTERNAL_SERVER = "internal_server"

    LIST_OF_LIMITS = [LIMITS_PUBLIC_SERVER, LIMITS_INTERNAL_SERVER]

    # Reads a number of seconds written as an integer (`60`) or a decimal
    # (`0.5`), with YAML's digit separators (`1_000.5`), or as an alias
    # (`*interval`) of another such value.
    module SecondsConverter
      def self.from_yaml(context : YAML::ParseContext, node : YAML::Nodes::Node) : Float64
        context.read_alias?(node, Float64) { |seconds| return seconds }

        unless node.is_a?(YAML::Nodes::Scalar)
          node.raise "Expected a number of seconds, not #{node.class.name}"
        end
        seconds = node.value.to_f? || number_with_separators?(node)
        node.raise("Expected a number of seconds, not #{node.value.inspect}") unless seconds
        context.record_anchor(node, seconds)
        seconds
      end

      private def self.number_with_separators?(node : YAML::Nodes::Scalar) : Float64?
        return unless node.value.includes?('_')
        value = YAML::Schema::Core.parse_scalar(node)
        value.to_f if value.is_a?(Int64 | Float64)
      end

      def self.to_yaml(value : Float64, yaml : YAML::Nodes::Builder) : Nil
        value.to_yaml(yaml)
      end
    end

    # The largest value `initial_window_size`, `connection_window_size` and
    # `max_header_list_bytes` accept: 2^31 - 1, the largest flow-control
    # window RFC 9113 section 6.9.1 allows, and the largest size
    # `Mica::HTTP2::ConnectionLimits` holds.
    LARGEST_BYTE_COUNT = 2_147_483_647_u32

    # Returns the byte count written for *setting* in its
    # `AMBER_SERVER_HTTP2_*` variable as a `UInt32`, or raises
    # `Amber::Exceptions::ConfigurationError` naming *setting* and *written*
    # when *written* is not a whole number from *smallest* to
    # `LARGEST_BYTE_COUNT`.
    #
    # *written* is the variable's text. It is read as a plain decimal number,
    # as the other `AMBER_SERVER_HTTP2_*` variables are, so a negative number,
    # one too large for any integer type, or text such as `0x10` or `1_000`
    # is refused with the setting's name and the text itself.
    def self.check_written_byte_count!(setting : String, written : String, smallest : UInt32) : UInt32
      check_byte_count!(setting, written.to_i64?, written, smallest)
    end

    # Reads the byte count *node* gives for *setting*: a scalar, or the scalar
    # an alias points to, read as YAML reads any integer setting (digit
    # separators, `0x` and `0o`, and a leading `0` for octal). The count is
    # checked against this setting's own range, so an alias of another
    # setting's smaller value is refused too, and a number too large for an
    # `Int64` is refused with `Amber::Exceptions::ConfigurationError` naming
    # *setting*. Raises `YAML::ParseException` naming *setting* for a list or
    # a map.
    def self.read_written_byte_count(node : YAML::Nodes::Node, setting : String, smallest : UInt32) : UInt32
      scalar = node.is_a?(YAML::Nodes::Alias) ? node.value : node
      unless scalar.is_a?(YAML::Nodes::Scalar)
        node.raise "Expected a number of bytes for server.http2.#{setting}, not #{(scalar || node).class.name}"
      end
      count = begin
        Int64.new(YAML::ParseContext.new, scalar)
      rescue YAML::ParseException
        nil
      end
      check_byte_count!(setting, count, scalar.value, smallest)
    end

    # Returns *count* as a `UInt32`, or raises
    # `Amber::Exceptions::ConfigurationError` with `byte_count_error` when it
    # is nil (*written* is not a number, or one too large for an `Int64`) or
    # outside *smallest* to `LARGEST_BYTE_COUNT`.
    private def self.check_byte_count!(setting : String, count : Int64?, written : String, smallest : UInt32) : UInt32 # count can be negative: the number parsed from the text, before the range check
      unless count && smallest <= count <= LARGEST_BYTE_COUNT
        raise Amber::Exceptions::ConfigurationError.new(byte_count_error(setting, written, smallest))
      end
      count.to_u32
    end

    # Builds the refusal message for *written*, the text or number given for
    # *setting*. `check_byte_count!` and `validate!` raise it. :nodoc:
    def self.byte_count_error(setting : String, written : String, smallest : UInt32) : String
      "server.http2.#{setting} must be between #{smallest} and #{LARGEST_BYTE_COUNT}, got #{written}"
    end

    # Reads `initial_window_size` (1 to `LARGEST_BYTE_COUNT`).
    module InitialWindowSizeConverter
      def self.from_yaml(context : YAML::ParseContext, node : YAML::Nodes::Node) : UInt32
        HTTP2Config.read_written_byte_count(node, "initial_window_size", 1_u32)
      end

      def self.to_yaml(value : UInt32, yaml : YAML::Nodes::Builder) : Nil
        value.to_yaml(yaml)
      end
    end

    # Reads `connection_window_size` (65535 to `LARGEST_BYTE_COUNT`).
    module ConnectionWindowSizeConverter
      def self.from_yaml(context : YAML::ParseContext, node : YAML::Nodes::Node) : UInt32
        HTTP2Config.read_written_byte_count(node, "connection_window_size", SMALLEST_CONNECTION_WINDOW_SIZE)
      end

      def self.to_yaml(value : UInt32, yaml : YAML::Nodes::Builder) : Nil
        value.to_yaml(yaml)
      end
    end

    # Reads `max_header_list_bytes` (1 to `LARGEST_BYTE_COUNT`).
    module MaxHeaderListBytesConverter
      def self.from_yaml(context : YAML::ParseContext, node : YAML::Nodes::Node) : UInt32
        HTTP2Config.read_written_byte_count(node, "max_header_list_bytes", 1_u32)
      end

      def self.to_yaml(value : UInt32, yaml : YAML::Nodes::Builder) : Nil
        value.to_yaml(yaml)
      end
    end

    # The smallest `connection_window_size`: 65,535, the window every
    # connection starts with (RFC 9113 section 6.9.2), which the server can
    # only raise.
    SMALLEST_CONNECTION_WINDOW_SIZE = 65_535_u32

    # Whether the server speaks HTTP/2 at all. With `false`, TLS offers only
    # `http/1.1` and every plaintext connection is HTTP/1.1.
    @[YAML::Field(key: "enabled")]
    property? enabled : Bool = true

    # Whether a plaintext connection (TCP or UNIX socket) that opens with the
    # HTTP/2 preface is served as HTTP/2.
    @[YAML::Field(key: "h2c")]
    property? serves_h2c : Bool = true

    # Whether HTTP/2 connections take WebSockets (RFC 8441 extended CONNECT):
    # the server sends SETTINGS_ENABLE_CONNECT_PROTOCOL 1 and serves a
    # CONNECT stream with `:protocol websocket` through the app's socket
    # routes. With `false`, a CONNECT with `:protocol` is reset with
    # PROTOCOL_ERROR and clients fall back to an HTTP/1.1 Upgrade.
    @[YAML::Field(key: "extended_connect")]
    property? allows_extended_connect : Bool = true

    # The preset the per-connection limits start from: `"public_server"`
    # (the default) or `"internal_server"`.
    property limits : String = LIMITS_PUBLIC_SERVER

    # SETTINGS_MAX_CONCURRENT_STREAMS: how many requests one connection may
    # have open at once. Unset, the preset's (100 for `public_server`, 250
    # for `internal_server`).
    property max_concurrent_streams : Int32? = nil

    # SETTINGS_INITIAL_WINDOW_SIZE: the request body bytes a stream may send
    # before the handler reads them. Unset, the preset's (65,535 or 1 MiB).
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::InitialWindowSizeConverter)]
    property initial_window_size : UInt32? = nil

    # The request body bytes all streams of one connection may send before
    # their handlers read them. Unset, the preset's (1 MiB or 16 MiB).
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::ConnectionWindowSizeConverter)]
    property connection_window_size : UInt32? = nil

    # SETTINGS_MAX_HEADER_LIST_SIZE: the decoded size of one request's
    # header list. Unset, the preset's (16 KiB or 64 KiB).
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::MaxHeaderListBytesConverter)]
    property max_header_list_bytes : UInt32? = nil

    # SETTINGS_HEADER_TABLE_SIZE: the bytes of HPACK dynamic table the
    # server keeps for each connection's request headers, which caps the table
    # the client may compress them with. `0` turns the table off (smaller
    # state per connection, larger request headers on the wire). Unset, the
    # preset's (4,096 for both).
    property header_table_size : Int32? = nil

    # How many streams one connection may open in its lifetime before the
    # server sends a graceful GOAWAY and the client reconnects. Unset, the
    # preset's (10,000 or 1,000,000).
    property max_streams_per_connection : Int32? = nil

    # How long a new connection has to send its preface and SETTINGS. Every
    # timeout below is above 0 and at most `MAX_INTERVAL_SECONDS` (one day).
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    getter preface_timeout_seconds : Float64 = 10.0

    # How long a connection with no open stream may stay silent before the
    # server closes it with GOAWAY.
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    getter idle_timeout_seconds : Float64 = 300.0

    # How long a frame or header block that has begun may take to arrive
    # in full.
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    getter header_timeout_seconds : Float64 = 10.0

    # How long the client may stay silent while requests are open before the
    # server sends a PING, and how long that PING may wait for its ACK
    # before the server takes the client for gone.
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    getter ping_timeout_seconds : Float64 = 20.0

    # How long a graceful shutdown waits for open requests to finish before
    # it resets them and closes their connections.
    @[YAML::Field(converter: Amber::Configuration::HTTP2Config::SecondsConverter)]
    getter drain_timeout_seconds : Float64 = 30.0

    def initialize
    end

    # Sets `preface_timeout_seconds`. Raises `Amber::Exceptions::ConfigurationError`
    # above `MAX_INTERVAL_SECONDS` (one day); `validate!` refuses 0 and below.
    def preface_timeout_seconds=(seconds : Float64) : Float64
      @preface_timeout_seconds = IntervalLimit.check!("server.http2.preface_timeout_seconds", seconds)
    end

    # Sets `idle_timeout_seconds`. Raises `Amber::Exceptions::ConfigurationError`
    # above `MAX_INTERVAL_SECONDS` (one day); `validate!` refuses 0 and below.
    def idle_timeout_seconds=(seconds : Float64) : Float64
      @idle_timeout_seconds = IntervalLimit.check!("server.http2.idle_timeout_seconds", seconds)
    end

    # Sets `header_timeout_seconds`. Raises `Amber::Exceptions::ConfigurationError`
    # above `MAX_INTERVAL_SECONDS` (one day); `validate!` refuses 0 and below.
    def header_timeout_seconds=(seconds : Float64) : Float64
      @header_timeout_seconds = IntervalLimit.check!("server.http2.header_timeout_seconds", seconds)
    end

    # Sets `ping_timeout_seconds`. Raises `Amber::Exceptions::ConfigurationError`
    # above `MAX_INTERVAL_SECONDS` (one day); `validate!` refuses 0 and below.
    def ping_timeout_seconds=(seconds : Float64) : Float64
      @ping_timeout_seconds = IntervalLimit.check!("server.http2.ping_timeout_seconds", seconds)
    end

    # Sets `drain_timeout_seconds`. Raises `Amber::Exceptions::ConfigurationError`
    # above `MAX_INTERVAL_SECONDS` (one day); `validate!` refuses 0 and below.
    def drain_timeout_seconds=(seconds : Float64) : Float64
      @drain_timeout_seconds = IntervalLimit.check!("server.http2.drain_timeout_seconds", seconds)
    end

    def preface_timeout : Time::Span
      @preface_timeout_seconds.seconds
    end

    def idle_timeout : Time::Span
      @idle_timeout_seconds.seconds
    end

    def header_timeout : Time::Span
      @header_timeout_seconds.seconds
    end

    def ping_timeout : Time::Span
      @ping_timeout_seconds.seconds
    end

    def drain_timeout : Time::Span
      @drain_timeout_seconds.seconds
    end

    # Returns `true` when the limits start from the internal-server preset.
    def uses_internal_server_limits? : Bool
      @limits == LIMITS_INTERNAL_SERVER
    end

    def validate! : Nil
      list_of_errors = [] of String
      unless LIST_OF_LIMITS.includes?(@limits)
        list_of_errors << "server.http2.limits must be one of #{LIST_OF_LIMITS.join(", ")}, got #{@limits.inspect}"
      end
      if (streams = @max_concurrent_streams) && !streams.in?(1..1_000_000)
        list_of_errors << "server.http2.max_concurrent_streams must be between 1 and 1000000, got #{streams}"
      end
      if (window = @initial_window_size) && !window.in?(1_u32..LARGEST_BYTE_COUNT)
        list_of_errors << self.class.byte_count_error("initial_window_size", window.to_s, 1_u32)
      end
      if (window = @connection_window_size) && !window.in?(SMALLEST_CONNECTION_WINDOW_SIZE..LARGEST_BYTE_COUNT)
        list_of_errors << self.class.byte_count_error("connection_window_size", window.to_s, SMALLEST_CONNECTION_WINDOW_SIZE)
      end
      if (streams = @max_streams_per_connection) && streams < 1
        list_of_errors << "server.http2.max_streams_per_connection must be positive, got #{streams}"
      end
      if (bytes = @header_table_size) && !bytes.in?(0..65_536)
        list_of_errors << "server.http2.header_table_size must be between 0 and 65536, got #{bytes}"
      end
      if (bytes = @max_header_list_bytes) && !bytes.in?(1_u32..LARGEST_BYTE_COUNT)
        list_of_errors << self.class.byte_count_error("max_header_list_bytes", bytes.to_s, 1_u32)
      end

      {
        "preface_timeout_seconds" => @preface_timeout_seconds,
        "idle_timeout_seconds"    => @idle_timeout_seconds,
        "header_timeout_seconds"  => @header_timeout_seconds,
        "ping_timeout_seconds"    => @ping_timeout_seconds,
        "drain_timeout_seconds"   => @drain_timeout_seconds,
      }.each do |key, seconds|
        if seconds > 0
          if message = IntervalLimit.error_for("server.http2.#{key}", seconds)
            list_of_errors << message
          end
        else
          list_of_errors << "server.http2.#{key} must be positive, got #{seconds}"
        end
      end
      raise Amber::Exceptions::ConfigurationError.new(list_of_errors) unless list_of_errors.empty?
    end
  end
end
