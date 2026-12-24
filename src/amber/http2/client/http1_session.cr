module Amber::HTTP2
  class Client
    # One HTTP/1.1 connection of a `Client`: a TLS connection whose server
    # picked `http/1.1` (or nothing) in ALPN, or a plaintext connection the
    # client was not asked to speak h2c on. Requests use stdlib's HTTP/1.1
    # codec (`HTTP::Request#to_io` and `HTTP::Client::Response.from_io?`),
    # one at a time, and the connection is kept alive between them as the
    # server allows.
    #
    # A session belongs to one request at a time: the client takes it from
    # its idle list (or opens a new one) and gives it back once the request
    # is done, so no lock is held while the caller reads the response, and a
    # request made meanwhile, even from inside the caller's block, gets a
    # connection of its own (up to `Client#max_http1_connections`).
    class HTTP1Session
      # The `Client#close` count when the session was opened; a session that
      # a `close` overtook is closed instead of kept.
      getter generation : Int32

      # The most interim (1xx) responses one request may receive before its
      # final response; one more raises `InvalidResponseError`. The same
      # bound as Go's HTTP client (`max1xxResponses` in net/http). RFC 9110
      # section 15.2 sets no number; the bound keeps a server from holding a
      # request on an endless stream of 1xx heads.
      MAX_INTERIM_RESPONSES = 5

      # The optional whitespace around a field value: SP and HTAB (RFC 9110
      # section 5.6.3).
      private FIELD_VALUE_WHITESPACE = " \t"

      # The fields this client reads to decide: how the body after a header
      # section is framed (RFC 9112 section 6.3), and whether the connection
      # is kept after it (RFC 9112 section 9.6).
      private LIST_OF_DECIDING_FIELD_NAMES = {"Transfer-Encoding", "Content-Length", "Connection"}

      # The most bytes one status line may take, CRLF included. RFC 9112
      # section 4 sets no limit; a longer line raises `InvalidResponseError`
      # after at most this many bytes are read.
      STATUS_LINE_MAX_BYTES = 4096_u16

      # False once the session may serve no more requests.
      @is_usable = Atomic(Bool).new(true)
      # False once the socket is closed; swapped, so one closer closes it.
      @is_open = Atomic(Bool).new(true)
      @exchange_count = 0
      # When the session last went back to the client's idle list.
      @idle_since : Time::Instant? = nil
      # `UpstreamSocket#count_of_bytes_written` when the current request
      # began.
      @count_of_bytes_written_before_request = 0_i64

      # *tcp_socket* is the TCP connection under *socket* (the same object
      # in plaintext); `close` and `shut_down` act on it directly, which
      # wakes a read or write in flight.
      #
      # *write_timeout* bounds each write to a server that takes no bytes
      # when no request clock applies. The client passes its PING timeout,
      # the same bound its HTTP/2 connections give a silent server, so both
      # protocols give up on a stalled server alike.
      def initialize(@socket : IO, @tcp_socket : UpstreamSocket, @generation : Int32, write_timeout : Time::Span)
        socket = @socket
        socket.write_timeout = write_timeout if socket.responds_to?(:write_timeout=)
      end

      # Whether another request may use this connection.
      def usable? : Bool
        @is_usable.get
      end

      # Whether the session speaks HTTP/1.1 straight on the TCP connection.
      def plaintext? : Bool
        @socket.same?(@tcp_socket)
      end

      # Bytes of the current request the kernel accepted, counted below the
      # socket's write buffer (`UpstreamSocket#count_of_bytes_written`).
      def count_of_request_bytes_written : Int64
        @tcp_socket.count_of_bytes_written - @count_of_bytes_written_before_request
      end

      # Returns whether *request* may be sent again on a new connection after a
      # reused one failed: it has no body, and its method is safe or it carries
      # an idempotency key. The same rule as `HTTP::Request#replayable?`, which
      # Crystal 1.20 lacks.
      def self.replayable?(request : ::HTTP::Request) : Bool
        request.body.nil? && idempotent?(request)
      end

      # Returns whether sending *request* twice has the effect of sending it
      # once: GET, HEAD, OPTIONS and TRACE, or any request carrying an
      # `Idempotency-Key` or `X-Idempotency-Key` field (Go's `isReplayable`).
      def self.idempotent?(request : ::HTTP::Request) : Bool
        request.request_line_method.in?("GET", "HEAD", "OPTIONS", "TRACE") ||
          request.headers.has_key?("Idempotency-Key") || request.headers.has_key?("X-Idempotency-Key")
      end

      # Sends *request* and returns the final response head: status, header
      # fields, and the coded body still to read from `body_io`. Interim
      # (1xx) heads before it are read and dropped, up to
      # `MAX_INTERIM_RESPONSES` (one more raises `InvalidResponseError`); a
      # 101 Switching Protocols is returned as the response. Every read
      # and write, the body's included, is bounded by *clock*: the head
      # reads by its response head timeout, the body reads by its body read
      # timeout.
      #
      # Any failure closes the session, whatever its class, so a connection
      # in an unknown state is never kept. A connection that served earlier
      # requests may have been closed by the server meanwhile. When a reused
      # connection fails before any response byte arrived, and
      # *can_send_body_again* (the client can send the body once more), this
      # raises `UnusableConnectionError` so the client sends the request
      # again on a new connection, if:
      #
      # - the request is idempotent (`HTTP1Session.idempotent?`), or
      # - the connection accepted no byte of it: the first write(2) failed
      #   with `EPIPE` or `ECONNRESET` (`count_of_request_bytes_written`).
      #   Once any byte was accepted, a POST is never sent again: the server
      #   may have acted on it.
      #
      # A wait the clock does not allow raises `TimeoutError`, never retried;
      # a response head it cannot read, `InvalidResponseError`; any other
      # transport failure, `ConnectionLostError`. Anything else (a request
      # body that does not match its `Content-Length`, for one) is raised as
      # it is.
      def send_request(request : ::HTTP::Request, clock : RequestClock, *, can_send_body_again : Bool = false) : ::HTTP::Client::Response
        raise UnusableConnectionError.new("The HTTP/1.1 connection is closed") unless usable?
        is_reused = @exchange_count > 0
        @exchange_count += 1
        @idle_since = nil
        @count_of_bytes_written_before_request = @tcp_socket.count_of_bytes_written
        clocked_io = ClockedIO.new(@socket, clock)
        begin
          request.to_io(clocked_io)
          clocked_io.flush
        rescue error
          close
          raise failure_while_sending(error, request, is_reused && can_send_body_again)
        end
        response = begin
          read_final_response_head(clocked_io, request)
        rescue error
          close
          raise failure_while_reading(error, request, is_reused && can_send_body_again && !clocked_io.has_received_response_bytes?)
        end
        unless response
          failure = head_cut_off("The server closed the HTTP/1.1 connection before it answered")
          close
          if is_reused && can_send_body_again && !clocked_io.has_received_response_bytes? && self.class.idempotent?(request)
            raise UnusableConnectionError.new("The server had closed the reused HTTP/1.1 connection")
          end
          raise failure
        end
        # The head is in: each read of the body from here on takes the body
        # read timeout as its bound.
        clocked_io.reading_phase = RequestClock::Phase::ReadingBody
        response
      end

      # Reads response heads from *io* until the final one and returns it,
      # or `nil` when the connection ended before any byte of a response.
      # A head the connection ends inside raises `ConnectionLostError`,
      # with a message that says what had arrived: part of a status line,
      # an interim response with no final one after it, or part of a header
      # section
      # (docs/decisions/0081-a-response-head-cut-off-by-the-server-is-a-lost-connection.md).
      # A header section that cannot be read raises, as
      # `#read_header_section` describes. An interim response (1xx other
      # than 101, such as 100 Continue or 103 Early
      # Hints) carries no body and is followed by the final response on the
      # same connection (RFC 9110 section 15.2), so it is read and dropped. A
      # 101 Switching Protocols is returned as it is: the connection speaks
      # another protocol after it. More than `MAX_INTERIM_RESPONSES` interim
      # responses for one request, or a status line longer than
      # `STATUS_LINE_MAX_BYTES`, raise `InvalidResponseError`.
      private def read_final_response_head(io : ClockedIO, request : ::HTTP::Request) : ::HTTP::Client::Response?
        count_of_interim_responses = 0
        loop do
          raw_status_line = io.gets(STATUS_LINE_MAX_BYTES, chomp: false)
          unless raw_status_line
            return nil if count_of_interim_responses == 0
            raise head_cut_off("The server closed the HTTP/1.1 connection after an interim response and before its final response")
          end
          unless raw_status_line.ends_with?('\n')
            # A line that fills the limit without ending is refused whole; read
            # in pieces, its tail would pass for the header section.
            if raw_status_line.bytesize >= STATUS_LINE_MAX_BYTES
              raise InvalidResponseError.new("The HTTP/1.1 status line is longer than #{STATUS_LINE_MAX_BYTES} bytes")
            end
            # A shorter line without its LF ends where the input does: what
            # arrived of it is not judged.
            raise head_cut_off("The server closed the HTTP/1.1 connection before its response's status line ended")
          end
          status_line = raw_status_line.chomp
          pieces = status_line.split(3)
          raise InvalidResponseError.new("The HTTP/1.1 status line is malformed: #{status_line.inspect}") if pieces.size < 2
          http_version = pieces[0]
          unless ::HTTP::SUPPORTED_VERSIONS.includes?(http_version)
            raise InvalidResponseError.new("The HTTP/1.1 response has an unsupported version: #{http_version.inspect}")
          end
          status_code = pieces[1].to_i?
          unless status_code && 100 <= status_code < 1000
            raise InvalidResponseError.new("The HTTP/1.1 status code is invalid: #{pieces[1].inspect}")
          end
          status = ::HTTP::Status.new(status_code)
          status_message = pieces[2]?.try(&.chomp) || ""

          if interim?(status)
            count_of_interim_responses += 1
            if count_of_interim_responses > MAX_INTERIM_RESPONSES
              raise InvalidResponseError.new("The server sent more than #{MAX_INTERIM_RESPONSES} interim (1xx) responses before its final response")
            end
            # An interim response ends at its header section, whatever its
            # header fields say (RFC 9112 section 6.3), so its fields are
            # read with no body.
            read_header_section(io, ::HTTP::BodyType::Prohibited, "interim response") { }
            next
          end

          # The final response, read as `HTTP::Client::Response.from_io?` reads it.
          body_type = ::HTTP::BodyType::OnDemand
          body_type = ::HTTP::BodyType::Mandatory if ::HTTP::Client::Response.mandatory_body?(status)
          body_type = ::HTTP::BodyType::Prohibited if request.ignore_body?
          read_header_section(io, body_type, "response") do |headers, body|
            return ::HTTP::Client::Response.new(status, nil, headers, status_message, http_version, body)
          end
        end
      end

      # Reads one header section from *io* and yields its fields and the
      # reader of the body after it. *message_name* names the message in the
      # errors: "response" or "interim response".
      #
      # Raises `InvalidResponseError` for a complete line that is no header
      # field (a field name that is no token, a line folded onto the next
      # one, a value with a control byte other than HTAB), for a section
      # past the stdlib parser's limit, for a `Transfer-Encoding` other
      # than the one coding `chunked`, in any letter case, and for a
      # `Content-Length` that is no decimal number within `UInt64`. Raises
      # `ConnectionLostError` when the connection ended before the empty
      # line that ends the section
      # (docs/decisions/0081-a-response-head-cut-off-by-the-server-is-a-lost-connection.md).
      #
      # The limit is `HTTP::MAX_HEADERS_SIZE`, 16,384 bytes of fields as the
      # parser counts them: a line that one read holds whole counts with its
      # line end, a line that spans reads counts without it and needs one
      # byte of the limit left over, and the empty line at the end needs one
      # more when its CR and LF come in separate reads. A section in one
      # read is therefore read up to 16,384 bytes, and the longest one the
      # parser takes is 32,765 bytes: 8,190 fields of two bytes and one of
      # three, every line spanning reads.
      #
      # Crystal 1.22.1's parser also skips a VT, FF or CR at the start of a
      # field value, where 1.22.3's raises for it
      # (docs/contributing/defect-patterns.md, "stdlib parser version drift").
      private def read_header_section(io : ClockedIO, body_type : ::HTTP::BodyType, message_name : String, & : ::HTTP::Headers, IO? ->) : Nil
        # The parser reads the fields alone: it takes `Transfer-Encoding` in
        # lowercase only, so `#body_reader` chooses the body's reader.
        ::HTTP.parse_headers_and_body(io, body_type: ::HTTP::BodyType::Prohibited, decompress: false) do |headers, _|
          # The parser drops the whitespace before a field value and keeps
          # the whitespace after it. The fields this client decides by are
          # stored without it here, once, so `#body_reader`, the stdlib's
          # `keep_alive?` (which compares the whole `Connection` value up
          # to Crystal 1.22.2) and the caller read the same value.
          LIST_OF_DECIDING_FIELD_NAMES.each { |field_name| store_without_surrounding_whitespace(headers, field_name) }
          yield headers, body_reader(io, headers, body_type, message_name)
          return
        end
        # The parser reads no further than the line it refuses, so it meets the
        # end of the input only when that line, or the next one, is cut off.
        if io.has_reached_the_end?
          raise head_cut_off("The server closed the HTTP/1.1 connection before its #{message_name}'s header section ended")
        end
        raise InvalidResponseError.new("The HTTP/1.1 #{message_name}'s header section is malformed")
      end

      # Stores each value of the field *field_name* in *headers* without the
      # spaces and tabs around it, which are no part of a field value
      # (RFC 9110 section 5.5). Headers that hold no such padded value are
      # left as they are.
      private def store_without_surrounding_whitespace(headers : ::HTTP::Headers, field_name : String) : Nil
        list_of_values = headers.get?(field_name)
        return unless list_of_values
        return unless list_of_values.any? { |value| value.strip(FIELD_VALUE_WHITESPACE).bytesize != value.bytesize }
        headers[field_name] = list_of_values.map(&.strip(FIELD_VALUE_WHITESPACE))
      end

      # The reader of the body that follows *headers* on *io*, or `nil` for
      # a message without one, chosen as `HTTP.parse_headers_and_body`
      # chooses it (RFC 9112 section 6.3), except that the coding name
      # `chunked` is read in any letter case (RFC 9112 section 7). A
      # `Transfer-Encoding` with any other value, the empty one included,
      # raises `InvalidResponseError`: its last coding is not `chunked`, so
      # the body's end is not marked (RFC 9112 section 6.3, item 4). The
      # values are read as `#read_header_section` stored them, without the
      # spaces and tabs around them.
      private def body_reader(io : ClockedIO, headers : ::HTTP::Headers, body_type : ::HTTP::BodyType, message_name : String) : IO?
        return nil if body_type.prohibited?
        if transfer_encoding = headers["Transfer-Encoding"]?
          unless Amber::Support::FieldList.same_token?(transfer_encoding.to_slice, "chunked")
            raise InvalidResponseError.new("The HTTP/1.1 #{message_name}'s transfer coding is not supported")
          end
          return ::HTTP::ChunkedContent.new(io)
        end
        if content_length = content_length_of(headers, message_name)
          return ::HTTP::FixedLengthContent.new(io, content_length)
        end
        ::HTTP::UnknownLengthContent.new(io) if body_type.mandatory?
      end

      # The `Content-Length` of *headers*, or `nil` without the field. Each
      # value is `1*DIGIT` (RFC 9110 section 8.6) within `UInt64`, and
      # values sent in several fields are the same text; anything else
      # raises `InvalidResponseError`. Read here, so the result and its
      # message are the same on every Crystal: `HTTP.content_length` words
      # its refusal differently before Crystal 1.22.3.
      private def content_length_of(headers : ::HTTP::Headers, message_name : String) : UInt64?
        list_of_values = headers.get?("Content-Length")
        return nil unless list_of_values
        first_value = list_of_values[0]
        is_all_digits = first_value.each_byte.all? { |byte| 0x30_u8 <= byte <= 0x39_u8 }
        content_length = is_all_digits ? first_value.to_u64?(whitespace: false) : nil
        if content_length.nil? || list_of_values.any? { |value| value != first_value }
          raise InvalidResponseError.new("The HTTP/1.1 #{message_name}'s Content-Length is invalid")
        end
        content_length
      end

      # The error for a response head that the end of the input cut off.
      # *message_of_a_server_close* says what had arrived when the server
      # closed the connection; when this client shut the connection down
      # (its `close`, or a request its caller abandoned), the message names
      # the client. Called before the session is closed.
      private def head_cut_off(message_of_a_server_close : String) : ConnectionLostError
        return ConnectionLostError.new(message_of_a_server_close) if usable?
        ConnectionLostError.new("The HTTP/1.1 connection was shut down by this client while the response head was read")
      end

      # Whether *status* is an interim response: 1xx other than 101.
      private def interim?(status : ::HTTP::Status) : Bool
        status.informational? && !status.switching_protocols?
      end

      # Marks the session idle as the client keeps it for a later request.
      def mark_idle(now : Time::Instant = Time.instant) : Nil
        @idle_since = now
      end

      # Whether an idle session may carry the next request: it is usable,
      # has been idle at most *idle_timeout*, and holds no unread bytes
      # (`holds_no_unread_bytes?`).
      def ready_for_reuse?(now : Time::Instant, idle_timeout : Time::Span) : Bool
        return false unless usable?
        return false if idle_longer_than?(now, idle_timeout)
        holds_no_unread_bytes?
      end

      # Whether the session went idle more than *idle_timeout* before
      # *now*. A session in use is never idle. Reads only the clock, never
      # the socket.
      def idle_longer_than?(now : Time::Instant, idle_timeout : Time::Span) : Bool
        idle_since = @idle_since
        return false unless idle_since
        now - idle_since > idle_timeout
      end

      # Whether nothing the server sent waits unread: the TCP socket's read
      # buffer (`IO::Buffered`) is empty, and a probe of the receive queue
      # that never waits finds it empty and open.
      #
      # Over TLS the TLS socket must hold no unread byte too
      # (`Beryl::TLS::Socket#holds_unread_bytes?`: neither decrypted
      # application data nor a received record it has not opened), because
      # bytes the server sent past the response can sit there, where neither
      # the TCP read buffer nor the receive queue shows them, and the next
      # request would read them as its response. Any byte the probe finds
      # over TLS (a late session ticket or KeyUpdate included) also closes
      # the session; the cost is one new connection.
      def holds_no_unread_bytes? : Bool
        return false unless @tcp_socket.count_of_buffered_bytes == 0
        return false if !plaintext? && tls_socket_holds_unread_bytes?(@socket)
        @tcp_socket.probe_receive_queue.empty?
      end

      # Whether the TLS socket *socket* holds bytes the server sent that no
      # read has taken. A socket this client cannot inspect counts as
      # holding some, so its session is closed, never kept; `require
      # "amber/tls"` adds the overload for Beryl's socket
      # (`client/tls.cr`).
      private def tls_socket_holds_unread_bytes?(socket : IO) : Bool
        true
      end

      # The error to raise for *error*, raised while the request was written.
      private def failure_while_sending(error : Exception, request : ::HTTP::Request, may_send_again : Bool) : Exception
        return error if error.is_a?(TimeoutError)
        return error unless error.is_a?(IO::Error)
        if may_send_again && (self.class.idempotent?(request) || accepted_no_byte_of_the_request?(error))
          return UnusableConnectionError.new("The reused HTTP/1.1 connection failed before it took the request: #{error.message}")
        end
        ConnectionLostError.new("The HTTP/1.1 connection failed while the request was sent: #{error.message}", cause: error)
      end

      # The error to raise for *error*, raised while the response head was
      # read.
      private def failure_while_reading(error : Exception, request : ::HTTP::Request, may_send_again : Bool) : Exception
        return error if error.is_a?(TimeoutError) || error.is_a?(InvalidResponseError) || error.is_a?(ConnectionLostError)
        unless error.is_a?(IO::Error)
          return InvalidResponseError.new("The HTTP/1.1 response head is malformed: #{error.message}", cause: error)
        end
        if may_send_again && self.class.idempotent?(request)
          return UnusableConnectionError.new("The reused HTTP/1.1 connection failed before any response: #{error.message}")
        end
        ConnectionLostError.new("The HTTP/1.1 connection failed: #{error.message}", cause: error)
      end

      # Whether the connection took no byte of the request: nothing was
      # accepted and the write failed with `EPIPE` or `ECONNRESET`.
      private def accepted_no_byte_of_the_request?(error : IO::Error) : Bool
        count_of_request_bytes_written == 0 && error.os_error.in?(Errno::EPIPE, Errno::ECONNRESET)
      end

      # Ends the session from another fiber than the one using it: shuts
      # both directions of the TCP connection down, which wakes the owner's
      # read or write at once, and leaves closing the socket to the owner.
      # It never waits, not even on a TLS socket's write lock.
      def shut_down : Nil
        @is_usable.set(false)
        return unless @is_open.get
        Client.shut_down_reading(@tcp_socket)
        Client.shut_down_writing(@tcp_socket)
      end

      # Closes the connection. Called by the request that owns it, or for
      # an idle session; the first caller closes the socket.
      def close : Nil
        @is_usable.set(false)
        return unless @is_open.swap(false)
        Client.shut_down_reading(@tcp_socket)
        @socket.close
      rescue error : IO::Error
        Log.debug { "HTTP/1.1 client connection close: #{error.message}" }
      end
    end
  end
end
