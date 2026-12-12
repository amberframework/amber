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
require "../http2/request_line_method"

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

        def initialize(handler : HTTP::Handler | HTTP::Handler::HandlerProc,
                       @request_slot_pool : RequestSlotPool? = nil,
                       buffer_bytesize : Int32 = IO::DEFAULT_BUFFER_SIZE)
          super(handler)
          @buffer_bytesize = (pool = @request_slot_pool) ? pool.buffer_bytesize : buffer_bytesize
        end

        def initialize(@request_slot_pool : RequestSlotPool? = nil,
                       buffer_bytesize : Int32 = IO::DEFAULT_BUFFER_SIZE,
                       &handler : HTTP::Handler::HandlerProc)
          super(handler)
          @buffer_bytesize = (pool = @request_slot_pool) ? pool.buffer_bytesize : buffer_bytesize
        end

        def process(io : IO) : Nil
          source = RequestSlotSource.new(@request_slot_pool, @buffer_bytesize)

          begin
            until @wants_close
              request = read_request(io)

              # EOF
              break unless request

              # RFC 9110 section 9.3.2: a response to HEAD carries no body.
              # The method on the request line decides, not a `_method` or
              # `X-HTTP-Method-Override` naming HEAD: such a request is a POST
              # on the wire, and its client reads the body it is announced.
              answers_head = request.is_a?(HTTP::Request) && request.request_line_method == "HEAD"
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
                unless valid_length?(request.headers) && valid_host?(request)
                  response.close_after_response
                  response.respond_with_status(HTTP::Status::BAD_REQUEST)
                  return
                end

                original_body = request.body
                if original_body
                  request_body = RetirableRequestBody.new(original_body)
                  request.body = request_body
                end

                request_keeps_alive = keeps_alive?(request)
                if request_keeps_alive
                  response.headers["Connection"] = "keep-alive"
                else
                  response.close_after_response
                end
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
                  closed_cleanly = close_output(response)
                end

                # Read once, before the response retires: a handler set after
                # this read (by a fiber kept from the request) is never used,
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
                  upgrade_handler.call(io)
                  return
                end

                break if response.closes_connection?

                # Don't continue if the handler set `Connection` header to `close`
                break unless keeps_alive?(response)

                # The request body is either FixedLengthContent or ChunkedContent.
                # In case it has not entirely been consumed by the handler, the connection is
                # closed even if keep alive was requested.
                case original_body
                when HTTP::FixedLengthContent
                  if original_body.read_remaining > 0
                    # Close the connection if there are bytes remaining
                    break
                  end
                when HTTP::ChunkedContent
                  # Close the connection if the IO has still bytes to read.
                  break unless original_body.closed?
                when Nil
                  # No request body
                  next
                else
                  # Unexpected request body type
                  break
                end
              ensure
                # Every path, early returns included, ends the request's
                # response and body.
                request_body.retire if request_body
                response.retire
              end
            end
          rescue IO::Error
            # IO-related error, nothing to do
          end
        end

        # Crystal raises for invalid tokens, targets and Content-Length.
        # Restrict the conversion to the parser so handler errors stay 500s.
        private def read_request(io : IO) : HTTP::Request | HTTP::Status | Nil
          HTTP::Request.from_io(io, max_request_line_size: max_request_line_size, max_headers_size: max_headers_size)
        rescue ArgumentError
          HTTP::Status::BAD_REQUEST
        end

        # RFC 9112 §3.2 counts field lines before combining values. HTTP/1.0
        # permits an omitted Host, but a supplied one must still be valid.
        private def valid_host?(request : HTTP::Request) : Bool
          field = request.headers["Host"]?
          return request.version == "HTTP/1.0" unless field
          # Headers joins multiple lines with a comma. Only a comma can
          # require a line count, so a single ordinary Host needs no array.
          return false if field.includes?(',') && request.headers.get("Host").size != 1
          bytes = field.to_slice
          if field.starts_with?('[')
            last = bytes.index(']'.ord.to_u8) || return false
            literal = field.byte_slice(1, last - 1)
            # Socket addresses allow a local zone identifier. URI literals do not.
            return false if literal.includes?('%')
            return false unless Socket::IPAddress.valid_v6?(literal) || ipv_future?(literal.to_slice)
            port_start = last + 1
          else
            port_start = bytes.index(':'.ord.to_u8) || bytes.size
            return false unless registered_name?(bytes[0, port_start])
          end
          return true if port_start == bytes.size
          return false unless bytes[port_start] == ':'.ord
          valid_port?(bytes[(port_start + 1)..])
        end

        private def valid_port?(port : Bytes) : Bool
          return false if port.empty?
          number = 0
          port.each do |digit|
            return false unless digit.unsafe_chr.ascii_number?
            number = number * 10 + (digit - '0'.ord)
            return false if number > 65_535
          end
          true
        end

        # RFC 3986 §3.2.2. Check percent triplets without decoding the
        # authority or allocating a normalized copy of the name.
        private def registered_name?(bytes : Bytes) : Bool
          return false if bytes.empty?
          index = 0
          while index < bytes.size
            byte = bytes[index]
            if byte == '%'.ord
              return false if index + 2 >= bytes.size
              return false unless bytes[index + 1].unsafe_chr.ascii_number?(16) && bytes[index + 2].unsafe_chr.ascii_number?(16)
              index += 3
            else
              return false unless URI.unreserved?(byte) || URI.sub_delim?(byte)
              index += 1
            end
          end
          true
        end

        # An IPvFuture literal has a hexadecimal version and a nonempty
        # address. Percent encoding is confined to registered names.
        private def ipv_future?(bytes : Bytes) : Bool
          return false if bytes.size < 4
          return false unless bytes[0] == 'v'.ord || bytes[0] == 'V'.ord
          dot = bytes.index('.'.ord.to_u8) || return false
          return false if dot < 2 || dot == bytes.size - 1
          bytes[1...dot].each do |byte|
            return false unless byte.unsafe_chr.ascii_number?(16)
          end
          bytes[(dot + 1)..].each do |byte|
            return false unless URI.unreserved?(byte) || URI.sub_delim?(byte) || byte == ':'.ord
          end
          true
        end

        # Crystal 1.22.1 accepts a leading plus and trailing whitespace.
        # Check the original spelling even when the parser built a body.
        # RFC 9112 §§6.1 and 6.3 permit only one effective length.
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

        # Whether *message* keeps its connection open, read as stdlib 1.22.3
        # reads it: HTTP/1.1 unless a `Connection` token is `close` or
        # `upgrade`, HTTP/1.0 only with a `keep-alive` token. Each
        # comma-separated token counts, so `Connection: close, keep-alive`
        # closes. Stdlib 1.22.0 to 1.22.2 compare the whole header value
        # instead, and kept such a connection open for another request. The
        # tokens are compared in place, so a request allocates nothing here.
        # collar: none, private to #process; the close-token and keep-alive cases of request_loop_spec.cr drive it on every 1.22 release
        private def keeps_alive?(message : HTTP::Request | HTTP::Server::Response) : Bool
          keeps_alive = message.version != "HTTP/1.0"
          value = message.headers["Connection"]?
          return keeps_alive unless value
          bytes = value.to_slice
          start = 0
          while start <= bytes.size
            stop = bytes.index(','.ord.to_u8, start) || bytes.size
            first = start
            last = stop
            while first < last && (bytes[first] == ' '.ord || bytes[first] == '\t'.ord)
              first += 1
            end
            while last > first && (bytes[last - 1] == ' '.ord || bytes[last - 1] == '\t'.ord)
              last -= 1
            end
            token = bytes[first, last - first]
            return false if token_is?(token, "close") || token_is?(token, "upgrade")
            keeps_alive = true if token_is?(token, "keep-alive")
            start = stop + 1
          end
          keeps_alive
        end

        # Whether *token* is *word* (lowercase ASCII) in any letter case.
        # collar: none, private to #keeps_alive?; the close-token and keep-alive cases of request_loop_spec.cr drive it
        private def token_is?(token : Bytes, word : String) : Bool
          return false unless token.size == word.bytesize
          token.each_with_index do |byte, index|
            lowered = 'A'.ord <= byte <= 'Z'.ord ? byte + 32 : byte
            return false unless lowered == word.to_unsafe[index]
          end
          true
        end

        # Closes the response's current output (the compression pipe's
        # wrapper, when there is one). Returns `false` when the close raised,
        # or when a fiber the handler started is still running a call on the
        # output: the loop does not wait behind it (it may be stuck on a slow
        # connection), and the caller retires the output, which quarantines
        # that call's lease, and ends the connection.
        private def close_output(response : SlotResponse) : Bool
          closed = response.slot_output.try_synchronize_calls { response.output.close }
          Log.debug { "Response output still busy at the end of its request" } unless closed
          closed
        rescue error : IO::Error | HTTP::Server::ClientError
          Log.debug(exception: error) { "Response output did not close cleanly" }
          false
        rescue error
          Log.error(exception: error) { "Response output raised while closing" }
          false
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
