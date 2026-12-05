module Amber::HTTP2
  # One request on an HTTP/2 connection: it turns the request's header
  # fields into an `HTTP::Request`, runs the app's handler on it in its own
  # fiber (`#serve`), and carries the response back to the connection.
  #
  # A stream's handler fiber waits in one place at a time (for request body
  # bytes, or for flow-control window or room in the outbound queue), so one
  # wakeup channel serves it. A wakeup is a token: one sent before the fiber
  # waits is kept, so none is lost, and a spurious one only makes the fiber
  # check again. A reset, an abort or the end of `#serve` closes the
  # channel, which wakes every waiter, a handler and any fiber it started
  # alike.
  class Stream
    # The connection-specific header fields RFC 9113 section 8.2.2 forbids
    # in HTTP/2; a response drops them.
    LIST_OF_HOP_BY_HOP_HEADER_NAMES = {"connection", "keep-alive", "proxy-connection", "transfer-encoding", "upgrade"}

    getter id : Int32
    getter request_body : RequestBody?
    getter? was_reset = false
    getter? has_sent_headers = false
    getter? has_ended_response = false

    @wakeup = Channel(Nil).new(1)
    @list_of_staged_headers : Array(::Mica::HPACK::Header)? = nil

    def initialize(@connection : ServeConnection, @id : Int32, @list_of_request_headers : Array(::Mica::HPACK::Header), has_body : Bool)
      @request_body = has_body ? RequestBody.new(@connection, self) : nil
    end

    # Runs *handler* on this stream's request, then ends the response and
    # releases the stream. Called in the stream's own fiber.
    #
    # The response is held here from the moment it is taken, so its lease is
    # released on every path: a clean finish, a client RST_STREAM, an
    # exception after headers, a connection abort, and an error between the
    # take and the handler. The wakeup channel closes at the end, so every
    # fiber still waiting on the stream wakes (design AC12, section 3.5).
    # collar: none, runs only in a live connection's stream fiber; every finish path is driven by request_slot_http2_fuzz_spec.cr
    def serve(handler : ::HTTP::Handler) : Nil
      request = build_request
      unless request
        @connection.reset_stream(self, ::Mica::HTTP2::ErrorCode::ProtocolError)
        return
      end
      response = @connection.take_response(self)
      run_handler(handler, request, response)
    ensure
      @connection.give_back_response(response) if response
      @connection.release_stream(self)
      close_wakeup
    end

    # collar: none, called only by #serve; see request_slot_http2_fuzz_spec.cr
    private def run_handler(handler : ::HTTP::Handler, request : ::HTTP::Request, response : StreamResponse) : Nil
      context = ::HTTP::Server::Context.new(request, response)
      begin
        handler.call(context)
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

    # Ends the response if the handler left it open. A response the core
    # refuses to end (an informational status as the final one, say) resets
    # the stream with INTERNAL_ERROR, so the client is never left waiting.
    #
    # When a fiber the handler started is still running a call on the
    # output (waiting on flow control, say), the end does not wait behind
    # it: the stream is reset with INTERNAL_ERROR, so the client learns the
    # response failed instead of reading a short body as complete, and
    # that fiber's call fails when it next sends.
    # collar: none, called only by #serve; the two-waiter finish and reset cases of request_slot_http2_fuzz_spec.cr drive it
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

    # Records the response status and headers as HPACK fields: names in
    # lowercase, connection-specific fields left out, cookies set with
    # `response.cookies` already among *headers*.
    def stage_response_headers(status : ::HTTP::Status, headers : ::HTTP::Headers) : Nil
      list_of_fields = Array(::Mica::HPACK::Header).new(headers.size + 1)
      list_of_fields << ::Mica::HPACK::Header.new(":status", status.code.to_s)
      headers.each do |name, list_of_values|
        field_name = self.class.lowercase_name(name)
        next if LIST_OF_HOP_BY_HOP_HEADER_NAMES.includes?(field_name)
        list_of_values.each do |value|
          list_of_fields << ::Mica::HPACK::Header.new(field_name, value)
        end
      end
      @list_of_staged_headers = list_of_fields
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

    # Returns *name* in lowercase, without copying a name that already is.
    def self.lowercase_name(name : String) : String
      name.each_byte do |byte|
        return name.downcase if 'A'.ord <= byte <= 'Z'.ord
      end
      name
    end

    # Sends body bytes, waiting while flow control or the outbound queue
    # holds them back.
    def send_response_body(slice : Bytes, ends_stream : Bool) : Nil
      @connection.send_response(self, slice, ends_stream)
    end

    # Ends the response stream, sending the staged headers first when no
    # body bytes have gone out.
    def end_response : Nil
      return if @has_ended_response || @was_reset
      @connection.send_response(self, Bytes.empty, true)
    end

    # Waits until the connection wakes this stream. Raises
    # `StreamClosedError` once the stream was reset, aborted or finished.
    # collar: none, waits only inside a live connection; the two-waiter reset and finish cases of request_slot_http2_fuzz_spec.cr drive it
    def wait_for_wakeup : Nil
      @wakeup.receive
    rescue Channel::ClosedError
      raise StreamClosedError.new("HTTP/2 stream #{@id} is closed")
    end

    # Wakes the stream's handler fiber, or leaves a token for its next wait.
    # collar: none, internal to a live connection; driven by request_slot_http2_fuzz_spec.cr
    protected def wake : Nil
      select
      when @wakeup.send(nil)
      else
      end
    rescue Channel::ClosedError
      # The stream is over; its waiters already woke when the channel closed.
    end

    # Wakes every fiber waiting on this stream, now and later: each raises
    # `StreamClosedError` from `#wait_for_wakeup`.
    protected def close_wakeup : Nil
      @wakeup.close
    end

    protected def take_staged_headers : Array(::Mica::HPACK::Header)
      list_of_fields = @list_of_staged_headers || [::Mica::HPACK::Header.new(":status", "200")]
      @list_of_staged_headers = nil
      @has_sent_headers = true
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

    # Builds the request from the header fields the core validated, or
    # returns nil when one is still unusable (a method or path stdlib
    # refuses). Cookie fields, which HTTP/2 may split, are joined with "; "
    # (RFC 9113 section 8.2.3), and `:authority` becomes `Host`.
    private def build_request : ::HTTP::Request?
      method = nil
      path = nil
      authority = nil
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
      request.remote_address = @connection.remote_address
      request.local_address = @connection.local_address
      request
    rescue error : ArgumentError
      Log.debug { "HTTP/2 stream #{@id}: #{error.message}" }
      nil
    end
  end
end
