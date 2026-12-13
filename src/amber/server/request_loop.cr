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
require "./slot_response"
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

        # The pool each response takes its buffer from, or `nil` with
        # request slots off.
        getter request_slot_pool : RequestSlotPool?
        # Each response buffer's size.
        getter buffer_bytesize : Int32

        # Shares *readers* with the server when a deadline processor owns this loop.
        def initialize(handler : HTTP::Handler | HTTP::Handler::HandlerProc,
                       @request_slot_pool : RequestSlotPool? = nil,
                       buffer_bytesize : Int32 = IO::DEFAULT_BUFFER_SIZE,
                       *, @readers : HTTP1RequestReaders = HTTP1RequestReaders.new)
          super(handler)
          @buffer_bytesize = (pool = @request_slot_pool) ? pool.buffer_bytesize : buffer_bytesize
        end

        # Creates a standalone request loop for the given handler block.
        def initialize(request_slot_pool : RequestSlotPool? = nil,
                       buffer_bytesize : Int32 = IO::DEFAULT_BUFFER_SIZE,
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
                  Log.error(exception: ex) { "Unhandled exception on HTTP::Handler" }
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
                end

                # Capture the handler before the response retires. A handler
                # set after this read by a fiber kept from the request is never used,
                # and once the response retires the setter raises (review 1,
                # finding M2).
                upgrade_handler = response.upgrade_handler

                # The original output, whatever wraps it, releases its lease
                # here; the body ends with the request (design S4b).
                released_cleanly = response.retire
                request_body.retire if request_body

                io.flush

                # A write still in flight, or a close that raised, could put
                # bytes after this response: no further request and no
                # upgrade on this connection (design S5a).
                return unless closed_cleanly && released_cleanly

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
                    skip_request_body(original_body)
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
                  upgrade_handler.call(io)
                  return
                end

                # A handler may have flushed before it finished reading.
                # Recheck the original body even when the headers are final.
                break if response.closes_connection? || unread_body?(original_body)
              ensure
                # Every path, early returns included, ends the request's
                # response and body.
                request_body.retire if request_body
                response.retire
              end
            end
          rescue IO::Error
            # IO-related error, nothing to do
          ensure
            @readers.unregister(input)
          end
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
        private def read_request(io : IO) : {HTTP::Request | HTTP::Status | Nil, Bool}
          prefix = "HEAD ".to_slice
          if bytes = io.peek
            return {nil, false} if bytes.empty?
            if bytes.size >= prefix.size
              answers_head = bytes[0, prefix.size] == prefix
              return {parse_request(io), answers_head}
            end
          end

          # No peek or a split method. Replay at most five bytes through
          # the same parser, preserving its line limit and the next request.
          start = io.gets(prefix.size) || return {nil, false}
          {parse_request(HTTP2::ReplayedIO.new(start.to_slice, io)), start == "HEAD "}
        end

        # Restrict the conversion to the parser so handler errors stay 500s.
        private def parse_request(io : IO) : HTTP::Request | HTTP::Status | Nil
          # A split method adds a replay prefix outside the connection's reader.
          reader = io.is_a?(RequestHeadIO) ? io : RequestHeadIO.new(io, field_limit, io)
          reader.parse { request_from(reader) }
        rescue ArgumentError
          HTTP::Status::BAD_REQUEST
        end

        private def request_from(io : IO) : HTTP::Request | HTTP::Status | Nil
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
              authority = normalized_authority(authority) || return false
            end
          end

          target = request.resource
          if target.starts_with?('/') || target == "*" || request.request_line_method == "CONNECT"
            # CONNECT's authority-form target is not a URI scheme.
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
          return false if colon.empty? || rest.includes?('#')
          authority = ""
          if rest.starts_with?("//")
            bytes = rest.to_slice
            stop = 2_u32
            while stop < bytes.size && bytes[stop] != '/'.ord && bytes[stop] != '?'.ord
              stop += 1_u32
            end
            return false if empty_host
            authority = normalized_authority(rest.byte_slice(2_u32, stop - 2_u32)) || return false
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

        # RFC 3986 §3.2.3 allows an empty port. Remove one delimiter for
        # both Host and absolute-form so a second delimiter still fails.
        private def normalized_authority(field : String) : String?
          authority = field.rchop(':')
          authority if valid_authority?(authority)
        end

        private def valid_authority?(field : String) : Bool
          bytes = field.to_slice
          if field.starts_with?('[')
            last = (bytes.index(']'.ord.to_u8) || return false).to_u32
            literal = field.byte_slice(1, last - 1_u32)
            # Socket addresses allow a local zone identifier. URI literals do not.
            return false if literal.includes?('%')
            return false unless Socket::IPAddress.valid_v6?(literal) || ipv_future?(literal.to_slice)
            port_start = last + 1_u32
          else
            port_start = (bytes.index(':'.ord.to_u8) || bytes.size).to_u32
            return false unless registered_name?(bytes[0, port_start])
          end
          return true if port_start == bytes.size
          return false unless bytes[port_start] == ':'.ord
          valid_port?(bytes[(port_start + 1_u32)..])
        end

        private def valid_port?(port : Bytes) : Bool
          return false if port.empty?
          # The final multiply and add can reach 655359 before rejection.
          number = 0_u32
          port.each do |digit|
            return false unless digit.unsafe_chr.ascii_number?
            number = number * 10_u32 + (digit - '0'.ord.to_u8).to_u32
            return false if number > UInt16::MAX
          end
          true
        end

        # RFC 3986 §3.2.2. Check percent triplets without decoding the
        # authority or allocating a normalized copy of the name.
        private def registered_name?(bytes : Bytes) : Bool
          return false if bytes.empty?
          index = 0_u32
          while index < bytes.size
            byte = bytes[index]
            if byte == '%'.ord
              return false if index + 2_u32 >= bytes.size
              return false unless bytes[index + 1_u32].unsafe_chr.ascii_number?(16) && bytes[index + 2_u32].unsafe_chr.ascii_number?(16)
              index += 3_u32
            else
              return false unless URI.unreserved?(byte) || URI.sub_delim?(byte)
              index += 1_u32
            end
          end
          true
        end

        # An IPvFuture literal has a hexadecimal version and a nonempty
        # address. Percent encoding is confined to registered names.
        private def ipv_future?(bytes : Bytes) : Bool
          return false if bytes.size < 4
          return false unless bytes[0] == 'v'.ord || bytes[0] == 'V'.ord
          dot = (bytes.index('.'.ord.to_u8) || return false).to_u32
          return false if dot < 2 || dot == bytes.size - 1
          bytes[1_u32...dot].each do |byte|
            return false unless byte.unsafe_chr.ascii_number?(16)
          end
          bytes[(dot + 1_u32)..].each do |byte|
            return false unless URI.unreserved?(byte) || URI.sub_delim?(byte) || byte == ':'.ord
          end
          true
        end

        # RequestHeadIO handles outer SP and HTAB before numeric conversion.
        # RFC 9112 §§6.1 and 6.3 permit only one effective decimal length.
        private def valid_length?(headers : HTTP::Headers) : Bool
          fields = headers.get?("Content-Length")
          return true unless fields
          return false if headers.has_key?("Transfer-Encoding")
          length = fields.first
          return false if length.empty?
          length.each_byte do |byte|
            return false unless byte.unsafe_chr.ascii_number?
          end
          fields.each do |field|
            return false unless field == length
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
        rescue error : IO::Error | HTTP::Server::ClientError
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
