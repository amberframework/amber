# `Amber::Server::RequestLoop#process` is adapted from Crystal 1.22's
# `HTTP::Server::RequestProcessor#process(io)` (src/http/server/request_processor.cr,
# crystal-lang/crystal tag 1.22.3, commit 3462c0774d5353a76c5f95cf51cea597ba7b8f29).
#
# Copyright 2012-2026 Manas Technology Solutions.
#
# Licensed under the Apache License, Version 2.0 (the "License"); you may not
# use this file except in compliance with the License. You may obtain a copy
# of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
# WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
# License for the specific language governing permissions and limitations
# under the License.
#
# Changes from the original: a fresh `SlotResponse` and `Context` for every
# request, retired at the request's end; the request body wrapped in a
# `RetirableRequestBody`; the connection ends after a request whose output
# was quarantined or did not close cleanly, or whose body read failed; the
# original output's lease is released on every path; a connection handed to
# an upgrade handler keeps no response buffer.

require "http/server"
require "../http_authority"
require "../support/logged_exception"
require "./slot_response"
require "./connection_with_deadlines"
require "./retirable_request_body"
require "./http1_request_readers"
require "./tcp_socket_under"
require "../http2/request_line_method"
require "../http2/replayed_io"

module Amber
  class Server
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      # Amber's HTTP/1.1 request loop, one `#process` call per connection
      # (design AC12, section 3.2). It validates the request before dispatch and gives
      # every request a fresh `SlotResponse` and `Context`, retired when
      # the request ends, so a handler or fiber that keeps request A's
      # response can neither write into request B's response nor read B's
      # headers. With a `RequestSlotPool` each response's buffer is a pool
      # slot bound only while it is written; without one each connection
      # rebinds one heap buffer for each request, and frees it when it
      # hands the connection to an upgrade handler.
      #
      # When a request's output is released with writes still in flight, or
      # its close raises, the connection ends after that response instead of
      # reading another request or handing the connection to an upgrade
      # handler (design S5a). So does a request whose body read failed.
      #
      # ```
      # loop = Amber::Server::RequestLoop.new(handler, request_slot_pool: pool)
      # loop.process(socket)
      # ```
      class RequestLoop < HTTP::Server::RequestProcessor
        Log = ::Log.for("http.server")

        # The byte that ends an HTTP/1 request line (RFC 9112 §2.2).
        private LINE_FEED = '\n'.ord.to_u8

        # The pool each response takes its buffer from, or `nil` with
        # request slots off.
        getter request_slot_pool : RequestSlotPool?
        # Each response buffer's size.
        getter buffer_bytesize : UInt32

        # Shares *readers* with the server when a deadline processor owns this
        # loop. *buffer_bytesize* runs from `RequestSlotPool::MIN_BUFFER_BYTESIZE`
        # to `MAX_BUFFER_BYTESIZE`; anything else raises `ArgumentError`.
        def initialize(handler : HTTP::Handler | HTTP::Handler::HandlerProc,
                       @request_slot_pool : RequestSlotPool? = nil,
                       buffer_bytesize : UInt32 = RequestSlotPool::DEFAULT_BUFFER_BYTESIZE,
                       *, @readers : HTTP1RequestReaders = HTTP1RequestReaders.new)
          RequestSlotPool.buffer_bytesize_within_range(buffer_bytesize)
          super(handler)
          @buffer_bytesize = (pool = @request_slot_pool) ? pool.buffer_bytesize : buffer_bytesize
        end

        # Creates a standalone request loop for the given handler block.
        def initialize(request_slot_pool : RequestSlotPool? = nil,
                       buffer_bytesize : UInt32 = RequestSlotPool::DEFAULT_BUFFER_BYTESIZE,
                       &handler : HTTP::Handler::HandlerProc)
          initialize(handler, request_slot_pool, buffer_bytesize)
        end

        # Wakes pending head reads and lets active handlers send a final response.
        def close : Nil
          @readers.close
          super
        end

        # Serves requests on one bidirectional connection.
        def process(io : IO) : Nil
          process_connection(io, io)
        end

        # Keeps the read side available to wake a split transport on shutdown.
        def process(input : IO, output : IO) : Nil
          process_connection(IO::Stapled.new(input, output), input)
        end

        # :nodoc:
        # Uses *io* for all traffic and *read_side* only to interrupt a
        # blocked head read. The latter may be under a deadline wrapper.
        def process_connection(io : IO, read_side : IO) : Nil
          shutdown = @readers.shutdown
          source = RequestSlotSource.new(@request_slot_pool, @buffer_bytesize, http1_shutdown: shutdown)
          input = RequestHeadIO.new(io, field_limit, read_endpoint(read_side))
          return unless @readers.register(input)

          begin
            loop do
              request, answers_head = input.await_head(shutdown) { read_request(input) }
              # A read can return buffered bytes even after close_read.
              break if shutdown.requested?
              break unless request

              response = SlotResponse.new(io, source, discards_its_body: answers_head)
              request_body = nil

              begin
                if request.is_a?(HTTP::Status)
                  response.close_after_response
                  response.respond_with_status(request)
                  return
                end

                response.version = request.version
                # RFC 9112 §§3.2 and 6.1. Refuse before the handler sees a
                # malformed authority or an ambiguously framed request.
                unless valid_length?(request.headers) && accept_host?(request)
                  response.close_after_response
                  response.respond_with_status(HTTP::Status::BAD_REQUEST)
                  return
                end

                original_body = request.body
                if expectation = request.headers["Expect"]?
                  # The standard body reader sends the interim response on
                  # the first read. A 1.0 request never gets it (§10.1.1).
                  expects_continue = expects_continue?(expectation)
                  if request.version == "HTTP/1.1" && !expects_continue
                    response.close_after_response
                    response.respond_with_status(HTTP::Status::EXPECTATION_FAILED)
                    return
                  end
                  if original_body.is_a?(HTTP::Content)
                    original_body.expects_continue = request.version == "HTTP/1.1" && expects_continue
                  end
                  resolve_upgrade_expectation(request, io)
                end
                if original_body
                  request_body = RetirableRequestBody.new(original_body)
                  request.body = request_body
                end

                response.apply_request_connection(request)
                if io.responds_to?(:remote_address)
                  remote_address = io.remote_address
                end

                if io.responds_to?(:local_address)
                  local_address = io.local_address
                end
                context = HTTP::Server::Context.new(request, response,
                  remote_address: remote_address, local_address: local_address)

                closed_cleanly = false
                Log.with_context do
                  @handler.call(context)
                rescue ex : HTTP::Server::ClientError
                  Log.debug(exception: ex.cause) { ex.message }
                rescue ex
                  Log.error(exception: Amber::Support::LoggedException.for(ex)) { "Unhandled exception on HTTP::Handler" }
                  # Not while a fiber the handler started is still writing:
                  # the connection ends below either way.
                  response.slot_output.try_synchronize_calls do
                    unless response.closed?
                      unless response.headers_written?
                        response.close_after_response
                        response.respond_with_status(:internal_server_error)
                      end
                    end
                  end
                  return
                ensure
                  closed_cleanly = close_output(response, request_body)
                  if !closed_cleanly && response.retired?
                    stop_failed_write(io)
                  end
                end

                # Capture the handler before the response retires. A handler
                # set after this read by a fiber kept from the request is never used,
                # and once the response retires the setter raises (review 1,
                # finding M2).
                upgrade_handler = response.committed_upgrade_handler

                # The original output, whatever wraps it, releases its lease
                # here; the body ends with the request (design S4b).
                released_cleanly = response.retire
                request_body.retire if request_body

                # A write still in flight, or a close that raised, could put
                # bytes after this response: no further request and no
                # upgrade on this connection (design S5a).
                return unless closed_cleanly && released_cleanly
                flush_transport(io)

                # A body whose read failed may have stopped anywhere in its
                # framing: no further request and no upgrade on this
                # connection.
                return if request_body.try(&.read_failed?)

                # If there is an upgrade handler, hand over
                # the connection to it and return
                if upgrade_handler
                  # Ensure that the original request body has been entirely consumed,
                  # by skipping to the end of it.
                  # Otherwise the upgraded connection would contain unconsumed parts of
                  # the request body.
                  case original_body
                  when HTTP::FixedLengthContent, HTTP::ChunkedContent
                    if unread_body?(original_body)
                      # No interim response can follow the committed headers.
                      original_body.expects_continue = false
                      drained = input.await_drain(shutdown) do
                        if io.is_a?(ConnectionWithDeadlines)
                          io.deadline.reading_body { skip_request_body(original_body) }
                        else
                          skip_request_body(original_body)
                        end
                      end
                      # A transport EOF can end skip_to_end with bytes still
                      # owed. The next owner must see a complete boundary.
                      return unless drained
                      return if unread_body?(original_body)
                    end
                  when Nil
                    # No request body
                  else
                    # Unexpected request body type
                    # At this point the request handler has already initiated the
                    # connection upgrade, so we cannot respond with an 400 error here.
                    # Instead we drop the connection before continuing with the upgrade.
                    io.close
                    return
                  end

                  # The connection may stay upgraded for hours: it keeps no
                  # response buffer while the handler runs, neither its own
                  # nor the heap lease the 101 was written on, which the
                  # retired output the handler keeps still points to.
                  source.stop_holding_the_connection_lease
                  response.slot_output.free_its_heap_buffer
                  @readers.unregister(input)
                  # An upgrade is final only after the response closed and
                  # the original request body was consumed successfully.
                  if io.is_a?(ConnectionWithDeadlines)
                    return if io.deadline.expired?
                    io.deadline.hand_off
                  end
                  upgrade_handler.call(io)
                  return
                end

                # A handler may have flushed before it finished reading.
                # Recheck the original body even when the headers are final.
                break if response.closes_connection? || unread_body?(original_body)
                # A buffered refusal can cancel an offered handoff at close.
                # Only the committed response determines who owns the next byte.
                io.deadline.await_next_request if io.is_a?(ConnectionWithDeadlines)
              ensure
                # Every path, early returns included, ends the request's
                # response and body.
                request_body.retire if request_body
                response.retire
              end
            end
          rescue error : HTTP::Server::ClientError
            # Generated refusals write before the handler rescue is active.
            stop_failed_write(io)
            Log.debug(exception: error.cause) { error.message }
          rescue IO::Error
            # IO-related error, nothing to do
          ensure
            @readers.unregister(input)
          end
        end

        # The body reader sends a single 100 even if multiple header fields
        # or list members name the same expectation (RFC 9110 §10.1.1).
        # collar: none, head_response_spec.cr exercises repeated fields through process.
        private def expects_continue?(field : String) : Bool
          found = false
          field.split(',') do |member|
            expectation = member.strip(" \t")
            next if expectation.empty?
            return false unless expectation.compare("100-continue", case_insensitive: true) == 0
            found = true
          end
          found
        end

        # RFC 9110 §7.8. Resolve Continue before the handler can switch
        # protocols. Leave ordinary requests with Crystal's deferred reader.
        private def resolve_upgrade_expectation(request : HTTP::Request, io : IO) : Nil
          connect = request.request_line_method == "CONNECT"
          unless connect
            return unless request.version == "HTTP/1.1" && request.headers.has_key?("Upgrade")
            # RFC 9112 §5.1. Older parsers can retain the field's trailing OWS.
            field = request.headers["Expect"]? || return
            return unless expects_continue?(field)
          end

          body = request.body
          if body.is_a?(HTTP::FixedLengthContent) || body.is_a?(HTTP::ChunkedContent)
            body.expects_continue = false
          end
          unless connect
            flush_transport(io, send_continue: true)
          end
        end

        private def flush_transport(io : IO, *, send_continue : Bool = false) : Nil
          io << "HTTP/1.1 100 Continue\r\n\r\n" if send_continue
          io.flush
        rescue error : IO::Error
          stop_failed_write(io)
          raise error
        end

        # The server closes the buffered transport after process returns.
        # A failed flush retains pending bytes. Shut down the socket write
        # half first so close cannot send the same prefix a second time.
        private def stop_failed_write(io : IO) : Nil
          loop do
            case io
            when ConnectionWithDeadlines
              io = io.@io
            when HTTP2::ReplayedIO
              io = io.io
            when IO::Stapled
              io = io.@writer
            else
              socket = TCPSocketUnder.find(io)
              if socket.is_a?(::Socket)
                # IO::Buffered#close flushes a positive count again. Access
                # the concrete socket's Int32 field only at terminal failure.
                pending : Pointer(Int32) = pointerof(socket.@out_count)
                pending.value = 0
                socket.close_write
              end
              return
            end
          end
        rescue error : IO::Error
          Log.debug(exception: error) { "Failed response socket is already closed" }
        end

        # Follow only the read side, once per connection. Crystal 1.22's
        # IO::Stapled has no public reader accessor. Its default close
        # simply marks the pair closed while a socket read can remain
        # blocked. Even a pair with sync_close must keep its writer open.
        private def read_endpoint(io : IO) : IO
          loop do
            case io
            when HTTP2::ReplayedIO
              io = io.io
            when IO::Stapled
              io = io.@reader
            else
              underlying = TCPSocketUnder.find(io)
              return io if underlying.same?(io)
              io = underlying
            end
          end
        end

        # A nonpositive signed parser limit leaves no room for adjusted fields.
        private def field_limit : UInt32
          limit = max_headers_size
          limit.positive? ? limit.to_u32 : 0_u32
        end

        # RFC 9112 §6.3 item 1 applies even when Crystal returns a status
        # or raises before a Request exists. Match the exact wire method,
        # including its separator, before the parser consumes the line.
        private def read_request(io : RequestHeadIO) : {HTTP::Request | HTTP::Status | Nil, Bool}
          prefix = "HEAD ".to_slice
          limit = max_request_line_size
          if bytes = io.peek
            return {nil, false} if bytes.empty?
            # A visible LF lets the parser apply the line limit itself.
            if bytes.size >= prefix.size && (limit < 0 || bytes.includes?(LINE_FEED))
              answers_head = bytes[0, prefix.size] == prefix
              return {parse_request(io), answers_head}
            end
          end

          # RFC 9112 §§2.2–3. A line that spans input splits is counted in
          # bytes before LF, including CR. Crystal's character reader can
          # consume LF or finish a multibyte character past the limit, so
          # stop on the first excess byte before decoding.
          if limit >= 0
            line = IO::Memory.new
            while byte = io.read_byte
              if line.size == limit && byte != LINE_FEED
                return {HTTP::Status::URI_TOO_LONG, line.to_slice[0, prefix.size]? == prefix}
              end
              line.write_byte(byte)
              break if byte == LINE_FEED
            end
            return {nil, false} if line.size == 0
            start = line.to_slice
            # The parser peeks only the bounded line until it consumes LF,
            # then the connection's own buffer.
            return {parse_request(HTTP2::ReplayedIO.new(start, io)), start[0, prefix.size]? == prefix}
          end

          # Without a limit, replay at most five bytes through the same
          # parser, preserving the next request.
          start = io.gets(prefix.size) || return {nil, false}
          {parse_request(HTTP2::ReplayedIO.new(start.to_slice, io)), start == "HEAD "}
        end

        # RequestHeadIO#parse answers Crystal's conversion of the head with
        # 400 and lets a read failure raise. Only the parser runs inside it,
        # so handler errors stay 500s. A split method adds a replay prefix
        # outside the connection's reader.
        private def parse_request(io : IO) : HTTP::Request | HTTP::Status | Nil
          reader = io.is_a?(RequestHeadIO) ? io : RequestHeadIO.new(io, field_limit, io)
          reader.parse { request_from(reader) }
        end

        private def request_from(io : RequestHeadIO) : HTTP::Request | HTTP::Status | Nil
          HTTP::Request.from_io(io, max_request_line_size: max_request_line_size, max_headers_size: max_headers_size)
        end

        # RFC 9112 §3.2 counts field lines before combining values. HTTP/1.0
        # permits an omitted Host, but a supplied one must still be valid.
        private def accept_host?(request : HTTP::Request) : Bool
          field = request.headers["Host"]?
          return false if !field && request.version != "HTTP/1.0"
          if field
            # Only a comma can indicate that Headers joined several lines.
            return false if field.includes?(',') && request.headers.get("Host").size != 1
            # RFC 9112 §5.1. The parser already charged the original bytes.
            authority = field.strip(" \t")
            unless authority.empty?
              authority = Amber::HTTPAuthority.normalized(authority) || return false
            end
          end

          target = request.resource
          # RFC 9112 §3.2. A fragment belongs to the client. An encoded hash is data.
          return false if target.includes?('#')
          # RFC 9112 §§3.2.3–3.2.4 constrain the target by the original wire method.
          wire_method = request.request_line_method
          return false if target == "*" && wire_method != "OPTIONS"
          is_connect = wire_method == "CONNECT"
          if is_connect
            return false unless Amber::HTTPAuthority.valid_connect_target?(target)
            # RFC 9110 §9.3.6. A CONNECT request has no content. The
            # validated length lines are identical and contain only digits.
            return false if request.headers.has_key?("Transfer-Encoding")
            if lengths = request.headers.get?("Content-Length")
              lengths.first.each_byte { |byte| return false unless byte == '0'.ord }
            end
          end
          if is_connect || target.starts_with?('/') || target == "*"
            if field && authority
              return false if authority.empty?
              request.headers["Host"] = authority if authority.bytesize != field.bytesize
            end
            return true
          end
          apply_absolute_target?(request, target, empty_host: authority == "")
        end

        # RFC 9112 §3.2.2. Check the wire Host before selecting the target's
        # authority for routing. Validate the original spelling and bound
        # the decimal port before URI.parse converts it to an integer.
        private def apply_absolute_target?(request : HTTP::Request, target : String, *, empty_host : Bool) : Bool
          _, colon, rest = target.partition(':')
          return false if colon.empty?
          authority = ""
          if rest.starts_with?("//")
            bytes = rest.to_slice
            stop = 2_u32
            while stop < bytes.size && bytes[stop] != '/'.ord && bytes[stop] != '?'.ord
              stop += 1_u32
            end
            return false if empty_host
            authority = Amber::HTTPAuthority.normalized(rest.byte_slice(2_u32, stop - 2_u32)) || return false
          end
          parsed = URI.parse(target)
          scheme = parsed.scheme || return false
          # RFC 9110 §§4.2.1–4.2.2 require a host for HTTP and HTTPS.
          return false if authority.empty? && (scheme == "http" || scheme == "https")

          # Crystal reads request targets as paths. Keep the original URI
          # for URL helpers while routing by its path and query components.
          request.headers["Host"] = authority
          uri = request.uri
          uri.scheme = scheme
          uri.host = parsed.host
          uri.port = parsed.port
          uri.path = parsed.path
          uri.query = parsed.query
          true
        rescue URI::Error
          false
        end

        # RequestHeadIO handles outer SP and HTAB before numeric conversion.
        # RFC 9112 §§6.1 and 6.3 permit only one effective decimal length.
        private def valid_length?(headers : HTTP::Headers) : Bool
          length = headers["Content-Length"]?
          return true unless length
          return false if headers.has_key?("Transfer-Encoding")
          # Only a comma can indicate joined fields. A single field with a
          # comma still has to pass the same decimal check as any other.
          if length.includes?(',')
            fields = headers.get("Content-Length")
            length = fields.first
            fields.each do |field|
              return false unless field == length
            end
          end
          return false if length.empty?
          length.each_byte do |byte|
            return false unless byte.unsafe_chr.ascii_number?
          end
          true
        end

        # Closes the response's current output (the compression pipe's
        # wrapper, when there is one). Returns `false` when the close raised,
        # or when a fiber the handler started is still running a call on the
        # output: the loop does not wait behind it (it may be stuck on a slow
        # connection), and the caller retires the output, which quarantines
        # that call's lease, and ends the connection.
        private def close_output(response : SlotResponse, body : RetirableRequestBody?) : Bool
          # A failed transport can retain its pending buffer. Leave it
          # untouched after the output has retired the response.
          return false if response.retired?
          closed = response.slot_output.try_synchronize_calls do
            # The handler has returned. A buffered ordinary response can
            # still announce closure before Output writes the final headers.
            if body && !response.headers_written? && !response.upgrade_handler
              response.close_after_response if body.read_failed? || unread_body?(body.wrapped_body)
            end
            response.output.close
          end
          Log.debug { "Response output still busy at the end of its request" } unless closed
          closed
        rescue error : ResponseLengthExceeded | ResponseLengthShort
          # A handler wrote a body that does not match its Content-Length:
          # an application bug, logged at error as HTTP/2 logs it
          # (`Stream#finish_response`), with the byte count (decision 0049).
          Log.error(exception: error) { "Response output did not close cleanly: #{error.message}" }
          false
        rescue error : IO::Error | HTTP::Server::ClientError
          # A client that went away mid-response is routine.
          Log.debug(exception: error) { "Response output did not close cleanly" }
          false
        rescue error
          Log.error(exception: error) { "Response output raised while closing" }
          false
        end

        # RFC 9112 §9.3 permits reuse only after the parser's original body
        # is complete, even when a handler has replaced request.body.
        private def unread_body?(body : IO?) : Bool
          case body
          when Nil                      then false
          when HTTP::FixedLengthContent then body.read_remaining > 0
          when HTTP::ChunkedContent     then !body.closed?
          else                               true
          end
        end

        # `IO#skip_to_end` reads into a 32 KiB buffer on the stack. Kept out
        # of `#process`, that buffer is on the stack only during an upgrade.
        @[NoInline]
        private def skip_request_body(body : IO) : Nil
          body.skip_to_end
        end
      end
    {% end %}
  end
end
