module Amber::HTTP2
  # One request on an HTTP/2 connection: it turns the request's header
  # fields into an `HTTP::Request`, runs the app's handler on it in its own
  # fiber (`#serve`), and carries the response back to the connection.
  #
  # An ordinary handler waits in one place at a time, so its stream has
  # one wakeup for everything (request body bytes, the end of the body,
  # flow-control window, room in the outbound queue). A tunnel (a
  # WebSocket) has a fiber waiting to read while another sends, and each
  # must learn of its own event, so a stream gets a second wakeup, for its
  # writer, when its tunnel opens (`ServeConnection#register_tunnel`). A
  # wakeup is a token: one sent before the fiber waits is kept, so none is
  # lost, and a spurious one only makes the fiber check again. A reset
  # wakes both. The one wakeup is made at the stream's first wait, which
  # most streams never reach.
  class Stream
    # The connection-specific header fields RFC 9113 section 8.2.2 forbids
    # in HTTP/2; a response drops them.
    LIST_OF_HOP_BY_HOP_HEADER_NAMES = {"connection", "keep-alive", "proxy-connection", "transfer-encoding", "upgrade"}

    # The `:status` field values of codes 100-599, made once, so a
    # response does not build its status as a new String.
    LIST_OF_STATUS_VALUES = Array(String).new(500) { |offset| (offset + 100).to_s }

    # The lowercase field names of common response headers, as handlers
    # and pipes spell them, so a response does not downcase each of them
    # into a new String.
    LOWERCASE_NAME_BY_COMMON_NAME = %w[
      Accept-Ranges Access-Control-Allow-Credentials Access-Control-Allow-Headers
      Access-Control-Allow-Methods Access-Control-Allow-Origin Access-Control-Expose-Headers
      Access-Control-Max-Age Age Allow Cache-Control Content-Disposition Content-Encoding
      Content-Language Content-Length Content-Location Content-Security-Policy Content-Type
      Cross-Origin-Opener-Policy Cross-Origin-Resource-Policy Date ETag Expires Last-Modified
      Link Location Permissions-Policy Pragma Referrer-Policy Retry-After Server Set-Cookie
      Strict-Transport-Security Vary WWW-Authenticate X-Content-Type-Options X-Frame-Options
      X-Permitted-Cross-Domain-Policies X-Powered-By X-Request-Id X-Runtime X-XSS-Protection
    ].to_h { |name| {name, name.downcase} }

    getter id : Int32
    getter request_body : RequestBody?
    getter? was_reset = false
    getter? has_sent_headers = false
    getter? has_ended_response = false
    # The byte stream an extended CONNECT opened, once its handler accepted
    # it; the connection tells it when it starts draining.
    getter tunnel : StreamTunnel? = nil

    # The stream's one wakeup (the writer's too, until a tunnel opens), made
    # at the first wait: most streams never wait, and a wakeup sent before
    # then is kept as `@has_wakeup_token`.
    @wakeup : Channel(Nil)? = nil
    @has_wakeup_token = false
    # The writer's own wakeup, once a tunnel opened on the stream.
    @send_wakeup : Channel(Nil)? = nil
    @list_of_staged_headers : Array(::Mica::HPACK::Header)? = nil

    def initialize(@connection : ServeConnection, @id : Int32, @list_of_request_headers : Array(::Mica::HPACK::Header), has_body : Bool)
      @request_body = has_body ? RequestBody.new(@connection, self) : nil
    end

    # Runs *handler* on this stream's request, then ends the response and
    # releases the stream. Called in the stream's own fiber.
    def serve(handler : ::HTTP::Handler) : Nil
      response = run_handler(handler)
    ensure
      @connection.release_stream(self)
      # Kept for reuse only after a clean finish: a response the handler
      # left open may still be in use.
      if response && response.closed?
        @connection.give_back_response(response)
      end
    end

    private def run_handler(handler : ::HTTP::Handler) : StreamResponse?
      request = build_request
      unless request
        @connection.reset_stream(self, ::Mica::HTTP2::ErrorCode::ProtocolError)
        return nil
      end
      response = @connection.take_response(self)
      context = ::HTTP::Server::Context.new(request, response)
      begin
        handler.call(context)
        if (upgrade_handler = response.upgrade_handler) && request.extended_connect_protocol && response.status.success?
          serve_tunnel(upgrade_handler)
        end
      rescue error : ::HTTP::Server::ClientError
        Log.debug(exception: error.cause) { error.message }
      rescue error : StreamClosedError
        Log.debug { "HTTP/2 stream #{@id}: #{error.message}" }
      rescue error
        Log.error(exception: error) { "Unhandled exception on HTTP::Handler" }
        if !response.closed? && !response.headers_sent?
          begin
            response.respond_with_status(:internal_server_error)
          rescue client_error : ::HTTP::Server::ClientError
            # The client reset the stream meanwhile.
            Log.debug(exception: client_error.cause) { client_error.message }
          end
        else
          @connection.reset_stream(self, ::Mica::HTTP2::ErrorCode::InternalError)
        end
      end
      finish_response(response)
      response
    end

    # Runs the protocol an extended CONNECT request (RFC 8441) opened, such
    # as a WebSocket, once its handler accepted it with a 2xx and
    # `response.upgrade`: the response's HEADERS go out at once, then
    # *upgrade_handler* reads and writes the stream through a
    # `StreamTunnel` until it returns, and the server's side of the stream
    # ends.
    private def serve_tunnel(upgrade_handler : IO ->) : Nil
      # A CONNECT that ended its side with its HEADERS sends nothing to
      # carry; its response ends as any other.
      body = @request_body
      return unless body
      tunnel = StreamTunnel.new(self, body, @connection.policy.write_timeout)
      @connection.register_tunnel(self, tunnel)
      begin
        # The client waits for the 2xx before it sends a byte.
        send_response_body(Bytes.empty, false)
        upgrade_handler.call(tunnel)
      ensure
        tunnel.close
      end
    end

    # Ends the response if the handler left it open. A response the core
    # refuses to end (an informational status as the final one, say) resets
    # the stream with INTERNAL_ERROR, so the client is never left waiting.
    private def finish_response(response : StreamResponse) : Nil
      response.close unless was_reset?
    rescue error : ::HTTP::Server::ClientError
      Log.debug(exception: error.cause) { error.message }
    rescue error
      Log.error(exception: error) { "HTTP/2 stream #{@id}: the response could not end" }
      @connection.reset_stream(self, ::Mica::HTTP2::ErrorCode::InternalError)
    end

    # Returns `true` for a CONNECT request, such as the extended CONNECT of a
    # WebSocket (RFC 8441): the tunnel it opens lasts as long as the client
    # keeps it open.
    def asks_for_a_tunnel? : Bool
      # The core checked that pseudo-header fields come first.
      @list_of_request_headers.each do |field|
        name = field.name
        break unless name.starts_with?(':')
        return field.value == "CONNECT" if name == ":method"
      end
      false
    end

    # Records the response status and headers as HPACK fields in
    # *list_of_fields*, which it clears first: names in lowercase,
    # connection-specific fields left out, cookies set with
    # `response.cookies` already among *headers*. The list belongs to the
    # response, which reuses it for its next request once the core has
    # encoded these fields.
    def stage_response_headers(status : ::HTTP::Status, headers : ::HTTP::Headers,
                               list_of_fields : Array(::Mica::HPACK::Header) = [] of ::Mica::HPACK::Header) : Nil
      list_of_fields.clear
      list_of_fields << ::Mica::HPACK::Header.new(":status", self.class.status_value(status.code))
      headers.each do |name, list_of_values|
        field_name = self.class.lowercase_name(name)
        next if LIST_OF_HOP_BY_HOP_HEADER_NAMES.includes?(field_name)
        list_of_values.each do |value|
          list_of_fields << ::Mica::HPACK::Header.new(field_name, value)
        end
      end
      @list_of_staged_headers = list_of_fields
    end

    # Returns the `:status` field value of *code*: a shared String for a code
    # from 100 to 599, a new one otherwise.
    def self.status_value(code : Int32) : String
      100 <= code <= 599 ? LIST_OF_STATUS_VALUES[code - 100] : code.to_s
    end

    # Returns `true` when *headers* ask for a 100 (Continue) response before
    # the client sends the body (RFC 9110 section 10.1.1).
    def self.expects_continue?(headers : ::HTTP::Headers) : Bool
      if expectation = headers["Expect"]?
        expectation.compare("100-continue", case_insensitive: true) == 0
      else
        false
      end
    end

    # Returns *name* in lowercase, without copying a name that already is,
    # and as a shared String for a common response field name.
    def self.lowercase_name(name : String) : String
      name.each_byte do |byte|
        if 'A'.ord <= byte <= 'Z'.ord
          return LOWERCASE_NAME_BY_COMMON_NAME[name]? || name.downcase
        end
      end
      name
    end

    # Sends body bytes, waiting while flow control or the outbound queue
    # holds them back; with *stall_timeout*, at most that long without a
    # byte leaving (see `ServeConnection#send_response`).
    def send_response_body(slice : Bytes, ends_stream : Bool, stall_timeout : Time::Span? = nil) : Nil
      @connection.send_response(self, slice, ends_stream, stall_timeout)
    end

    # Ends the response stream, sending the staged headers first when no
    # body bytes have gone out.
    def end_response : Nil
      return if @has_ended_response || @was_reset
      @connection.send_response(self, Bytes.empty, true)
    end

    # Resets this stream with RST_STREAM INTERNAL_ERROR, unless it is
    # already closed; the connection and its other streams carry on.
    def reset_with_internal_error : Nil
      @connection.reset_stream(self, ::Mica::HTTP2::ErrorCode::InternalError)
    end

    # Waits until request body bytes, the body's end or a reset arrive.
    def wait_for_wakeup : Nil
      wakeup = @connection.synchronize { take_wakeup }
      wakeup.receive if wakeup
    end

    # Waits until flow-control window, outbound queue room or a reset
    # arrive.
    def wait_for_send_wakeup : Nil
      wakeup = @connection.synchronize { take_send_wakeup }
      wakeup.receive if wakeup
    end

    # Waits as `wait_for_send_wakeup` does, at most *time_limit*; returns
    # whether it was woken.
    def wait_for_send_wakeup(time_limit : Time::Span) : Bool
      wakeup = @connection.synchronize { take_send_wakeup }
      return true unless wakeup
      select
      when wakeup.receive
        true
      when timeout(time_limit)
        false
      end
    end

    # Wakes the stream's reader (and its writer, until a tunnel opens), or
    # leaves a token for its next wait. Called under the connection's lock.
    protected def wake : Nil
      if wakeup = @wakeup
        select
        when wakeup.send(nil)
        else
        end
      else
        @has_wakeup_token = true
      end
    end

    # Wakes the stream's writer, or leaves a token for its next wait. Called
    # under the connection's lock.
    protected def wake_sender : Nil
      if send_wakeup = @send_wakeup
        select
        when send_wakeup.send(nil)
        else
        end
      else
        wake
      end
    end

    protected def take_staged_headers : Array(::Mica::HPACK::Header)
      list_of_fields = @list_of_staged_headers || [::Mica::HPACK::Header.new(":status", "200")]
      @list_of_staged_headers = nil
      @has_sent_headers = true
      list_of_fields
    end

    protected def tunnel=(@tunnel : StreamTunnel?) : StreamTunnel?
    end

    # Gives the writer its own wakeup, for a tunnel that opened on this
    # stream. Runs under the connection's lock, before the tunnel reaches
    # any other fiber.
    protected def open_send_wakeup : Nil
      @send_wakeup ||= Channel(Nil).new(1)
    end

    # Returns the wakeup to wait on, or nil when a token left before the
    # wait is taken instead. Runs under the connection's lock.
    private def take_wakeup : Channel(Nil)?
      if @has_wakeup_token
        @has_wakeup_token = false
        nil
      else
        @wakeup ||= Channel(Nil).new(1)
      end
    end

    # Returns the wakeup the writer waits on: its own once a tunnel opened,
    # the stream's one wakeup otherwise (see `#take_wakeup`). Runs under the
    # connection's lock.
    private def take_send_wakeup : Channel(Nil)?
      @send_wakeup || take_wakeup
    end

    protected def mark_response_ended : Nil
      @has_ended_response = true
    end

    protected def mark_reset : Nil
      @was_reset = true
      @request_body.try &.mark_aborted
      wake
      wake_sender
    end

    # Builds the request from the header fields the core validated, or
    # returns nil when one is still unusable (a method or path stdlib
    # refuses). Cookie fields, which HTTP/2 may split, are joined with "; "
    # (RFC 9113 section 8.2.3), and `:authority` becomes `Host`.
    private def build_request : ::HTTP::Request?
      method = nil
      path = nil
      authority = nil
      extended_connect_protocol = nil
      list_of_fields = @list_of_request_headers
      # The core checked that pseudo-header fields come first.
      first_regular_index = list_of_fields.size
      list_of_fields.each_with_index do |field, index|
        name = field.name
        unless name.starts_with?(':')
          first_regular_index = index
          break
        end
        case name
        when ":method"    then method = field.value
        when ":path"      then path = field.value
        when ":authority" then authority = field.value
        when ":protocol"  then extended_connect_protocol = field.value
        end
      end
      return nil unless method

      # Stdlib knows HTTP/1.0 and HTTP/1.1 only; the request carries the
      # semantics of HTTP/1.1, which HTTP/2 shares (RFC 9110).
      request = ::HTTP::Request.new(method, path || authority || "/", nil, @request_body, "HTTP/1.1")
      headers = request.headers
      # Crystal 1.20 sets `Content-Length: 0` on a bodiless POST or PUT here;
      # the request carries only the fields the client sent.
      headers.delete("Content-Length")
      list_of_cookies = nil
      (first_regular_index...list_of_fields.size).each do |index|
        field = list_of_fields[index]
        if field.name == "cookie"
          (list_of_cookies ||= [] of String) << field.value
        else
          headers.add(field.name, field.value)
        end
      end
      if authority && !headers.has_key?("Host")
        headers["Host"] = authority
      end
      if list_of_cookies
        headers["Cookie"] = list_of_cookies.size == 1 ? list_of_cookies.first : list_of_cookies.join("; ")
      end
      if (body = @request_body) && self.class.expects_continue?(headers)
        body.expects_continue = true
      end
      request.extended_connect_protocol = extended_connect_protocol
      request.remote_address = @connection.remote_address
      request.local_address = @connection.local_address
      request.peer_presence = Amber::Server::PeerPresence.new(@connection.tcp_socket, self)
      request
    rescue error : ArgumentError
      Log.debug { "HTTP/2 stream #{@id}: #{error.message}" }
      nil
    end
  end
end
