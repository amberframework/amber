require "yaml"

module Amber::Configuration
  # Which pages may open a WebSocket to the application.
  #
  # A browser sends the cookies of the application with every WebSocket
  # handshake, whichever site's page opened it, and names that page's origin
  # in `Origin`. So the handshake is refused (403, before the upgrade) unless
  # its `Origin` is the application's own: the scheme, host and port the
  # browser used to reach it, compared with the request's `Host`. Pages
  # served from another origin are named here:
  #
  # ```yaml
  # websockets:
  #   allowed_origins:
  #     - "https://app.example"
  #     - "https://admin.example:8443"
  #   origin_required: true
  #   heartbeat_interval_seconds: 30
  #   max_channels_per_socket: 100
  #   max_subscribers_per_channel: 10000
  # ```
  #
  # Each entry is a whole origin as a browser writes it: lowercase scheme
  # and host, the port when it is not the scheme's default, nothing after
  # it. `"*"` allows every origin; use it only for sockets that trust no
  # cookie.
  #
  # A handshake with no `Origin` is accepted by default. Every browser sends
  # `Origin` on a WebSocket handshake (RFC 6455, section 4.1), so a handshake
  # without one comes from a program (a native application, another server,
  # a command-line tool) that holds no visitor's cookies for an attacker to
  # borrow; refusing it would protect nobody and turn those clients away.
  # An application whose only clients are browsers sets
  # `origin_required: true`.
  class WebSocketsConfig
    include YAML::Serializable
    include YAML::Serializable::Strict

    ANY_ORIGIN = "*"

    # Origins, besides the application's own, whose pages may open a
    # WebSocket.
    getter allowed_origins : Array(String) = [] of String

    # Whether a handshake that names no `Origin` is refused.
    property? origin_required : Bool = false

    # Seconds between heartbeats of a connection. At each one the server
    # pings the client and asks the session store whether the session the
    # connection was opened with still exists; a connection whose session
    # has ended is closed with code 1008. So this is also the longest a
    # connection outlives a session that ended in another server process.
    property heartbeat_interval_seconds : Int32 = 30

    HEARTBEAT_INTERVAL_SECONDS_RANGE = 1..30

    # The most channel topics (`"chat:lobby"`, `"chat:42"`) one socket may
    # be joined to at once. A join past it is refused with
    # `{"event":"join_refused","topic":"...","reason":"too_many_channels"}`;
    # the socket stays open and keeps the channels it has. The default is
    # docs/decisions/0011-websocket-join-limits-and-close-codes.md.
    property max_channels_per_socket : Int32 = 100

    MAX_CHANNELS_PER_SOCKET_RANGE = 1..10_000

    # The most sockets one channel topic may have joined at once, in this
    # server process. A join past it is refused with
    # `{"event":"join_refused","topic":"...","reason":"channel_full"}`;
    # the socket stays open and keeps the channels it has. The default is
    # docs/decisions/0011-websocket-join-limits-and-close-codes.md.
    property max_subscribers_per_channel : Int32 = 10_000

    MAX_SUBSCRIBERS_PER_CHANNEL_RANGE = 1..1_000_000

    def initialize
    end

    def allowed_origins=(allowed_origins : Array(String)) : Array(String)
      list_of_errors = self.class.list_of_errors_in(allowed_origins)
      raise Amber::Exceptions::ConfigurationError.new(list_of_errors) unless list_of_errors.empty?

      @allowed_origins = allowed_origins
    end

    # Raises `Amber::Exceptions::ConfigurationError` for an entry that no
    # browser's `Origin` could equal, or a number outside its range, so a
    # mistyped setting fails the boot.
    def validate! : Nil
      list_of_errors = self.class.list_of_errors_in(@allowed_origins)
      add_error_unless_within(list_of_errors, "heartbeat_interval_seconds", @heartbeat_interval_seconds, HEARTBEAT_INTERVAL_SECONDS_RANGE)
      add_error_unless_within(list_of_errors, "max_channels_per_socket", @max_channels_per_socket, MAX_CHANNELS_PER_SOCKET_RANGE)
      add_error_unless_within(list_of_errors, "max_subscribers_per_channel", @max_subscribers_per_channel, MAX_SUBSCRIBERS_PER_CHANNEL_RANGE)
      raise Amber::Exceptions::ConfigurationError.new(list_of_errors) unless list_of_errors.empty?
    end

    private def add_error_unless_within(list_of_errors : Array(String), setting : String, value : Int32, range : Range(Int32, Int32)) : Nil
      return if range.includes?(value)

      list_of_errors << "websockets.#{setting}: #{value} is outside #{range.begin} to #{range.end}"
    end

    # One allowed WebSocket origin scheme and the default port a browser omits
    # from `Origin` (RFC 6454 section 6.2). :nodoc:
    record OriginScheme, scheme : String, default_port : UInt16

    # Facts and decision rule for `websockets.allowed_origins` entries
    # (RFC 6454 section 6.2). Boot validation, assignment validation, and the
    # in-memory proof walk share this declaration. :nodoc:
    module OriginRule
      # Schemes accepted in `allowed_origins` with their RFC 6454 default ports.
      SCHEMES = {
        OriginScheme.new("https", 443_u16),
        OriginScheme.new("http", 80_u16),
      }

      # Trailing characters forbidden at the end of an authority.
      FORBIDDEN_TRAILING = {'.', ':'}

      # Characters forbidden anywhere in an authority (whitespace is also
      # refused).
      FORBIDDEN_CHARS = {'/', '?', '#', '@'}

      # Returns the default port for *scheme*, or nil when *scheme* is not an
      # allowed origin scheme.
      # collar: none, :nodoc: called by OriginRule.serialized_origin?; driven by websockets_config_spec.cr
      def self.default_port_for(scheme : String) : UInt16?
        SCHEMES.each do |entry|
          return entry.default_port if entry.scheme == scheme
        end
        nil
      end

      # Returns true when *origin* is accepted in `websockets.allowed_origins`:
      # either `ANY_ORIGIN` (`"*"`) or a lowercase `http`/`https` serialized
      # origin without its default port.
      # collar: none, :nodoc: called by WebSocketsConfig.list_of_errors_in; driven by websockets_config_spec.cr
      def self.allowed_entry?(origin : String) : Bool
        origin == ANY_ORIGIN || serialized_origin?(origin)
      end

      # Returns true when *origin* is a lowercase `http` or `https` serialized
      # origin without its scheme's default port (RFC 6454 section 6.2).
      # collar: none, :nodoc: called by OriginRule.allowed_entry?; driven by websockets_config_spec.cr
      def self.serialized_origin?(origin : String) : Bool
        scheme, separator, authority = origin.partition("://")
        return false unless separator == "://"
        default_port = default_port_for(scheme)
        return false unless default_port
        return false if authority.empty? || authority != authority.downcase
        return false if FORBIDDEN_TRAILING.any? { |char| authority.ends_with?(char) }
        # A browser leaves the scheme's default port out of `Origin` (RFC 6454
        # section 6.2), so an entry that names it would never match.
        return false if authority.ends_with?(":#{default_port}")

        authority.each_char.none? { |char| FORBIDDEN_CHARS.includes?(char) || char.whitespace? }
      end
    end

    # :nodoc:
    # collar: none, :nodoc: called by allowed_origins= and validate! via self.class; driven by websockets_config_spec.cr
    def self.list_of_errors_in(allowed_origins : Array(String)) : Array(String)
      list_of_errors = [] of String
      allowed_origins.each do |origin|
        next if OriginRule.allowed_entry?(origin)

        list_of_errors << "websockets.allowed_origins: #{origin.inspect} is not an origin; " \
                          "write it as a browser sends it, for example \"https://app.example\" " \
                          "(lowercase, scheme and host, a port only when it is not the default, no path)"
      end
      list_of_errors
    end
  end
end
