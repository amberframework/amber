require "http/client"
require "socket"
require "uri"
require "../vendor/mica/http2"
require "../vendor/mica/deflate"
require "../vendor/mica/brotli"
require "../exceptions/exceptions"
require "../server/ssl"

module Amber::HTTP2
  # An HTTP client for one origin that speaks HTTP/2 when the server does,
  # shaped like stdlib `HTTP::Client` so an app can switch with few edits:
  # `exec`, `get`, `post` and the other verbs return an
  # `HTTP::Client::Response`, and their block forms stream the body through
  # `response.body_io`.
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
  # HTTP/1.1 the requests take turns on the one connection.
  #
  # Retries are lossless: a request the server refused unprocessed (above a
  # GOAWAY's last stream id, or answered with REFUSED_STREAM) is sent again,
  # whatever its method (RFC 9113 section 8.7), up to `max_retries` times,
  # on a new connection when the old one is going away. A request whose
  # body is a `String`, `Bytes` or an `IO::Memory` can be sent again; one
  # streamed from another `IO` cannot.
  #
  # When the caller has not set `Accept-Encoding`, the client asks for
  # `gzip, deflate, br` and decodes the response with Mica's decoders under
  # their `HTTP_CLIENT_RESPONSE` limits, unless `decompress` is false.
  #
  # Settings are constructor options and properties; a change to a timeout
  # applies to the connections opened after it.
  class Client
    # :nodoc:
    alias H2 = ::Amber::Mica::HTTP2
    # :nodoc:
    alias HPACK = ::Amber::Mica::HPACK
    # :nodoc:
    alias ErrorCode = ::Amber::Mica::HTTP2::ErrorCode
    # :nodoc:
    alias MicaError = ::Amber::Mica::Error
    # :nodoc:
    alias Gzip = ::Amber::Mica::Gzip
    # :nodoc:
    alias Zlib = ::Amber::Mica::Zlib
    # :nodoc:
    alias Brotli = ::Amber::Mica::Brotli
    # :nodoc:
    alias DeflateLimits = ::Amber::Mica::Deflate::DecodeLimits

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

    DEFAULT_CONNECT_TIMEOUT = 10.seconds
    DEFAULT_READ_TIMEOUT    = 60.seconds
    DEFAULT_IDLE_TIMEOUT    = 90.seconds
    # How long the server may stay silent while requests are open before a
    # PING checks it, and how long its acknowledgment may take.
    DEFAULT_PING_TIMEOUT = 20.seconds
    DEFAULT_MAX_RETRIES  = 3

    getter host : String
    getter port : Int32
    # Whether the client speaks TLS.
    getter? uses_tls : Bool
    # Whether a plaintext client speaks HTTP/2 with prior knowledge (h2c).
    getter? uses_h2c : Bool
    # The limits of each HTTP/2 connection (SETTINGS, HPACK, abuse
    # counters); the `CLIENT` preset by default.
    getter limits : H2::ConnectionLimits
    # How long opening a connection (TCP and TLS) may take.
    property connect_timeout : Time::Span
    # How long the client waits for a response's header block, and for
    # each read of its body (and for a free stream or flow-control window).
    property read_timeout : Time::Span
    # How long an HTTP/2 connection with no open request stays open.
    property idle_timeout : Time::Span
    # How long a server may stay silent while requests are open before a
    # PING checks it, and how long the PING's acknowledgment may take
    # before the open requests fail with `TimeoutError`.
    property ping_timeout : Time::Span
    # How many times a refused request is sent again before
    # `StreamRefusedError` is raised.
    property max_retries : Int32
    # Whether the client asks for coded responses and decodes them (when the
    # caller sets no `Accept-Encoding`).
    property? decompress : Bool = true

    @connection_lock = Mutex.new
    @connection : Connection? = nil
    @http1_session : HTTP1Session? = nil
    @protocol : Protocol? = nil

    # Creates a client for *host* on *port* (443 with *tls*, 80 without).
    # A plaintext client speaks HTTP/1.1, or HTTP/2 with prior knowledge
    # when *h2c* is true. With *tls* true, the server's certificate is
    # checked against the Mozilla roots; pass a
    # `Beryl::TLS::Context::Client` as *tls* instead to choose the trust
    # store (both need `require "amber/tls"`).
    def initialize(@host : String, port : Int32? = nil, tls : Bool = false, *, h2c : Bool = false,
                   @limits : H2::ConnectionLimits = H2::ConnectionLimits::CLIENT,
                   @connect_timeout : Time::Span = DEFAULT_CONNECT_TIMEOUT, @read_timeout : Time::Span = DEFAULT_READ_TIMEOUT,
                   @idle_timeout : Time::Span = DEFAULT_IDLE_TIMEOUT, @ping_timeout : Time::Span = DEFAULT_PING_TIMEOUT,
                   @max_retries : Int32 = DEFAULT_MAX_RETRIES)
      @uses_tls = tls
      @uses_h2c = h2c
      @port = port || (tls ? 443 : 80)
    end

    # Creates a client for the origin of *uri*: TLS for `https`, plaintext
    # for `http`. *options* are the named options of `new`.
    def self.new(uri : URI, **options) : self
      host = uri.host.presence
      raise ArgumentError.new("The URI #{uri} has no host") unless host
      new(host, uri.port, uri.scheme == "https", **options)
    end

    # Returns the protocol of the connection in use, or nil before the
    # first request opens one.
    def protocol : Protocol?
      @connection_lock.synchronize { @protocol }
    end

    # Sends *request* and returns the response, its body read into
    # `HTTP::Client::Response#body`.
    def exec(request : ::HTTP::Request) : ::HTTP::Client::Response
      exec(request) do |response|
        body_io = response.body_io?
        body = body_io ? body_io.gets_to_end : nil
        ::HTTP::Client::Response.new(response.status, body, response.headers, response.status_message, response.version)
      end
    end

    # Sends *request* and yields the response, whose body streams through
    # `HTTP::Client::Response#body_io`; returns the block's value. The body
    # is closed when the block returns.
    def exec(request : ::HTTP::Request, &)
      decodes_response = prepare(request)
      body_bytes = replayable_body_bytes(request)
      attempt = 0
      loop do
        begin
          transport = take_transport
          if transport.is_a?(Connection)
            return exec_on_http2(transport, request, body_bytes, decodes_response) { |response| yield response }
          else
            return exec_on_http1(transport, request, decodes_response) { |response| yield response }
          end
        rescue error : StreamRefusedError | UnusableConnectionError
          attempt += 1
          raise error if attempt > @max_retries
          raise error if error.is_a?(StreamRefusedError) && request.body && body_bytes.nil?
          Log.debug { "HTTP/2 client sends #{request.method} #{request.resource} again (#{attempt}): #{error.message}" }
        end
      end
    end

    # Sends a request with *method*, *path*, *headers* and *body*.
    def exec(method : String, path : String, headers : ::HTTP::Headers? = nil, body : ::HTTP::Client::BodyType = nil) : ::HTTP::Client::Response
      exec(::HTTP::Request.new(method, path, headers, body))
    end

    # Sends a request with *method*, *path*, *headers* and *body*, and
    # yields the response with its body streaming.
    def exec(method : String, path : String, headers : ::HTTP::Headers? = nil, body : ::HTTP::Client::BodyType = nil, &)
      exec(::HTTP::Request.new(method, path, headers, body)) { |response| yield response }
    end

    {% for method in %w(get post put head delete patch options) %}
      # Sends a {{ method.upcase.id }} request for *path*.
      def {{ method.id }}(path : String, headers : ::HTTP::Headers? = nil, body : ::HTTP::Client::BodyType = nil) : ::HTTP::Client::Response
        exec({{ method.upcase }}, path, headers, body)
      end

      # Sends a {{ method.upcase.id }} request for *path* and yields the
      # response with its body streaming.
      def {{ method.id }}(path : String, headers : ::HTTP::Headers? = nil, body : ::HTTP::Client::BodyType = nil, &)
        exec({{ method.upcase }}, path, headers, body) { |response| yield response }
      end
    {% end %}

    # Closes the connection. Open requests fail with `ConnectionLostError`;
    # a later request opens a new connection.
    def close : Nil
      @connection_lock.synchronize do
        @connection.try &.close
        @http1_session.try &.close
        @connection = nil
        @http1_session = nil
      end
    end

    # Adds *list_of_fields* to *headers*, leaving out pseudo-header fields.
    #
    # :nodoc:
    def self.add_fields(headers : ::HTTP::Headers, list_of_fields : Array(HPACK::Header)) : Nil
      list_of_fields.each do |field|
        headers.add(field.name, field.value) unless field.name.starts_with?(':')
      end
    end

    # Sets stdlib's default fields on *request* and, when the caller set no
    # `Accept-Encoding` and `decompress` is on, asks for coded responses.
    # Returns whether the response is decoded.
    private def prepare(request : ::HTTP::Request) : Bool
      headers = request.headers
      headers["User-Agent"] ||= "Crystal"
      decodes_response = decompress? && !headers.has_key?("Accept-Encoding")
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

    # Returns the connection to send the next request on, opening one when
    # there is none or the last one takes no more requests (an HTTP/2
    # connection going away keeps serving its open streams meanwhile).
    private def take_transport : Connection | HTTP1Session
      @connection_lock.synchronize do
        if connection = @connection
          return connection if connection.accepting_streams?
          @connection = nil
        end
        if session = @http1_session
          return session if session.usable?
          @http1_session = nil
        end
        open_transport
      end
    end

    # Opens a connection and picks its protocol. Runs under the connection
    # lock.
    private def open_transport : Connection | HTTP1Session
      tcp_socket = connect_tcp
      socket, protocol = if uses_tls?
                           open_tls(tcp_socket)
                         else
                           {tcp_socket, uses_h2c? ? Protocol::HTTP2 : Protocol::HTTP1_1}
                         end
      @protocol = protocol
      Log.debug { "HTTP/2 client connected to #{@host}:#{@port} with #{protocol}" }
      if protocol.http2?
        connection = Connection.new(socket, @limits, @idle_timeout, @ping_timeout)
        connection.start
        @connection = connection
      else
        session = HTTP1Session.new(socket, @read_timeout, @ping_timeout)
        @http1_session = session
      end
    end

    private def connect_tcp : TCPSocket
      tcp_socket = TCPSocket.new(dns_host, @port, connect_timeout: @connect_timeout)
      tcp_socket.tcp_nodelay = true
      tcp_socket.sync = false
      tcp_socket
    rescue error : IO::TimeoutError
      raise TimeoutError.new("Connecting to #{@host}:#{@port} took longer than #{@connect_timeout}", cause: error)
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

    private def exec_on_http2(connection : Connection, request : ::HTTP::Request, body_bytes : Bytes?, decodes_response : Bool, &)
      list_of_fields = request_fields(request, body_bytes)
      body = request.body
      stream = connection.open_stream(list_of_fields, body.nil?, @read_timeout)
      begin
        send_request_body(connection, stream, body, body_bytes) if body
        list_of_response_headers = connection.wait_for_response(stream, @read_timeout)
      rescue error
        connection.release(stream)
        raise error
      end
      status = ::HTTP::Status.new(list_of_response_headers.first.value.to_i)
      headers = ::HTTP::Headers.new
      Client.add_fields(headers, list_of_response_headers)
      raw_body = nil
      if ::HTTP::Client::Response.mandatory_body?(status) && !request.ignore_body?
        raw_body = ResponseBody.new(connection, stream, headers, @read_timeout)
      else
        connection.release(stream)
      end
      body_io = raw_body ? decoded(raw_body, headers, decodes_response, closes_raw_body: true) : nil
      response = ::HTTP::Client::Response.new(status, nil, headers, nil, "HTTP/2", body_io)
      begin
        yield response
      ensure
        body_io.try &.close
      end
    end

    private def exec_on_http1(session : HTTP1Session, request : ::HTTP::Request, decodes_response : Bool, &)
      request.headers["Host"] ||= origin_authority
      body = request.body
      body.rewind if body.is_a?(IO::Memory)
      session.exec(request) do |raw_response|
        headers = raw_response.headers
        raw_body = raw_response.body_io?
        body_io = raw_body ? decoded(raw_body, headers, decodes_response, closes_raw_body: false) : nil
        response = ::HTTP::Client::Response.new(raw_response.status, nil, headers, raw_response.status_message,
          raw_response.version, body_io)
        yield response
      end
    end

    # Returns the HTTP/2 header block of *request*: the pseudo-header
    # fields, then its fields with lowercase names, less the ones HTTP/2
    # leaves out (`te` only as `trailers`).
    private def request_fields(request : ::HTTP::Request, body_bytes : Bytes?) : Array(HPACK::Header)
      headers = request.headers
      authority = headers["Host"]? || origin_authority
      path = request.resource.presence || "/"
      list_of_fields = [HPACK::Header.new(":method", request.method), HPACK::Header.new(":scheme", uses_tls? ? "https" : "http"),
                        HPACK::Header.new(":authority", authority), HPACK::Header.new(":path", path)]
      request.cookies.add_request_headers(headers).each do |name, values|
        field_name = name.downcase
        next if LIST_OF_DROPPED_FIELD_NAMES.includes?(field_name)
        values.each do |value|
          next if field_name == "te" && value != "trailers"
          list_of_fields << HPACK::Header.new(field_name, value)
        end
      end
      unless headers.has_key?("Content-Length")
        if body_bytes
          list_of_fields << HPACK::Header.new("content-length", body_bytes.size.to_s)
        elsif request.body.nil? && LIST_OF_BODY_METHODS.includes?(request.method)
          list_of_fields << HPACK::Header.new("content-length", "0")
        end
      end
      list_of_fields
    end

    # Sends *body* on *stream*: *body_bytes* when the body is buffered,
    # otherwise chunks read from the `IO`.
    private def send_request_body(connection : Connection, stream : Stream, body : IO, body_bytes : Bytes?) : Nil
      if body_bytes
        connection.send_data(stream, body_bytes, true, @read_timeout)
        return
      end
      buffer = Bytes.new(REQUEST_BODY_CHUNK_BYTESIZE)
      loop do
        count = body.read(buffer)
        return connection.send_data(stream, Bytes.empty, true, @read_timeout) if count == 0
        return unless connection.send_data(stream, buffer[0, count], false, @read_timeout)
      end
    end

    # Returns *raw_body* decoded as its `Content-Encoding` says, when the
    # client asked for a coded response; the header and `Content-Length`
    # then leave *headers*, as stdlib does. A coding the client does not
    # know is left as it is.
    private def decoded(raw_body : IO, headers : ::HTTP::Headers, decodes_response : Bool, *, closes_raw_body : Bool) : IO
      return raw_body unless decodes_response
      decoder = case headers["Content-Encoding"]?.try(&.strip.downcase)
                when "gzip", "x-gzip"
                  Gzip::Reader.new(raw_body, limits: DeflateLimits::HTTP_CLIENT_RESPONSE, timeout: nil)
                when "deflate"
                  Zlib::Reader.new(raw_body, limits: DeflateLimits::HTTP_CLIENT_RESPONSE, timeout: nil)
                when "br"
                  Brotli::Reader.new(raw_body, limits: Brotli::DecodeLimits::HTTP_CLIENT_RESPONSE, timeout: nil)
                end
      return raw_body unless decoder
      headers.delete("Content-Encoding")
      headers.delete("Content-Length")
      DecodedBody.new(decoder, raw_body, closes_raw_body)
    rescue error : MicaError
      raise DecodingError.new("The response body could not be decoded: #{error.message}", cause: error)
    end
  end
end

require "./client/errors"
require "./client/protocol"
require "./client/stream"
require "./client/connection"
require "./client/response_body"
require "./client/decoded_body"
require "./client/http1_session"
