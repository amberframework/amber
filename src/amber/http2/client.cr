require "http/client"
require "http/web_socket/protocol"
require "socket"
require "uri"
require "mica/http2"
require "mica/deflate"
require "mica/brotli"
require "../exceptions/exceptions"
require "../server/ssl"
# The strict chunked reader of Crystal 1.22.3 for the compilers before it, so
# an HTTP/1.1 response body is held to the same framing as a request body.
require "../server/chunked_content_trailer"
require "../support/field_list"
require "./request_line_method"

module Amber::HTTP2
  # An HTTP client for one origin that speaks HTTP/2 when the server does,
  # shaped like stdlib `HTTP::Client` so an app can switch with few edits:
  # `exec`, `get`, `post` and the other verbs return a `Client::Response`
  # (an `HTTP::Client::Response` that also tells whether the request was
  # sent more than once, `#was_retried?`), and their block forms stream the
  # body through `response.body_io`.
  #
  # ```
  # client = Amber::HTTP2::Client.new("example.com", tls: true)
  # response = client.get("/status")
  # response.status_code # => 200
  # client.protocol      # => Amber::HTTP2::Client::Protocol::HTTP2
  # client.close
  # ```
  #
  # Protocol selection: over TLS (TLS 1.3 on Beryl, which needs
  # `require "amber/tls"`) the client offers ALPN `h2` and `http/1.1`. When
  # the server picks `h2` the client speaks HTTP/2; otherwise it carries on
  # with HTTP/1.1 on the same connection, and the responses look the same.
  # In plaintext it speaks HTTP/1.1, or HTTP/2 with prior knowledge (h2c)
  # when created with `h2c: true`. `#protocol` tells which one is in use.
  #
  # Over HTTP/2 one connection carries every request: many fibers may call
  # `exec` at once, each request on its own stream, and a request waits for
  # a free stream while the server's SETTINGS_MAX_CONCURRENT_STREAMS are in
  # use. Request bodies follow the server's flow-control windows; response
  # bytes are credited back to the server as the caller reads them. Over
  # HTTP/1.1 each request has a connection to itself while it runs, and
  # finished connections are kept for the next requests.
  #
  # Retries are lossless: a request the server refused unprocessed (above a
  # GOAWAY's last stream id, or answered with REFUSED_STREAM) is sent again,
  # whatever its method (RFC 9113 section 8.7), up to `max_retries` times,
  # on a new connection when the old one is going away. A request is sent
  # again only before its response has begun: once the caller's block has
  # the response, the block runs once, and a connection lost under it
  # raises `ConnectionLostError` from the body. A request whose body is a
  # `String`, `Bytes` or an `IO::Memory` can be sent again; one streamed
  # from another `IO` cannot.
  #
  # When the caller has not set `Accept-Encoding`, the client asks for
  # `gzip, deflate, br` and decodes the response with Mica's decoders under
  # the decode limits (`HTTP_CLIENT_RESPONSE` by default), unless
  # `decompress` is false.
  #
  # Settings are constructor options and properties. Set the properties
  # before the first request: each request reads them once, when it
  # starts, and a connection takes the ones in force when it opens.
  class Client
    # :nodoc:
    alias H2 = ::Mica::HTTP2
    # :nodoc:
    alias HPACK = ::Mica::HPACK
    # :nodoc:
    alias ErrorCode = ::Mica::HTTP2::ErrorCode
    # :nodoc:
    alias MicaError = ::Mica::Error
    # :nodoc:
    alias Gzip = ::Mica::Gzip
    # :nodoc:
    alias Zlib = ::Mica::Zlib
    # :nodoc:
    alias Brotli = ::Mica::Brotli
    # :nodoc:
    alias DeflateLimits = ::Mica::Deflate::DecodeLimits
    # :nodoc:
    alias BrotliLimits = ::Mica::Brotli::DecodeLimits

    # The ALPN protocols offered over TLS, in order of preference.
    LIST_OF_ALPN_PROTOCOLS = ["h2", "http/1.1"]

    # The `Accept-Encoding` sent when the caller sets none and `decompress`
    # is true.
    ACCEPT_ENCODING = "gzip, deflate, br"

    # Request header fields HTTP/2 leaves out: the connection-specific ones
    # (RFC 9113 section 8.2.2) and `host`, which `:authority` carries.
    LIST_OF_DROPPED_FIELD_NAMES = {"connection", "keep-alive", "proxy-connection", "transfer-encoding", "upgrade", "host"}

    # The methods whose request carries `content-length: 0` when it has no
    # body, as stdlib `HTTP::Client` sends them.
    LIST_OF_BODY_METHODS = {"POST", "PUT", "PATCH"}

    # Bytes of a streamed request body sent at once.
    REQUEST_BODY_CHUNK_BYTESIZE = 16_384

    # How long opening a connection (the TCP connect, then the TLS
    # handshake within Beryl's own handshake deadline) may take.
    DEFAULT_CONNECT_TIMEOUT = 10.seconds
    # How long each wait of a request may take: for a free stream, for a
    # flow-control window, for the response's header block, for each read
    # of its body (the last two unless `response_head_timeout` or
    # `body_read_timeout` is set).
    DEFAULT_READ_TIMEOUT = 60.seconds
    # The largest value of every timeout of the client. It keeps each wait
    # within a signed millisecond count and leaves room to add it to the
    # monotonic clock when opening a transport or stream.
    MAX_READ_TIMEOUT = TimeLimits::LARGEST
    # How long an HTTP/2 connection with no open request stays open (Go's
    # `net/http` keeps idle connections as long).
    DEFAULT_IDLE_TIMEOUT = 90.seconds
    # How long the server may stay silent while requests are open before a
    # PING checks it, and how long its acknowledgment may take (plan section
    # 2.2: a dead peer is found within a bounded time).
    DEFAULT_PING_TIMEOUT = 20.seconds
    # How many times a refused request is sent again.
    DEFAULT_MAX_RETRIES = 3
    # How many HTTP/1.1 connections, busy and idle, a client keeps at once.
    DEFAULT_MAX_HTTP1_CONNECTIONS = 32
    # How long an idle HTTP/1.1 connection is kept for a later request.
    DEFAULT_HTTP1_IDLE_TIMEOUT = 30.seconds

    # The client's time limits, their valid range, and the idle-close
    # decision of an HTTP/2 connection. Both the running client and its
    # in-memory proof use this declaration.
    module TimeLimits
      # The smallest value any client timeout accepts: one nanosecond.
      SMALLEST = 1.nanosecond
      # The largest value any client timeout accepts, in milliseconds.
      LARGEST_MILLISECONDS = Int32::MAX.to_u32
      # The largest value any client timeout accepts: 2,147,483,647 milliseconds.
      LARGEST = Int32::MAX.milliseconds
      # The shortest pause the watchdog takes between two idle checks.
      SHORTEST_WATCHDOG_PAUSE = 50.milliseconds

      # Every timeout setting of `Amber::HTTP2::Client`.
      enum Setting : UInt8
        ConnectTimeout
        ReadTimeout
        ResponseHeadTimeout
        BodyReadTimeout
        RequestTimeout
        IdleTimeout
        PingTimeout
        Http1IdleTimeout

        # Returns the rule entry of this setting from `SETTINGS`.
        def rule : SettingRule
          SETTINGS[value]
        end

        # Returns the public method name of this setting.
        def label : String
          rule.label
        end

        # Returns true when this setting accepts nil.
        def allows_nil? : Bool
          rule.allows_nil?
        end

        # Returns true when `Client.new` accepts this setting as a named option.
        def in_constructor? : Bool
          rule.in_constructor?
        end

        # Returns the default timeout of this setting, or nil when unset by default.
        def default : Time::Span?
          rule.default
        end
      end

      # One timeout setting's facts: setting enum, public name, default,
      # whether nil is accepted, and whether `Client.new` accepts it.
      record SettingRule,
        setting : Setting,
        label : String,
        default : Time::Span?,
        allows_nil : Bool,
        in_constructor : Bool do
        # Returns true when this setting accepts nil.
        def allows_nil? : Bool
          @allows_nil
        end

        # Returns true when `Client.new` accepts this setting as a named option.
        def in_constructor? : Bool
          @in_constructor
        end
      end

      # Every timeout setting of the client, in `Setting` order.
      SETTINGS = {
        SettingRule.new(Setting::ConnectTimeout, "connect_timeout", DEFAULT_CONNECT_TIMEOUT, false, true),
        SettingRule.new(Setting::ReadTimeout, "read_timeout", DEFAULT_READ_TIMEOUT, false, true),
        SettingRule.new(Setting::ResponseHeadTimeout, "response_head_timeout", nil, true, true),
        SettingRule.new(Setting::BodyReadTimeout, "body_read_timeout", nil, true, true),
        SettingRule.new(Setting::RequestTimeout, "request_timeout", nil, true, true),
        SettingRule.new(Setting::IdleTimeout, "idle_timeout", DEFAULT_IDLE_TIMEOUT, false, true),
        SettingRule.new(Setting::PingTimeout, "ping_timeout", DEFAULT_PING_TIMEOUT, false, true),
        SettingRule.new(Setting::Http1IdleTimeout, "http1_idle_timeout", DEFAULT_HTTP1_IDLE_TIMEOUT, false, false),
      }

      # Returns *value* when it lies in `SMALLEST..LARGEST`, and raises
      # `ArgumentError` naming *setting* otherwise.
      def self.check(setting : Setting, value : Time::Span) : Time::Span
        label = setting.label
        raise ArgumentError.new("#{label} must be positive") if value < SMALLEST
        raise ArgumentError.new("#{label} must be at most #{LARGEST_MILLISECONDS} milliseconds") if value > LARGEST
        value
      end

      # Returns *value* when it is nil for an optional *setting* or lies in
      # `SMALLEST..LARGEST`, and raises `ArgumentError` naming *setting* otherwise.
      def self.check_optional(setting : Setting, value : Time::Span?) : Time::Span?
        if value
          check(setting, value)
        elsif setting.allows_nil?
          nil
        else
          raise ArgumentError.new("#{setting.label} must be positive")
        end
      end

      # What the idle-close decision asks an HTTP/2 connection to do.
      enum IdleAction : UInt8
        # The connection is already closing or closed; the watchdog stops.
        Stop
        # Requests are open; the idle deadline does not apply.
        WaitForRequests
        # Idle and before `idle_timeout`; sleep for `pause` before checking again.
        WaitIdle
        # Idle at or past `idle_timeout`; send GOAWAY NO_ERROR and close.
        CloseIdle
      end

      # Outcome of checking an idle HTTP/2 connection at one point in time.
      record IdleDecision, action : IdleAction, pause : Time::Span?

      # Next state and watchdog-wake signal produced by one connection move.
      record IdleMoveResult, watch : IdleWatch, should_wake_watchdog : Bool do
        # Returns true when the watchdog fiber must be woken after this move.
        def should_wake_watchdog? : Bool
          @should_wake_watchdog
        end
      end

      # The idle state of one HTTP/2 connection, with time given as a
      # monotonic `Time::Span` elapsed since the connection opened.
      struct IdleWatch
        # The idle timeout that bounds how long this connection stays open with
        # no open requests.
        getter idle_timeout : Time::Span
        # How many streams are currently open on the connection.
        getter open_stream_count : UInt32
        # Elapsed time when the last stream opened or ended (zero at connect).
        getter last_active_at : Time::Span
        # Whether the connection is closing or closed.
        getter? closed : Bool

        # Creates an idle watch for *idle_timeout*. Raises `ArgumentError` when
        # *idle_timeout* is outside `SMALLEST..LARGEST`.
        def initialize(idle_timeout : Time::Span, @open_stream_count : UInt32 = 0_u32,
                       @last_active_at : Time::Span = Time::Span.zero, @closed : Bool = false)
          @idle_timeout = TimeLimits.check(Setting::IdleTimeout, idle_timeout)
        end

        # Records that a request opened a stream at elapsed time *now*.
        # Wakes the watchdog only on the idle-to-active transition so it
        # switches from the idle deadline to the PING deadline.
        def request_starts(now : Time::Span) : IdleMoveResult
          return IdleMoveResult.new(self, false) if @closed
          was_idle = @open_stream_count == 0_u32
          next_watch = IdleWatch.new(@idle_timeout, @open_stream_count + 1_u32, now, false)
          IdleMoveResult.new(next_watch, was_idle)
        end

        # Records that a request released its stream at elapsed time *now*.
        # Wakes the watchdog only when the last open request leaves an open
        # connection, so the idle deadline takes over from the PING deadline.
        def request_ends(now : Time::Span) : IdleMoveResult
          return IdleMoveResult.new(self, false) if @open_stream_count == 0_u32
          next_count = @open_stream_count - 1_u32
          next_watch = IdleWatch.new(@idle_timeout, next_count, now, @closed)
          IdleMoveResult.new(next_watch, !@closed && next_count == 0_u32)
        end

        # Records that the connection started closing or ended.
        # Wakes the watchdog when the connection transitions from open to closed.
        def connection_closes : IdleMoveResult
          return IdleMoveResult.new(self, false) if @closed
          IdleMoveResult.new(IdleWatch.new(@idle_timeout, @open_stream_count, @last_active_at, true), true)
        end

        # Decides what the watchdog does for the idle rule at elapsed time *now*.
        def decide_at(now : Time::Span) : IdleDecision
          return IdleDecision.new(IdleAction::Stop, nil) if @closed
          return IdleDecision.new(IdleAction::WaitForRequests, nil) if @open_stream_count > 0_u32
          left = @idle_timeout - (now - @last_active_at)
          if left <= Time::Span.zero
            return IdleDecision.new(IdleAction::CloseIdle, nil)
          end
          IdleDecision.new(IdleAction::WaitIdle, Math.max(left, SHORTEST_WATCHDOG_PAUSE))
        end

        # Checks the idle rule at elapsed time *now* and returns the updated
        # watch (closed when `CloseIdle`) together with the decision.
        def check_at(now : Time::Span) : Tuple(IdleWatch, IdleDecision)
          decision = decide_at(now)
          if decision.action.close_idle?
            {IdleWatch.new(@idle_timeout, @open_stream_count, @last_active_at, true), decision}
          else
            {self, decision}
          end
        end
      end
    end

    # :nodoc:
    # A signal no one sends on or closes: what a request without an
    # `abandon:` signal waits on in its place.
    NEVER_SIGNALED = Channel(Nil).new

    # The largest body the non-block forms read into memory: 64 MiB, the
    # output bound of Mica's `HTTP_CLIENT_RESPONSE` decode limits.
    DEFAULT_MAX_RESPONSE_BODY_BYTESIZE = 67_108_864_i64

    getter host : String
    getter port : Int32
    # Whether the client speaks TLS.
    getter? uses_tls : Bool
    # Whether a plaintext client speaks HTTP/2 with prior knowledge (h2c).
    getter? uses_h2c : Bool
    # The limits of each HTTP/2 connection (SETTINGS, HPACK, abuse
    # counters); the `CLIENT` preset by default.
    getter limits : H2::ConnectionLimits
    # The limits gzip and deflate responses are decoded under.
    getter deflate_decode_limits : DeflateLimits
    # The limits Brotli responses are decoded under.
    getter brotli_decode_limits : BrotliLimits
    # How long opening a connection (TCP and TLS) may take. A request with a
    # `request_timeout` stops waiting for the connection when that runs out
    # first. A connect that no request waits for any more ends at once in
    # nearly every case, and within this time in all of them. Set before the
    # first request.
    getter connect_timeout : Time::Span = DEFAULT_CONNECT_TIMEOUT

    # Sets how long opening a connection may take. Set it before the first
    # request. Valid values are one nanosecond through 2,147,483,647
    # milliseconds; any other raises `ArgumentError`.
    def connect_timeout=(value : Time::Span) : Nil
      @connect_timeout = TimeLimits.check(TimeLimits::Setting::ConnectTimeout, value)
    end

    # How long each wait of a request may take: for a free stream or
    # flow-control window, for the response's header block, for each read
    # of its body. `response_head_timeout` and `body_read_timeout`, when
    # set, take the place of this bound for the head and for the body. Set
    # before the first request.
    getter read_timeout : Time::Span = DEFAULT_READ_TIMEOUT

    # Sets the timeout for each read before the first request. Valid values
    # range from one nanosecond through 2,147,483,647 milliseconds.
    def read_timeout=(value : Time::Span) : Nil
      @read_timeout = TimeLimits.check(TimeLimits::Setting::ReadTimeout, value)
    end

    # How long the wait for a response's head may take, counted from when
    # the request was sent, for the whole head: the HTTP/2 header block, or
    # the HTTP/1.1 status line and header fields however many reads they
    # take, so a head that arrives a byte at a time still times out at this
    # bound. Nil (the default) uses `read_timeout`. A proxy
    # sets it to bound how long an upstream may think before it answers.
    # Set before the first request.
    getter response_head_timeout : Time::Span? = nil

    # Sets how long the wait for a response's head may take. Set it before
    # the first request. Valid values are nil and one nanosecond through
    # 2,147,483,647 milliseconds; any other raises `ArgumentError`.
    def response_head_timeout=(value : Time::Span?) : Nil
      @response_head_timeout = TimeLimits.check_optional(TimeLimits::Setting::ResponseHeadTimeout, value)
    end

    # How long each read of a response's body may wait for bytes. Nil (the
    # default) uses `read_timeout`. A proxy sets it to bound how long a
    # streaming upstream may fall silent mid-body. Set before the first
    # request.
    getter body_read_timeout : Time::Span? = nil

    # Sets how long each read of a body may wait. Set it before the first
    # request. Valid values are nil and one nanosecond through 2,147,483,647
    # milliseconds; any other raises `ArgumentError`.
    def body_read_timeout=(value : Time::Span?) : Nil
      @body_read_timeout = TimeLimits.check_optional(TimeLimits::Setting::BodyReadTimeout, value)
    end

    # How long a whole request may take, from its start through the last
    # read of its body, the wait for its connection to open included; nil
    # (the default) bounds only each wait, by `read_timeout`. A request that
    # runs out while the connection opens raises `TimeoutError`; other
    # requests that wait for the same connection still get it. Set before
    # the first request.
    getter request_timeout : Time::Span? = nil

    # Sets how long a whole request may take. Set it before the first
    # request. Valid values are nil and one nanosecond through 2,147,483,647
    # milliseconds; any other raises `ArgumentError`.
    def request_timeout=(value : Time::Span?) : Nil
      @request_timeout = TimeLimits.check_optional(TimeLimits::Setting::RequestTimeout, value)
    end

    # How long an HTTP/2 connection with no open request stays open. Set
    # before the first request.
    getter idle_timeout : Time::Span = DEFAULT_IDLE_TIMEOUT

    # Sets how long an idle HTTP/2 connection stays open. Set it before the
    # first request. Valid values are one nanosecond through 2,147,483,647
    # milliseconds; any other raises `ArgumentError`.
    def idle_timeout=(value : Time::Span) : Nil
      @idle_timeout = TimeLimits.check(TimeLimits::Setting::IdleTimeout, value)
    end

    # How long a server may stay silent while requests are open before a
    # PING checks it, and how long the PING's acknowledgment may take
    # before the open requests fail with `TimeoutError`. Set before the
    # first request.
    getter ping_timeout : Time::Span = DEFAULT_PING_TIMEOUT

    # Sets how long a server may stay silent. Set it before the first
    # request. Valid values are one nanosecond through 2,147,483,647
    # milliseconds; any other raises `ArgumentError`.
    def ping_timeout=(value : Time::Span) : Nil
      @ping_timeout = TimeLimits.check(TimeLimits::Setting::PingTimeout, value)
    end

    # How many times a refused request is sent again before
    # `StreamRefusedError` is raised. Set before the first request.
    def max_retries : UInt32
      @max_retries
    end

    @max_retries = 0_u32

    # Sets the retry count. The signed API accepts zero and rejects
    # negative input before changing the stored limit.
    def max_retries=(value : Int32) : Nil
      raise ArgumentError.new("max_retries must be nonnegative") if value < 0
      @max_retries = value.to_u32
    end

    # The largest response body, after decoding, that `exec` and the verbs
    # without a block read into memory; a larger one raises
    # `ResponseTooLargeError`. Set before the first request.
    def max_response_body_bytesize : UInt64
      @max_response_body_bytesize
    end

    @max_response_body_bytesize = 0_u64

    # Sets the response body limit in bytes. The signed API accepts zero and rejects
    # negative input before changing the stored limit.
    def max_response_body_bytesize=(value : Int64) : Nil
      raise ArgumentError.new("max_response_body_bytesize must be nonnegative") if value < 0
      @max_response_body_bytesize = value.to_u64
    end

    # How many HTTP/1.1 connections, busy and idle, the client keeps at
    # once. A request that finds them all busy waits for one, as long as its
    # clock allows (`read_timeout`, and `request_timeout` when set). Set
    # before the first request.
    property max_http1_connections : Int32
    # Whether the client asks for coded responses and decodes them (when the
    # caller sets no `Accept-Encoding`). Set before the first request.
    property? decompress : Bool = true
    # How long an idle HTTP/1.1 connection is kept for a later request: one
    # idle longer is closed instead of used. Keep it under the server's own
    # keep-alive timeout, so the client lets a connection go before the
    # server does. Set before the first request.
    getter http1_idle_timeout : Time::Span = DEFAULT_HTTP1_IDLE_TIMEOUT

    # Sets how long an idle HTTP/1.1 connection is kept. Set it before the
    # first request. Valid values are one nanosecond through 2,147,483,647
    # milliseconds; any other raises `ArgumentError`.
    def http1_idle_timeout=(value : Time::Span) : Nil
      @http1_idle_timeout = TimeLimits.check(TimeLimits::Setting::Http1IdleTimeout, value)
    end

    # Whether a request with a body may be sent again after a reused
    # HTTP/1.1 connection failed before any response byte, when its body is
    # an `IO::Memory` or a `File` the client can rewind. Which requests
    # qualify is `HTTP1Session#send_request`'s rule; a request without a
    # body follows it whatever this says. Set before the first request.
    property? should_replay_rewindable_bodies_after_stale_reuse : Bool = false
    # Whether a request without a `User-Agent` gets `User-Agent: Crystal`,
    # as stdlib `HTTP::Client` sends. A proxy sets it to false, so the
    # upstream sees the visitor's own field or none. Set before the first
    # request.
    property? should_add_a_default_user_agent : Bool = true

    @connection_lock = Mutex.new
    @connection : Connection? = nil
    @list_of_idle_sessions = [] of HTTP1Session
    @list_of_busy_sessions = Set(HTTP1Session).new
    # HTTP/1.1 connections being opened; they count toward
    # `max_http1_connections`.
    @http1_dial_count = 0
    # Requests waiting for an HTTP/1.1 connection to free up.
    @list_of_http1_waiters = Deque(Channel(HTTP1Session?)).new
    @pending_dial : PendingDial? = nil
    @protocol : Protocol? = nil
    # Counts `close` calls; connections opened before the latest one are
    # not kept.
    @generation = 0

    # Creates a client for *host* on *port* (443 with *tls*, 80 without).
    # A plaintext client speaks HTTP/1.1, or HTTP/2 with prior knowledge
    # when *h2c* is true. With *tls* true, the server's certificate is
    # checked against the Mozilla roots; pass a
    # `Beryl::TLS::Context::Client` as *tls* instead to choose the trust
    # store (both need `require "amber/tls"`). Raises `ArgumentError` for a
    # timeout outside one nanosecond through 2,147,483,647 milliseconds.
    def initialize(@host : String, port : Int32? = nil, tls : Bool = false, *, h2c : Bool = false,
                   @limits : H2::ConnectionLimits = H2::ConnectionLimits::CLIENT,
                   connect_timeout : Time::Span = DEFAULT_CONNECT_TIMEOUT, read_timeout : Time::Span = DEFAULT_READ_TIMEOUT,
                   request_timeout : Time::Span? = nil,
                   response_head_timeout : Time::Span? = nil, body_read_timeout : Time::Span? = nil,
                   idle_timeout : Time::Span = DEFAULT_IDLE_TIMEOUT, ping_timeout : Time::Span = DEFAULT_PING_TIMEOUT,
                   max_retries : Int32 = DEFAULT_MAX_RETRIES,
                   max_response_body_bytesize : Int64 = DEFAULT_MAX_RESPONSE_BODY_BYTESIZE,
                   @max_http1_connections : Int32 = DEFAULT_MAX_HTTP1_CONNECTIONS,
                   @deflate_decode_limits : DeflateLimits = DeflateLimits::HTTP_CLIENT_RESPONSE,
                   @brotli_decode_limits : BrotliLimits = BrotliLimits::HTTP_CLIENT_RESPONSE)
      @uses_tls = tls
      @uses_h2c = h2c
      @port = port || (tls ? 443 : 80)
      self.connect_timeout = connect_timeout
      self.read_timeout = read_timeout
      self.request_timeout = request_timeout
      self.response_head_timeout = response_head_timeout
      self.body_read_timeout = body_read_timeout
      self.idle_timeout = idle_timeout
      self.ping_timeout = ping_timeout
      self.max_retries = max_retries
      self.max_response_body_bytesize = max_response_body_bytesize
    end

    # Creates a client for the origin of *uri*: TLS for `https`, plaintext
    # for `http`. *options* are the named options of `new`.
    def self.new(uri : URI, **options) : self
      host = uri.host.presence
      raise ArgumentError.new("The URI #{uri} has no host") unless host
      new(host, uri.port, uri.scheme == "https", **options)
    end

    # Returns the protocol of the last connection opened, or nil before the
    # first request opens one.
    def protocol : Protocol?
      @connection_lock.synchronize { @protocol }
    end

    # Sends *request* and returns the response, its body read into
    # `HTTP::Client::Response#body`. A body larger than
    # `max_response_body_bytesize` raises `ResponseTooLargeError`.
    #
    # *abandon*, when given, lets the caller give the request up from
    # another fiber by closing it. Whatever the request waits on then ends
    # at once (a connection being opened, a free HTTP/1.1 connection, the
    # server's answer, the next piece of the body), its connection is closed
    # and never kept for another request, its place under
    # `max_http1_connections` is given back, an HTTP/2 stream is reset with
    # CANCEL, and `exec` raises `AbandonedError`. A connection being opened
    # that other requests wait for too goes on for them. A proxy passes a
    # signal that fires when its visitor has gone
    # (`Amber::Server::PeerPresence#watch`, which closes it). A signal after
    # the request finished changes nothing.
    #
    # Close the channel, which never waits, or send on it once only when it
    # is buffered (`Channel(Nil).new(1)`): once the request has finished
    # nothing receives from the channel any more, so a send on an
    # unbuffered one would block its sender forever.
    #
    # ```
    # abandon = Channel(Nil).new
    # spawn { visitor_left.receive; abandon.close }
    # client.exec(request, abandon: abandon)
    # ```
    def exec(request : ::HTTP::Request, *, abandon : Channel(Nil)? = nil) : Response
      settings = take_settings
      exec_with(request, settings, abandon) do |response|
        body_io = response.body_io?
        body = body_io ? read_whole_body(body_io, settings.max_response_body_bytesize) : nil
        Response.new(response.status, body, response.headers, response.status_message, response.version,
          was_retried: response.was_retried?)
      end
    end

    # Sends *request* and yields the response (a `Response`), whose body
    # streams through `HTTP::Client::Response#body_io`; returns the block's
    # value. The block runs once. The body is closed when the block
    # returns. *abandon* gives the request up as in the form without a
    # block, the block's reads of the body included.
    def exec(request : ::HTTP::Request, *, abandon : Channel(Nil)? = nil, &)
      exec_with(request, take_settings, abandon) { |response| yield response }
    end

    # Sends a request with *method*, *path*, *headers* and *body*.
    def exec(method : String, path : String, headers : ::HTTP::Headers? = nil, body : ::HTTP::Client::BodyType = nil) : Response
      exec(::HTTP::Request.new(method, path, headers, body))
    end

    # Sends a request with *method*, *path*, *headers* and *body*, and
    # yields the response with its body streaming.
    def exec(method : String, path : String, headers : ::HTTP::Headers? = nil, body : ::HTTP::Client::BodyType = nil, &)
      exec(::HTTP::Request.new(method, path, headers, body)) { |response| yield response }
    end

    {% for method in %w(get post put head delete patch options) %}
      # Sends a {{ method.upcase.id }} request for *path*.
      def {{ method.id }}(path : String, headers : ::HTTP::Headers? = nil, body : ::HTTP::Client::BodyType = nil) : Response
        exec({{ method.upcase }}, path, headers, body)
      end

      # Sends a {{ method.upcase.id }} request for *path* and yields the
      # response with its body streaming.
      def {{ method.id }}(path : String, headers : ::HTTP::Headers? = nil, body : ::HTTP::Client::BodyType = nil, &)
        exec({{ method.upcase }}, path, headers, body) { |response| yield response }
      end
    {% end %}

    # Closes every connection. Open requests fail with
    # `ConnectionLostError`, a connection still being opened is closed once
    # it opens, and a later request opens a new connection. Waits for
    # neither.
    def close : Nil
      list_of_idle_sessions = [] of HTTP1Session
      list_of_busy_sessions = [] of HTTP1Session
      connection = nil
      @connection_lock.synchronize do
        @generation += 1
        connection = @connection
        @connection = nil
        @pending_dial = nil
        list_of_idle_sessions.concat(@list_of_idle_sessions)
        list_of_busy_sessions.concat(@list_of_busy_sessions)
        @list_of_idle_sessions.clear
        @list_of_busy_sessions.clear
        grant_free_http1_places
      end
      connection.try &.close
      list_of_idle_sessions.each(&.close)
      # A busy session belongs to a request that may be blocked on it: it
      # is shut down, which wakes that request, and the request closes it.
      list_of_busy_sessions.each(&.shut_down)
    end

    # Adds *list_of_fields* to *headers*, leaving out pseudo-header fields.
    #
    # :nodoc:
    def self.add_fields(headers : ::HTTP::Headers, list_of_fields : Array(HPACK::Header)) : Nil
      list_of_fields.each do |field|
        headers.add(field.name, field.value) unless field.name.starts_with?(':')
      end
    end

    # Shuts the reading side of *tcp_socket* down without closing it, so a
    # fiber blocked reading it, or a TLS socket over it, wakes at once with
    # the end of input; closing alone leaves such a read waiting. The
    # writing side stays open for a TLS close_notify.
    #
    # :nodoc:
    def self.shut_down_reading(tcp_socket : TCPSocket) : Nil
      tcp_socket.close_read unless tcp_socket.closed?
    rescue error : Socket::Error
      Log.debug { "HTTP/2 client shutdown: #{error.message}" }
    end

    # Shuts the writing side of *tcp_socket* down without closing it, so a
    # fiber blocked writing it wakes at once with an error.
    #
    # :nodoc:
    def self.shut_down_writing(tcp_socket : TCPSocket) : Nil
      tcp_socket.close_write unless tcp_socket.closed?
    rescue error : Socket::Error
      Log.debug { "HTTP/2 client shutdown: #{error.message}" }
    end

    # Opens a WebSocket on *path* as one stream of the client's HTTP/2
    # connection (RFC 8441 extended CONNECT: `:protocol websocket`,
    # `sec-websocket-version: 13`) and returns it once the server has
    # answered 2xx. *headers* join the request (`Origin`, `Cookie`, or
    # `Sec-WebSocket-Protocol` to offer subprotocols); `Host` becomes
    # `:authority`.
    #
    # Opening waits for the server's SETTINGS, and raises
    # `ExtendedConnectUnavailableError` when the connection is HTTP/1.1 or
    # the server does not offer extended CONNECT, and
    # `WebSocketRefusedError` when it answers with another status. A stream
    # the server refused unprocessed is opened again, up to `max_retries`
    # times, as a request is.
    #
    # ```
    # client = Amber::HTTP2::Client.new("127.0.0.1", 3000, h2c: true)
    # session = client.open_websocket("/socket")
    # session.send("hello")
    # session.receive # => "hello" from an echo socket
    # session.close
    # ```
    # The WebSocket message limit uses max_response_body_bytesize, which
    # refuses a negative value when it is assigned.
    def open_websocket(path : String, headers : ::HTTP::Headers? = nil) : WebSocketSession
      settings = take_settings
      clock = RequestClock.new(settings.read_timeout, settings.request_timeout)
      attempt = 0_u32
      loop do
        begin
          transport = take_transport(settings, clock)
          unless transport.is_a?(Connection)
            release_session(transport, settings.http1_idle_timeout)
            raise ExtendedConnectUnavailableError.new("#{@host}:#{@port} speaks HTTP/1.1 to this client; a WebSocket over HTTP/2 needs h2 (TLS ALPN, or h2c: true)")
          end
          return open_websocket_on(transport, path, headers, settings, clock)
        rescue error : StreamRefusedError | UnusableConnectionError
          attempt = next_retry(attempt, settings.max_retries) || raise error
          Log.debug { "HTTP/2 client opens the WebSocket #{path} again (#{attempt}): #{error.message}" }
        end
      end
    end

    # Only an unprocessed request may consume another retry. Check the
    # snapshot before incrementing, including at the largest legal limit.
    private def next_retry(attempt : UInt32, limit : UInt32) : UInt32?
      return if attempt >= limit
      attempt + 1_u32
    end

    # Reads the client's settings for one request, under the connection
    # lock.
    private def take_settings : SettingsSnapshot
      @connection_lock.synchronize do
        SettingsSnapshot.new(limits: @limits, connect_timeout: @connect_timeout, read_timeout: @read_timeout,
          request_timeout: @request_timeout, response_head_timeout: @response_head_timeout,
          body_read_timeout: @body_read_timeout, idle_timeout: @idle_timeout, ping_timeout: @ping_timeout,
          max_retries: max_retries, decompresses: @decompress, max_response_body_bytesize: max_response_body_bytesize,
          deflate_decode_limits: @deflate_decode_limits, brotli_decode_limits: @brotli_decode_limits,
          max_http1_connections: @max_http1_connections, http1_idle_timeout: @http1_idle_timeout,
          replays_rewindable_bodies: @should_replay_rewindable_bodies_after_stale_reuse,
          adds_a_default_user_agent: @should_add_a_default_user_agent)
      end
    end

    # Sends *request* (again, while it is refused unprocessed), then yields
    # the response once and cleans up after the block. Once *abandon* has
    # fired, whatever ended the request is raised as `AbandonedError`.
    private def exec_with(request : ::HTTP::Request, settings : SettingsSnapshot, abandon : Channel(Nil)?, &)
      abandonment = abandon ? RequestAbandonment.new(abandon) : nil
      begin
        clock = RequestClock.new(settings.read_timeout, settings.request_timeout,
          response_head_timeout: settings.response_head_timeout, body_read_timeout: settings.body_read_timeout)
        decodes_response = prepare(request, settings)
        exchange = send_until_answered(request, settings, clock, abandonment)
        if exchange.is_a?(HTTP2Exchange)
          deliver_http2(exchange, request, settings, clock, decodes_response, abandonment) { |response| yield response }
        else
          deliver_http1(exchange, settings, clock, decodes_response, abandonment) { |response| yield response }
        end
      rescue error
        has_abandon_signal_fired = !abandonment.nil? && abandonment.abandoned?
        raise error unless Stream::BodyReadRule.abandoned_outcome?(has_abandon_signal_fired, carries_tunnel: false) && !error.is_a?(AbandonedError)
        raise AbandonedError.new("#{request.request_line_method} #{request.resource} was abandoned by its caller", cause: error)
      ensure
        abandonment.try &.finish
      end
    end

    # Sends *request* until its response's head arrives, and returns the
    # exchange. A request refused unprocessed, or one whose connection
    # turned out unusable before it was sent, goes again, up to
    # `max_retries` times; nothing after the response's head is retried.
    # Over HTTP/1.1 the retry goes on a newly opened connection, never on
    # another idle one. The exchange records whether the request went out
    # more than once.
    private def send_until_answered(request : ::HTTP::Request, settings : SettingsSnapshot, clock : RequestClock,
                                    abandonment : RequestAbandonment?) : HTTP2Exchange | HTTP1Exchange
      body = request.body
      body_start = body.is_a?(IO::Memory) || body.is_a?(File) ? body.pos : 0
      body_bytes = replayable_body_bytes(request)
      can_send_body_again = body.nil? || (settings.replays_rewindable_bodies? && (body.is_a?(IO::Memory) || body.is_a?(File)))
      attempt = 0_u32
      requires_new_connection = false
      loop do
        begin
          transport = take_transport(settings, clock, requires_new_connection: requires_new_connection, abandonment: abandonment)
          if transport.is_a?(Connection)
            return send_on_http2(transport, request, body_bytes, clock, abandonment, was_retried: attempt > 0)
          else
            body.pos = body_start if body.is_a?(IO::Memory) || body.is_a?(File)
            return send_on_http1(transport, request, settings, clock, can_send_body_again, abandonment, was_retried: attempt > 0)
          end
        rescue error : StreamRefusedError | UnusableConnectionError
          # An abandoned request is never sent again.
          raise error if abandonment && abandonment.abandoned?
          attempt = next_retry(attempt, settings.max_retries) || raise error
          raise error if error.is_a?(StreamRefusedError) && body && body_bytes.nil?
          requires_new_connection = error.is_a?(UnusableConnectionError)
          Log.debug { "HTTP/2 client sends #{request.request_line_method} #{request.resource} again (#{attempt}): #{error.message}" }
        end
      end
    end

    # Sets stdlib's default fields on *request* and, when the caller set no
    # `Accept-Encoding` and `decompress` is on, asks for coded responses.
    # Returns whether the response is decoded.
    private def prepare(request : ::HTTP::Request, settings : SettingsSnapshot) : Bool
      headers = request.headers
      headers["User-Agent"] ||= "Crystal" if settings.adds_a_default_user_agent?
      decodes_response = settings.decompresses? && !headers.has_key?("Accept-Encoding")
      headers["Accept-Encoding"] = ACCEPT_ENCODING if decodes_response
      decodes_response
    end

    # Returns the request body as bytes that can be sent again, or nil when
    # there is no body or it streams from an `IO` other than `IO::Memory`.
    private def replayable_body_bytes(request : ::HTTP::Request) : Bytes?
      body = request.body
      return nil unless body.is_a?(IO::Memory)
      body.to_slice[body.pos..]
    end

    # Reads *body_io* to its end, up to *max_bytesize* bytes.
    private def read_whole_body(body_io : IO, max_bytesize : UInt64) : String
      buffer = Bytes.new(REQUEST_BODY_CHUNK_BYTESIZE)
      memory = IO::Memory.new
      while (count = body_io.read(buffer)) > 0
        if memory.bytesize.to_u64 + count.to_u64 > max_bytesize
          body_io.close
          raise ResponseTooLargeError.new("The response body is larger than max_response_body_bytesize (#{max_bytesize} bytes)")
        end
        memory.write(buffer[0, count])
      end
      memory.to_s
    end

    # Returns a connection to send the next request on: the HTTP/2
    # connection while it takes streams, an idle HTTP/1.1 connection, or a
    # new one. A connection being opened is shared while the protocol is
    # unknown or HTTP/2, and each request that waits for one stops waiting
    # when its own *clock* or *abandonment* says so (`#take_from_dial`).
    # Over HTTP/1.1, a request that finds
    # `max_http1_connections` in use waits in line for one, until one
    # deadline set when it first asks (see `RequestClock#next_wait`). The
    # connection lock is never held while a connection opens.
    #
    # An idle HTTP/1.1 connection is used only when it has been idle at
    # most `http1_idle_timeout` and holds no unread bytes, by a probe that
    # never waits (`HTTP1Session#ready_for_reuse?`); any other is closed and
    # the next one tried. With *requires_new_connection* no idle connection
    # is used: the request opens a new one, closing the oldest idle one when
    # the cap leaves no room. Each checkout first closes the idle
    # connections past `http1_idle_timeout`, as each release does, so a
    # client whose traffic thinned out does not keep them. Every connection
    # found unfit is closed after the connection lock is released.
    #
    # A request in line for an HTTP/1.1 connection leaves it when
    # *abandonment* fires, raising `AbandonedError`.
    private def take_transport(settings : SettingsSnapshot, clock : RequestClock, *,
                               requires_new_connection : Bool = false,
                               abandonment : RequestAbandonment? = nil) : Connection | HTTP1Session
      deadline = Time.instant + clock.next_wait
      loop do
        pending = nil
        dial = nil
        waiter = nil
        reused_session = nil
        list_of_sessions_to_close = [] of HTTP1Session
        @connection_lock.synchronize do
          if connection = @connection
            return connection if connection.accepting_streams?
            @connection = nil
          end
          if requires_new_connection
            if http1_connection_count >= settings.max_http1_connections
              if oldest_idle_session = @list_of_idle_sessions.shift?
                list_of_sessions_to_close << oldest_idle_session
              end
            end
          else
            take_expired_idle_sessions(list_of_sessions_to_close, settings.http1_idle_timeout)
            now = Time.instant
            while session = @list_of_idle_sessions.pop?
              if session.ready_for_reuse?(now, settings.http1_idle_timeout)
                @list_of_busy_sessions << session
                reused_session = session
                break
              end
              list_of_sessions_to_close << session
            end
            # The places the closed ones held go to requests already in line.
            grant_free_http1_places unless list_of_sessions_to_close.empty?
          end
          next if reused_session
          if pending = @pending_dial
            pending.add_caller
          else
            is_http1 = @protocol.try(&.http1_1?) || false
            if is_http1 && (!@list_of_http1_waiters.empty? || http1_connection_count >= settings.max_http1_connections)
              waiter = Channel(HTTP1Session?).new(1)
              @list_of_http1_waiters << waiter
            elsif is_http1
              # An HTTP/1.1 connection serves one request at a time, so
              # requests do not wait on another's dial; each dial counts
              # toward the cap while it runs.
              @http1_dial_count += 1
              dial = PendingDial.new(@generation, is_counted_toward_http1_cap: true)
            else
              dial = PendingDial.new(@generation, is_counted_toward_http1_cap: false)
              @pending_dial = dial
            end
          end
        end
        list_of_sessions_to_close.each(&.close)
        if found_session = reused_session
          # Moving an idle session to busy frees no place: the cap counts
          # both.
          return found_session
        end
        if pending
          if transport = take_from_dial(pending, clock, abandonment, has_started_the_dial: false)
            return transport
          end
        elsif http1_waiter = waiter
          if session = wait_for_http1_connection(http1_waiter, deadline, clock, settings, abandonment)
            return session unless requires_new_connection
            # The handed-over connection is a reused one: close it and open
            # a new one in its place under the cap.
            @connection_lock.synchronize do
              @list_of_busy_sessions.delete(session)
              @http1_dial_count += 1
            end
            session.close
          end
          # A free place under the cap, already counted for this request.
          dial = PendingDial.new(@connection_lock.synchronize { @generation }, is_counted_toward_http1_cap: true)
        end
        if new_dial = dial
          start_dial(new_dial, settings)
          if transport = take_from_dial(new_dial, clock, abandonment, has_started_the_dial: true)
            return transport
          end
        end
      end
    end

    # HTTP/1.1 connections busy, idle and being opened. Runs under the
    # connection lock.
    private def http1_connection_count : Int32
      @list_of_busy_sessions.size + @list_of_idle_sessions.size + @http1_dial_count
    end

    # Waits in line until *deadline* for an HTTP/1.1 connection: returns a
    # session handed over by the request that finished with it, or nil
    # when a place under the cap freed up and was counted for this request,
    # which then opens a connection. Raises `TimeoutError` at the deadline,
    # and `AbandonedError` once *abandonment* fires, giving back a grant
    # that came meanwhile.
    private def wait_for_http1_connection(waiter : Channel(HTTP1Session?), deadline : Time::Instant, clock : RequestClock,
                                          settings : SettingsSnapshot, abandonment : RequestAbandonment?) : HTTP1Session?
      abandoned_signal = abandonment ? abandonment.abandoned_signal : NEVER_SIGNALED
      select
      when grant = waiter.receive
        grant
      when timeout(Math.max(deadline - Time.instant, Time::Span.zero))
        is_still_waiting = @connection_lock.synchronize { @list_of_http1_waiters.delete(waiter) }
        raise clock.timeout_error("No HTTP/1.1 connection became free") if is_still_waiting
        # Granted as the wait ran out: the grant is in the channel.
        waiter.receive
      when abandoned_signal.receive?
        before_leaving_http1_line
        is_still_waiting = @connection_lock.synchronize { @list_of_http1_waiters.delete(waiter) }
        give_back_http1_grant(waiter.receive, settings) unless is_still_waiting
        raise AbandonedError.new("The request was abandoned while it waited for an HTTP/1.1 connection")
      end
    end

    # Runs as an abandoned request is about to leave the HTTP/1.1 line,
    # before it looks for a grant that came meanwhile; does nothing here. A
    # spec overrides it to grant the request a connection at that moment,
    # the race in which the abandon wins and a grant is already in the
    # request's channel.
    private def before_leaving_http1_line : Nil
    end

    # Gives back what a request that left the line was granted: a handed-over
    # session goes back as a release does; a counted place goes to the next
    # waiter, or off the count.
    private def give_back_http1_grant(grant : HTTP1Session?, settings : SettingsSnapshot) : Nil
      if grant
        release_session(grant, settings.http1_idle_timeout)
      else
        @connection_lock.synchronize do
          @http1_dial_count -= 1
          grant_free_http1_places
        end
      end
    end

    # Hands *session*, which a request finished with, to the request that
    # has waited longest; returns false when none waits. Runs under the
    # connection lock.
    private def hand_over_http1_session(session : HTTP1Session) : Bool
      waiter = @list_of_http1_waiters.shift?
      return false unless waiter
      waiter.send(session)
      true
    end

    # Gives each free place under the cap to the request that has waited
    # longest, counting it as a dial of that request. Runs under the
    # connection lock.
    private def grant_free_http1_places : Nil
      while http1_connection_count < @max_http1_connections
        waiter = @list_of_http1_waiters.shift?
        break unless waiter
        @http1_dial_count += 1
        waiter.send(nil)
      end
    end

    # Returns the error a request that waited on another's dial raises: a
    # new one of the dial's kind, so no exception object is raised in two
    # fibers, with the dial's failure as its cause.
    private def error_for_waiter(failure : Exception) : Exception
      message = "The connection another request opened failed: #{failure.message}"
      if failure.is_a?(TimeoutError)
        TimeoutError.new(message, cause: failure)
      elsif failure.is_a?(ConnectionLostError)
        ConnectionLostError.new(message, cause: failure)
      else
        ConnectionFailedError.new(message, cause: failure)
      end
    end

    # Opens the connection of *dial* in a fiber of its own, so every request
    # that waits for it, the one that started it included, can stop waiting.
    private def start_dial(dial : PendingDial, settings : SettingsSnapshot) : Nil
      spawn(name: "HTTP/2 client dial") { run_dial(dial, settings) }
    end

    # Opens the connection of *dial*, outside the connection lock, and
    # records it, or why it failed, for the callers. When they have all left
    # meanwhile, whatever came of it is dropped: an open connection is
    # closed, and a failure is the shutdown's. This fiber closes the socket
    # of every dial that opened no connection.
    private def run_dial(dial : PendingDial, settings : SettingsSnapshot) : Nil
      transport = begin
        open_transport(dial, settings)
      rescue error
        dial.close_socket
        @connection_lock.synchronize do
          if dial.state.opening?
            forget_dial(dial)
            dial.fail(error)
          end
        end
        Log.debug { "HTTP/2 client could not connect to #{@host}:#{@port}: #{error.message}" }
        return
      end
      is_wanted = @connection_lock.synchronize { dial.open(transport) }
      transport.close unless is_wanted
    end

    # Waits for *dial* and returns its connection to the first caller that
    # gets here: an HTTP/2 connection becomes the shared one, an HTTP/1.1
    # connection belongs to that request. Returns nil to every other caller,
    # which then looks for a connection again. A dial that failed raises its
    # own error in the request that started it (*has_started_the_dial*) and
    # `#error_for_waiter` in the others. Raises as `#wait_for_dial` does.
    private def take_from_dial(dial : PendingDial, clock : RequestClock, abandonment : RequestAbandonment?, *,
                               has_started_the_dial : Bool) : Connection | HTTP1Session | Nil
      wait_for_dial(dial, clock, abandonment)
      overtaken_transport = nil
      transport = @connection_lock.synchronize do
        dial.remove_caller
        opened_transport = dial.take
        next nil unless opened_transport
        if dial.generation == @generation
          if opened_transport.is_a?(Connection)
            @connection = opened_transport
            @protocol = Protocol::HTTP2
          else
            @list_of_busy_sessions << opened_transport
            @protocol = Protocol::HTTP1_1
          end
        else
          overtaken_transport = opened_transport
          dial.fail(ConnectionLostError.new("The HTTP/2 client was closed while it connected"))
          opened_transport = nil
        end
        forget_dial(dial)
        opened_transport
      end
      overtaken_transport.try &.close
      if failure = dial.failure
        raise has_started_the_dial ? failure : error_for_waiter(failure)
      end
      transport
    end

    # Waits until *dial* has finished. Leaves it once *abandonment* fires,
    # raising `ConnectionLostError`, which `exec` turns into
    # `AbandonedError`, and at the request timeout, raising `TimeoutError`;
    # both also when the connection opened at that very moment. The connect
    # timeout is the dial's own and bounds no caller's wait.
    private def wait_for_dial(dial : PendingDial, clock : RequestClock, abandonment : RequestAbandonment?) : Nil
      abandoned_signal = abandonment ? abandonment.abandoned_signal : NEVER_SIGNALED
      loop do
        select
        when dial.finished_signal.receive?
        when abandoned_signal.receive?
        when timeout(Math.min(clock.time_left_of_request || MAX_READ_TIMEOUT, MAX_READ_TIMEOUT))
        end
        if abandonment && abandonment.abandoned?
          leave_dial(dial)
          raise ConnectionLostError.new("The request was abandoned while its connection was being opened")
        end
        return if dial.failure
        if clock.expired?
          leave_dial(dial)
          raise clock.timeout_error("Connecting to #{@host}:#{@port}")
        end
        return if dial.finished_signal.closed?
      end
    end

    # Takes one caller away from *dial*. The last one to leave ends a dial
    # no caller took anything from: its place under the cap is given back at
    # once, and the dial is told to stop, or the connection is closed when it
    # opened at that very moment. The dial's fiber closes the socket, soon
    # after this returns and within `connect_timeout` at the latest.
    private def leave_dial(dial : PendingDial) : Nil
      transport = nil
      has_ended = @connection_lock.synchronize do
        dial.remove_caller
        next false unless dial.count_of_callers == 0 && (dial.state.opening? || dial.state.opened?)
        forget_dial(dial)
        transport = dial.end_without_callers
        true
      end
      return unless has_ended
      if opened_transport = transport
        opened_transport.close
      else
        dial.stop_opening
      end
    end

    # Lets later requests open a connection of their own instead of joining
    # *dial*, and takes it off the HTTP/1.1 count. Runs under the connection
    # lock.
    private def forget_dial(dial : PendingDial) : Nil
      @pending_dial = nil if @pending_dial.same?(dial)
      finish_http1_dial(dial)
    end

    # Takes a finished dial off the HTTP/1.1 count, when it counted toward
    # the cap, and gives a place freed meanwhile to a waiting request. Runs
    # under the connection lock.
    private def finish_http1_dial(dial : PendingDial) : Nil
      @http1_dial_count -= 1 if dial.is_counted_toward_http1_cap?
      grant_free_http1_places
    end

    # Opens the connection of *dial* and picks its protocol.
    private def open_transport(dial : PendingDial, settings : SettingsSnapshot) : Connection | HTTP1Session
      tcp_socket = connect_tcp(dial, settings.connect_timeout)
      socket, protocol = if uses_tls?
                           open_tls(tcp_socket)
                         else
                           {tcp_socket, uses_h2c? ? Protocol::HTTP2 : Protocol::HTTP1_1}
                         end
      Log.debug { "HTTP/2 client connected to #{@host}:#{@port} with #{protocol}" }
      if protocol.http2?
        connection = Connection.new(socket, tcp_socket, settings.limits, settings.idle_timeout, settings.ping_timeout)
        connection.start
        connection
      else
        HTTP1Session.new(socket, tcp_socket, dial.generation, settings.ping_timeout)
      end
    end

    private def connect_tcp(dial : PendingDial, connect_timeout : Time::Span) : UpstreamSocket
      tcp_socket = UpstreamSocket.new(dns_host, @port, connect_timeout, dial)
      tcp_socket.tcp_nodelay = true
      tcp_socket.sync = false
      tcp_socket
    rescue error : IO::TimeoutError
      raise TimeoutError.new("Connecting to #{@host}:#{@port} took longer than #{connect_timeout}", cause: error)
    rescue error : Socket::Error
      raise ConnectionFailedError.new("Connecting to #{@host}:#{@port} failed: #{error.message}", cause: error)
    end

    # Starts TLS over *tcp_socket* and returns the TLS socket with the
    # protocol the server picked in ALPN. TLS lives in `amber/tls`; this is
    # expanded when first called, after every file is required.
    private def open_tls(tcp_socket : TCPSocket) : {IO, Protocol}
      {% if Amber::TLS.has_constant?(:Backend) %}
        socket, alpn_protocol = open_beryl_tls(tcp_socket)
        {socket, alpn_protocol == "h2" ? Protocol::HTTP2 : Protocol::HTTP1_1}
      {% else %}
        tcp_socket.close
        raise Amber::Exceptions::TLSNotCompiledIn.new(Amber::TLS::HTTP2_CLIENT)
      {% end %}
    end

    # The host to resolve: *host* without the brackets of an IPv6 literal.
    private def dns_host : String
      @host.starts_with?('[') && @host.ends_with?(']') ? @host[1..-2] : @host
    end

    # The authority of the origin, as `Host` and `:authority` carry it: the
    # port is left out when it is the scheme's default.
    private def origin_authority : String
      default_port = uses_tls? ? 443 : 80
      @port == default_port ? @host : "#{@host}:#{@port}"
    end

    # Opens a stream for *request*, sends its body and waits for the
    # response's header block.
    private def send_on_http2(connection : Connection, request : ::HTTP::Request, body_bytes : Bytes?, clock : RequestClock,
                              abandonment : RequestAbandonment?, *, was_retried : Bool) : HTTP2Exchange
      list_of_fields = request_fields(request, body_bytes)
      body = request.body
      stream = connection.open_stream(list_of_fields, body.nil?, clock)
      abandonment.try &.attach(connection, stream)
      begin
        send_request_body(connection, stream, body, body_bytes, clock) if body
        HTTP2Exchange.new(connection, stream, connection.wait_for_response(stream, clock), was_retried)
      rescue error
        abandonment.try &.detach
        connection.release(stream)
        raise error
      end
    end

    # Yields the HTTP/2 response of *exchange* once, its body streaming.
    private def deliver_http2(exchange : HTTP2Exchange, request : ::HTTP::Request, settings : SettingsSnapshot,
                              clock : RequestClock, decodes_response : Bool, abandonment : RequestAbandonment?, &)
      connection = exchange.connection
      stream = exchange.stream
      list_of_response_headers = exchange.list_of_response_headers
      status = ::HTTP::Status.new(list_of_response_headers.first.value.to_i)
      headers = ::HTTP::Headers.new
      Client.add_fields(headers, list_of_response_headers)
      raw_body = nil
      if ::HTTP::Client::Response.mandatory_body?(status) && !request.ignore_body?
        raw_body = ResponseBody.new(connection, stream, headers, clock)
      else
        connection.release(stream)
      end
      body_io = raw_body ? decoded(raw_body, headers, decodes_response, settings, closes_raw_body: true) : nil
      response = Response.new(status, nil, headers, nil, "HTTP/2", body_io, was_retried: exchange.was_retried?)
      begin
        yield response
      ensure
        abandonment.try &.detach
        body_io.try &.close
      end
    end

    # Sends *request* on *session* and reads the response head.
    private def send_on_http1(session : HTTP1Session, request : ::HTTP::Request, settings : SettingsSnapshot, clock : RequestClock,
                              can_send_body_again : Bool, abandonment : RequestAbandonment?, *, was_retried : Bool) : HTTP1Exchange
      abandonment.try &.attach(session)
      request.headers["Host"] ||= origin_authority
      HTTP1Exchange.new(session, session.send_request(request, clock, can_send_body_again: can_send_body_again), was_retried)
    rescue error
      abandonment.try &.detach
      release_session(session, settings.http1_idle_timeout)
      raise error
    end

    # Yields the HTTP/1.1 response of *exchange* once, its body streaming;
    # then keeps the connection for the next request only after a clean
    # exchange: the block returned normally, the body was read to its end
    # (a length or a complete chunked body, no payload byte left unread),
    # the server allows keep-alive, and nothing unread waits on the
    # connection. Otherwise the connection is closed, without draining it:
    # a block that raised anything, or returned before the end of the body,
    # leaves it in a state the next request must not inherit.
    private def deliver_http1(exchange : HTTP1Exchange, settings : SettingsSnapshot, clock : RequestClock,
                              decodes_response : Bool, abandonment : RequestAbandonment?, &)
      session = exchange.session
      raw_response = exchange.response
      headers = raw_response.headers
      raw_body = raw_response.body_io?.try { |stdlib_body| HTTP1Body.new(session, stdlib_body) }
      body_io = nil
      has_block_returned = false
      begin
        # Inside the begin: a body the decoder refuses (`DecodingError`)
        # still closes the session and gives it back.
        body_io = raw_body ? decoded(raw_body, headers, decodes_response, settings, closes_raw_body: false) : nil
        response = Response.new(raw_response.status, nil, headers, raw_response.status_message,
          raw_response.version, body_io, was_retried: exchange.was_retried?)
        value = yield response
        has_block_returned = true
        value
      ensure
        # Detached first: once the session goes back, an abandon must not
        # shut down a connection another request may take.
        abandonment.try &.detach
        body_io.try &.close
        is_clean = has_block_returned && raw_response.keep_alive? && session.usable? &&
                   (raw_body.nil? || raw_body.read_to_its_end?) && session.holds_no_unread_bytes?
        session.close unless is_clean
        release_session(session, settings.http1_idle_timeout)
      end
    end

    # Gives *session* back: kept for the next request when it is usable and
    # no `close` overtook it; closed otherwise. Every reusable session is
    # kept: `max_http1_connections` already bounds the idle and busy ones
    # together, and closing one a burst left idle means the next burst
    # opens a new connection in its place. A client that closes the
    # connections it opens leaves each local port in TIME_WAIT (30 s on
    # macOS, 60 s on Linux), so under steady load that churn runs out of
    # ephemeral ports and connecting fails with `EADDRNOTAVAIL`.
    #
    # Idle sessions are reused newest first, so the oldest can stay unused
    # while load is light; each release (and each checkout) closes those
    # idle longer than *idle_timeout*, the request's own
    # `http1_idle_timeout`, so none holds a connection the server is about
    # to close.
    private def release_session(session : HTTP1Session, idle_timeout : Time::Span) : Nil
      list_of_sessions_to_close = [] of HTTP1Session
      is_kept = @connection_lock.synchronize do
        is_reusable = session.usable? && session.generation == @generation
        # The request that has waited longest takes the session as it is.
        if is_reusable && hand_over_http1_session(session)
          true
        else
          @list_of_busy_sessions.delete(session)
          take_expired_idle_sessions(list_of_sessions_to_close, idle_timeout)
          if is_reusable
            session.mark_idle
            @list_of_idle_sessions << session
          end
          grant_free_http1_places
          is_reusable
        end
      end
      list_of_sessions_to_close.each(&.close)
      session.close unless is_kept
    end

    # Moves the idle sessions idle longer than *idle_timeout* into
    # *list_of_sessions_to_close*, oldest first (the idle list is in the
    # order the sessions went idle). Runs under the connection lock.
    private def take_expired_idle_sessions(list_of_sessions_to_close : Array(HTTP1Session), idle_timeout : Time::Span) : Nil
      now = Time.instant
      while (oldest_idle_session = @list_of_idle_sessions.first?) &&
            oldest_idle_session.idle_longer_than?(now, idle_timeout)
        list_of_sessions_to_close << @list_of_idle_sessions.shift
      end
    end

    # Returns the HTTP/2 header block of *request*: the pseudo-header
    # fields, then its fields with lowercase names, less the ones HTTP/2
    # leaves out: the connection-specific ones, every field named in
    # `Connection`, and `te` except as `trailers`.
    private def request_fields(request : ::HTTP::Request, body_bytes : Bytes?) : Array(HPACK::Header)
      headers = request.headers
      authority = headers["Host"]? || origin_authority
      path = request.resource.presence || "/"
      list_of_fields = [HPACK::Header.new(":method", request.request_line_method), HPACK::Header.new(":scheme", uses_tls? ? "https" : "http"),
                        HPACK::Header.new(":authority", authority), HPACK::Header.new(":path", path)]
      list_of_headers = request.cookies.add_request_headers(headers)
      connection = list_of_headers["Connection"]?
      list_of_headers.each do |name, values|
        field_name = name.downcase
        next if LIST_OF_DROPPED_FIELD_NAMES.includes?(field_name)
        # `te` is the one field RFC 9110 §10.1.4 asks a sender to name in
        # `Connection`; RFC 9113 §8.2.2 lets it through as `trailers`.
        next if connection && field_name != "te" && Amber::Support::FieldList.lists?(connection, field_name)
        add_request_field(list_of_fields, field_name, values)
      end
      unless headers.has_key?("Content-Length")
        if body_bytes
          list_of_fields << HPACK::Header.new("content-length", body_bytes.size.to_s)
        elsif request.body.nil? && LIST_OF_BODY_METHODS.includes?(request.request_line_method)
          list_of_fields << HPACK::Header.new("content-length", "0")
        end
      end
      list_of_fields
    end

    # Opens the extended CONNECT stream of a WebSocket on *connection* and
    # waits for the server's answer.
    private def open_websocket_on(connection : Connection, path : String, headers : ::HTTP::Headers?,
                                  settings : SettingsSnapshot, clock : RequestClock) : WebSocketSession
      unless connection.allows_extended_connect?(clock)
        raise ExtendedConnectUnavailableError.new("#{@host}:#{@port} did not send SETTINGS_ENABLE_CONNECT_PROTOCOL 1")
      end
      stream = connection.open_stream(websocket_fields(path, headers), false, clock, carries_tunnel: true)
      begin
        list_of_response_headers = connection.wait_for_response(stream, clock)
        status = ::HTTP::Status.new(list_of_response_headers.first.value.to_i)
        raise WebSocketRefusedError.new(status) unless status.success?
        response_headers = ::HTTP::Headers.new
        Client.add_fields(response_headers, list_of_response_headers)
        WebSocketSession.new(StreamTunnel.new(connection, stream, settings.read_timeout), response_headers,
          settings.max_response_body_bytesize.to_i64)
      rescue error
        connection.release(stream)
        raise error
      end
    end

    # Returns the header block of a WebSocket's extended CONNECT (RFC 8441
    # section 5): the five pseudo-header fields, `sec-websocket-version`,
    # then *headers* with lowercase names, less the ones HTTP/2 leaves out
    # (as for a request: every field named in `Connection`, and `te` except
    # as `trailers`) and the HTTP/1.1 handshake's `sec-websocket-key`.
    private def websocket_fields(path : String, headers : ::HTTP::Headers?) : Array(HPACK::Header)
      authority = headers.try(&.["Host"]?) || origin_authority
      list_of_fields = [HPACK::Header.new(":method", "CONNECT"), HPACK::Header.new(":protocol", "websocket"),
                        HPACK::Header.new(":scheme", uses_tls? ? "https" : "http"),
                        HPACK::Header.new(":authority", authority), HPACK::Header.new(":path", path.presence || "/")]
      has_version = false
      connection = headers ? headers["Connection"]? : nil
      headers.try &.each do |name, values|
        field_name = name.downcase
        next if LIST_OF_DROPPED_FIELD_NAMES.includes?(field_name) || field_name == "sec-websocket-key"
        # `te` is the one field RFC 9110 §10.1.4 asks a sender to name in
        # `Connection`; RFC 9113 §8.2.2 lets it through as `trailers`.
        next if connection && field_name != "te" && Amber::Support::FieldList.lists?(connection, field_name)
        has_version = true if field_name == "sec-websocket-version"
        add_request_field(list_of_fields, field_name, values)
      end
      list_of_fields << HPACK::Header.new("sec-websocket-version", ::HTTP::WebSocket::Protocol::VERSION) unless has_version
      list_of_fields
    end

    # Appends each of *values* as a *field_name* field to *list_of_fields*,
    # except `te`: RFC 9113 §8.2.2 lets `te` carry only `trailers`, so it
    # goes out once, as `trailers`, when one of its values lists
    # `trailers`, and not at all otherwise.
    # collar: none, private; hostile_server_spec.cr drives it through requests ("a TE list that names trailers" contexts) and the extended CONNECT ("the TE of an extended CONNECT" contexts)
    private def add_request_field(list_of_fields : Array(HPACK::Header), field_name : String, values : Array(String)) : Nil
      if field_name == "te"
        list_of_fields << HPACK::Header.new("te", "trailers") if values.any? { |value| Amber::Support::FieldList.lists?(value, "trailers") }
        return
      end
      values.each { |value| list_of_fields << HPACK::Header.new(field_name, value) }
    end

    # Sends *body* on *stream*: *body_bytes* when the body is buffered,
    # otherwise chunks read from the `IO`. Stops early when the server has
    # answered and sending should stop (see `Connection#send_data`).
    private def send_request_body(connection : Connection, stream : Stream, body : IO, body_bytes : Bytes?, clock : RequestClock) : Nil
      if body_bytes
        connection.send_data(stream, body_bytes, true, clock)
        return
      end
      buffer = Bytes.new(REQUEST_BODY_CHUNK_BYTESIZE)
      loop do
        count = body.read(buffer)
        if count == 0
          connection.send_data(stream, Bytes.empty, true, clock)
          return
        end
        return unless connection.send_data(stream, buffer[0, count], false, clock)
      end
    end

    # Returns *raw_body* decoded as its `Content-Encoding` says, when the
    # client asked for a coded response; the header and `Content-Length`
    # then leave *headers*, as stdlib does. A coding the client does not
    # know is left as it is.
    private def decoded(raw_body : IO, headers : ::HTTP::Headers, decodes_response : Bool, settings : SettingsSnapshot,
                        *, closes_raw_body : Bool) : IO
      return raw_body unless decodes_response
      decoder = case headers["Content-Encoding"]?.try(&.strip.downcase)
                when "gzip", "x-gzip"
                  Gzip::Reader.new(raw_body, limits: settings.deflate_decode_limits, timeout: nil)
                when "deflate"
                  Zlib::Reader.new(raw_body, limits: settings.deflate_decode_limits, timeout: nil)
                when "br"
                  Brotli::Reader.new(raw_body, limits: settings.brotli_decode_limits, timeout: nil)
                end
      return raw_body unless decoder
      headers.delete("Content-Encoding")
      headers.delete("Content-Length")
      DecodedBody.new(decoder, raw_body, closes_raw_body, settings.max_response_body_bytesize.to_i64)
    rescue error : MicaError
      raise DecodingError.new("The response body could not be decoded: #{error.message}", cause: error)
    end
  end
end

require "./client/errors"
require "./client/protocol"
require "./client/settings_snapshot"
require "./client/request_clock"
require "./client/pending_dial"
require "./client/request_abandonment"
require "./client/stream"
require "./client/connection"
require "./client/response_body"
require "./client/decoded_body"
require "./client/upstream_socket"
require "./client/http1_session"
require "./client/clocked_io"
require "./client/http1_body"
require "./client/exchange"
require "./client/response"
require "./client/stream_tunnel"
require "./client/web_socket_session"
