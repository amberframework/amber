require "../support/field_list"
require "../server/request_server_body"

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
  # lost, and a spurious one only makes the fiber check again. The one
  # wakeup is made at the stream's first wait, which most streams never
  # reach. A reset, an abort or the end of `#serve` closes both, which
  # wakes every waiter, a handler and any fiber it started alike.
  class Stream
    # The connection-specific header fields RFC 9113 section 8.2.2 forbids
    # in HTTP/2; a response drops them.
    # RFC 9113 §8.2.2 permits TE: trailers only on requests.
    LIST_OF_HOP_BY_HOP_HEADER_NAMES = {"connection", "keep-alive", "proxy-connection", "te", "transfer-encoding", "upgrade"}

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
    # Whether the request's `:method` is HEAD: its response carries no
    # content (RFC 9110 section 9.3.2), so its output drops every body byte.
    getter? answers_head = false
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
    # Set, under the connection's lock, once a reset, an abort or the end
    # of `#serve` closed the wakeups for good.
    @is_wakeup_closed = false
    @list_of_staged_headers : Array(::Mica::HPACK::Header)? = nil
    # The request's header fields as the core decoded them; nil once the
    # stream gave the list back to the core for the next header block
    # (`#take_list_of_request_headers`).
    @list_of_request_headers : Array(::Mica::HPACK::Header)?

    def initialize(@connection : ServeConnection, @id : Int32, list_of_request_headers : Array(::Mica::HPACK::Header), has_body : Bool)
      @list_of_request_headers = list_of_request_headers
      @request_body = has_body ? RequestBody.new(@connection, self) : nil
    end

    # Runs *handler* on this stream's request, then ends the response and
    # releases the stream. Called in the stream's own fiber, or in the
    # reader's for a lone request the connection serves inline.
    #
    # The response is held here from the moment it is taken, so its lease is
    # released on every path: a clean finish, a client RST_STREAM, an
    # exception after headers, a connection abort, an error between the
    # take and the handler, and the hand-off to a tunnel. The wakeups close
    # at the end, so every fiber still waiting on the stream wakes (design
    # AC12, section 3.5).
    # collar: none, runs only in a live connection's stream fiber; every finish path is driven by request_slot_http2_fuzz_spec.cr, the tunnel hand-off by websocket_over_http2_spec.cr
    def serve(handler : ::HTTP::Handler) : Nil
      request = build_request
      unless request
        @connection.reset_stream(self, ::Mica::HTTP2::ErrorCode::ProtocolError)
        return
      end
      response = @connection.take_response(self)
      run_handler(handler, request, response)
    ensure
      # Only the output of a response that closed is reused: one the
      # handler left open (a reset stream, say) goes to the collector.
      @connection.finish_stream(self, response, keeps_output: response ? response.closed? : false)
    end

    # collar: none, called only by #serve; see request_slot_http2_fuzz_spec.cr and websocket_over_http2_spec.cr
    private def run_handler(handler : ::HTTP::Handler, request : ::HTTP::Request, response : StreamResponse) : Nil
      context = ::HTTP::Server::Context.new(request, response)
      begin
        handler.call(context)
        # Read once: a handler set later, by a fiber kept from the request,
        # is never used, and once the response retires the setter raises.
        upgrade_handler = response.upgrade_handler
        body = @request_body
        # A CONNECT that ended its side with its HEADERS sends nothing to
        # carry; its response ends as any other.
        if upgrade_handler && body && request.extended_connect_protocol && response.status.success?
          hand_off_to_tunnel(upgrade_handler, body, response)
        end
      rescue error : ::HTTP::Server::ClientError
        Log.debug(exception: error.cause) { error.message }
      rescue error : StreamClosedError
        Log.debug { "HTTP/2 stream #{@id}: #{error.message}" }
      rescue error
        Log.error(exception: error) { "Unhandled exception on HTTP::Handler" }
        if !response.closed? && !response.headers_sent?
          begin
            # Not while a fiber the handler started is still writing; the
            # stream then ends in `#finish_response`.
            response.close_unless_busy_with { response.respond_with_status(:internal_server_error) }
          rescue client_error : ::HTTP::Server::ClientError
            # The client reset the stream meanwhile.
            Log.debug(exception: client_error.cause) { client_error.message }
          end
        else
          @connection.reset_stream(self, ::Mica::HTTP2::ErrorCode::InternalError)
        end
      end
      finish_response(response)
    end

    # Runs the protocol an extended CONNECT request (RFC 8441) opened, such
    # as a WebSocket, once its handler accepted it with a 2xx and
    # `response.upgrade`. The response retires first, as an HTTP/1.1
    # response does before its upgrade handler takes the connection (design
    # S4a and S5a): a response or output kept by the handler writes nowhere
    # from then on, and when a write of the response is still in flight the
    # stream is reset instead of opening the tunnel, so no byte of the
    # response can land among the tunnel's. Then the response's HEADERS go
    # out, *upgrade_handler* reads and writes the stream through a
    # `StreamTunnel` until it returns, and the server's side of the stream
    # ends; the tunnel is closed for good on every path.
    # collar: none, called only by #run_handler inside #serve; the S4a and S5a cases of websocket_over_http2_spec.cr drive it
    private def hand_off_to_tunnel(upgrade_handler : IO ->, body : RequestBody, response : StreamResponse) : Nil
      # The tunnel writes no response: its output goes back to the server's
      # pool now, not to the connection as a spare it would keep for hours.
      unless @connection.give_back_response_before_tunnel(response)
        @connection.reset_stream(self, ::Mica::HTTP2::ErrorCode::InternalError)
        return
      end
      tunnel = StreamTunnel.new(self, body, @connection.write_right, @connection.policy.write_timeout)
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
    #
    # When a fiber the handler started is still running a call on the
    # output (waiting on flow control, say), the end does not wait behind
    # it: the stream is reset with INTERNAL_ERROR, so the client learns the
    # response failed instead of reading a short body as complete, and
    # that fiber's call fails when it next sends.
    # collar: none, called only by #serve; the two-waiter finish and reset cases of request_slot_http2_fuzz_spec.cr drive it, and response_body_limits_spec.cr's "server's own close carries byte n + 1" case drives the refusal it logs
    private def finish_response(response : StreamResponse) : Nil
      return if was_reset?
      return if response.close_unless_busy
      # Another fiber is still writing this response, so its bytes may be
      # buffered or unsent. Ending the stream would hand the client a body
      # that looks complete but is short; a reset tells it the response
      # failed, as closing the connection does on HTTP/1.1.
      @connection.reset_stream(self, ::Mica::HTTP2::ErrorCode::InternalError)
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
      list_of_fields = @list_of_request_headers
      return false unless list_of_fields
      # The core checked that pseudo-header fields come first.
      list_of_fields.each do |field|
        name = field.name
        break unless name.starts_with?(':')
        return field.value == "CONNECT" if name == ":method"
      end
      false
    end

    # Records the response status and headers as HPACK fields in
    # *list_of_fields*, which it clears first: names in lowercase,
    # connection-specific fields (the fixed list and every field named in
    # `Connection`) left out, cookies set with
    # `response.cookies` already among *headers*. The list belongs to the
    # response's output, which reuses it only once the core has encoded
    # these fields (see `StreamResponse::PooledStreamOutput#stage_headers`).
    # collar: none, called by the response output when it stages headers; dual_protocol_server_spec.cr drives it through h2c responses (the §8.2.2 rows)
    def stage_response_headers(status : ::HTTP::Status, headers : ::HTTP::Headers,
                               list_of_fields : Array(::Mica::HPACK::Header) = [] of ::Mica::HPACK::Header) : Nil
      list_of_fields.clear
      list_of_fields << ::Mica::HPACK::Header.new(":status", self.class.status_value(status.code))
      # RFC 9110 §7.6.1: a field the handler named in `Connection` is
      # connection-specific too, so HTTP/2 leaves it out (RFC 9113 §8.2.2).
      connection = headers["Connection"]?
      headers.each do |name, list_of_values|
        field_name = self.class.lowercase_name(name)
        next if LIST_OF_HOP_BY_HOP_HEADER_NAMES.includes?(field_name)
        next if connection && Amber::Support::FieldList.lists?(connection, field_name)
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

    # Writes *head* and *payload* to the socket as one DATA frame at once,
    # when nothing (flow control, queued frames, another writer) holds them
    # back, and returns `true`; otherwise sends nothing and returns `false`
    # (see `ServeConnection#send_frame_directly`).
    def send_frame_directly(head : Bytes, payload : Bytes) : Bool
      @connection.send_frame_directly(self, head, payload)
    end

    # Writes what the connection queued while this stream's tunnel held the
    # right to write (see `ServeConnection#write_outbound`).
    # collar: none, needs a live connection; tunnel_send_credit_spec.cr drives it
    protected def write_queued_frames : Nil
      @connection.write_outbound
    end

    # Closes the connection after a write of this stream's tunnel failed
    # with *error* (see `ServeConnection#close_after_failed_write`).
    # collar: none, needs a live connection; tunnel_send_credit_spec.cr drives it
    protected def close_connection_after_failed_write(error : Exception) : Nil
      @connection.close_after_failed_write(error)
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
    # Raises `StreamClosedError` once the stream was reset, aborted or
    # finished.
    # collar: none, waits only inside a live connection; the two-waiter reset and finish cases of request_slot_http2_fuzz_spec.cr and stream_wakeup_spec.cr drive it
    def wait_for_wakeup : Nil
      wakeup = @connection.synchronize { take_wakeup }
      wakeup.receive if wakeup
    rescue Channel::ClosedError
      raise_closed
    end

    # Waits until flow-control window, outbound queue room or a reset
    # arrive. Raises `StreamClosedError` once the stream was reset, aborted
    # or finished.
    # collar: none, waits only inside a live connection; the two-waiter reset and finish cases of request_slot_http2_fuzz_spec.cr and stream_wakeup_spec.cr drive it
    def wait_for_send_wakeup : Nil
      wakeup = @connection.synchronize { take_send_wakeup }
      wakeup.receive if wakeup
    rescue Channel::ClosedError
      raise_closed
    end

    # Waits as `wait_for_send_wakeup` does, at most *time_limit*; returns
    # whether it was woken.
    # collar: none, waits only inside a live connection; the tunnel stall cases of websocket_over_http2_spec.cr drive it
    def wait_for_send_wakeup(time_limit : Time::Span) : Bool
      wakeup = @connection.synchronize { take_send_wakeup }
      return true unless wakeup
      select
      when wakeup.receive
        true
      when timeout(time_limit)
        false
      end
    rescue Channel::ClosedError
      raise_closed
    end

    # collar: none, raises for the waits only; the close cases of stream_wakeup_spec.cr drive it
    private def raise_closed : NoReturn
      raise StreamClosedError.new("HTTP/2 stream #{@id} is closed")
    end

    # Wakes the stream's reader (and its writer, until a tunnel opens), or
    # leaves a token for its next wait. Called under the connection's lock.
    # collar: none, internal to a live connection; driven by stream_wakeup_spec.cr and request_slot_http2_fuzz_spec.cr
    protected def wake : Nil
      return if @is_wakeup_closed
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
    # collar: none, internal to a live connection; driven by stream_wakeup_spec.cr and websocket_over_http2_spec.cr
    protected def wake_sender : Nil
      return if @is_wakeup_closed
      if send_wakeup = @send_wakeup
        select
        when send_wakeup.send(nil)
        else
        end
      else
        wake
      end
    end

    # Wakes every fiber waiting on this stream, reader and writer, now and
    # later: each raises `StreamClosedError` from its wait. Called under
    # the connection's lock.
    # collar: none, internal to a live connection; the close cases of stream_wakeup_spec.cr and the two-waiter cases of request_slot_http2_fuzz_spec.cr drive it
    protected def close_wakeup : Nil
      return if @is_wakeup_closed
      @is_wakeup_closed = true
      @wakeup.try &.close
      @send_wakeup.try &.close
    end

    # Whether *list_of_fields* is this stream's staged response header
    # list, not yet taken for sending (see `#take_staged_headers`). Taken
    # under the connection's lock, where the list is taken and encoded.
    protected def holds_staged_headers?(list_of_fields : Array(::Mica::HPACK::Header)) : Bool
      @connection.synchronize { @list_of_staged_headers.same?(list_of_fields) }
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
    # collar: none, internal to the waits; stream_wakeup_spec.cr drives it
    private def take_wakeup : Channel(Nil)?
      raise_closed if @is_wakeup_closed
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
    # collar: none, internal to the waits; stream_wakeup_spec.cr drives it
    private def take_send_wakeup : Channel(Nil)?
      raise_closed if @is_wakeup_closed
      @send_wakeup || take_wakeup
    end

    # Takes the request's header fields from the stream, once its handler is
    # done (the request was built from them long before), so the connection
    # can give the list back to the core (`Mica::HTTP2::Connection#give_back_header_list`).
    # Returns nil when it was taken already. Runs under the connection's lock.
    protected def take_list_of_request_headers : Array(::Mica::HPACK::Header)?
      list_of_fields = @list_of_request_headers
      @list_of_request_headers = nil
      list_of_fields
    end

    protected def mark_response_ended : Nil
      @has_ended_response = true
    end

    protected def mark_reset : Nil
      @was_reset = true
      @request_body.try &.mark_aborted
      close_wakeup
    end

    # Adds *field* to *headers*. A field the core marked
    # `Mica::HPACK::Header#fits_http1_field_syntax?` (most are: every
    # static-table field, and each literal the decoder checked as it read
    # it) is added without `HTTP::Headers#add` checking its bytes again;
    # any other is added by `#add`, which refuses the bytes HTTP/1.1 does.
    private def add_request_field(headers : ::HTTP::Headers, field : ::Mica::HPACK::Header) : Nil
      if field.fits_http1_field_syntax?
        headers.add_field_checked_by_http2_core(field.name, field.value)
      else
        headers.add(field.name, field.value)
      end
    end

    # Builds the request from the header fields the core validated, or
    # returns nil when one is still unusable (a method or path stdlib
    # refuses). Cookie fields, which HTTP/2 may split, are joined with "; "
    # (RFC 9113 section 8.2.3), and `:authority` becomes `Host`. Records
    # whether the method is HEAD (`#answers_head?`).
    # collar: none, private, called only by #serve in a live connection; every HTTP/2 request spec drives it, the HEAD and GET cases of response_body_limits_spec.cr its `answers_head` flag
    private def build_request : ::HTTP::Request?
      method = nil
      path = nil
      authority = nil
      authority_field_fits_http1_syntax = false
      extended_connect_protocol = nil
      list_of_fields = @list_of_request_headers
      return nil unless list_of_fields
      # The core checked that pseudo-header fields come first.
      first_regular_index = list_of_fields.size
      list_of_fields.each_with_index do |field, index|
        name = field.name
        unless name.starts_with?(':')
          first_regular_index = index
          break
        end
        case name
        when ":method" then method = field.value
        when ":path"   then path = field.value
        when ":authority"
          authority = field.value
          authority_field_fits_http1_syntax = field.fits_http1_field_syntax?
        when ":protocol" then extended_connect_protocol = field.value
        end
      end
      return nil unless method
      @answers_head = method == "HEAD"

      # Stdlib knows HTTP/1.0 and HTTP/1.1 only; the request carries the
      # semantics of HTTP/1.1, which HTTP/2 shares (RFC 9110).
      resource = path || authority || "/"
      # Crystal 1.22's `HTTP::Request.new` refuses a method that is not a
      # token or a target with a byte outside 0x21 to 0x7E; this brings the
      # same refusal to Crystal 1.20 and 1.21 (#2034).
      ::HTTP::Request.check_request_line_bytes(method, resource)
      request = ::HTTP::Request.new(method, resource, nil, @request_body, "HTTP/1.1")
      headers = request.headers
      # Crystal 1.20 sets `Content-Length: 0` on a bodiless POST or PUT here;
      # the request carries only the fields the client sent.
      headers.delete("Content-Length") unless headers.empty?
      list_of_cookies = nil
      # HTTP/2 field names are lowercase (the core refused any other), so
      # `host` and `expect` are found by an exact compare here, not by a
      # case-insensitive lookup in the headers afterward.
      has_host_field = false
      expectation = nil
      expect_field_count = 0
      (first_regular_index...list_of_fields.size).each do |index|
        field = list_of_fields[index]
        name = field.name
        if name == "cookie"
          (list_of_cookies ||= [] of String) << field.value
          next
        end
        add_request_field(headers, field)
        has_host_field = true if name == "host"
        if name == "expect"
          expectation = field.value
          expect_field_count += 1
        end
      end
      if authority && !has_host_field
        if authority_field_fits_http1_syntax
          headers.add_field_checked_by_http2_core("Host", authority)
        else
          headers["Host"] = authority
        end
      end
      if list_of_cookies
        headers["Cookie"] = list_of_cookies.size == 1 ? list_of_cookies.first : list_of_cookies.join("; ")
      end
      # A repeated `expect` reads as its values joined, which is not
      # "100-continue", as on HTTP/1.1 (`HTTP.expect_continue?`).
      if (body = @request_body) && expect_field_count == 1 && expectation &&
         expectation.compare("100-continue", case_insensitive: true) == 0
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
