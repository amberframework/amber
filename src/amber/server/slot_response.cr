require "./slot_output"
require "../support/field_list"
require "./discarded_response_body"
require "./connection_with_deadlines"

module Amber
  class Server
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      # The response `RequestLoop` makes fresh for every HTTP/1.1 request, so
      # a handler (or a fiber it started) that keeps it holds only its own
      # request's headers and output (design S1). Its output is a
      # `SlotOutput`. At the end of its request `#retire` closes it for good:
      # its output and its own connection reference become `RetiredIO`, and
      # `#reset`, `#upgrade`, `#upgrade_handler=` and `#respond_with_status`
      # raise `IO::Error`, so no method of a kept response can reach the
      # connection (design S4a). `#upgrade` writes its headers as a counted
      # call on the output, so a `#retire` while it writes quarantines the
      # lease and `RequestLoop` ends the connection.
      #
      # A response made with `discards_its_body: true` (`RequestLoop` makes
      # one for each HEAD request) writes its status line and headers, with
      # the `Content-Length` a GET would report, and none of its body (see
      # `DiscardedResponseBody`).
      # :nodoc:
      class SlotResponse < HTTP::Server::Response
        # Where the response's output takes its buffer.
        getter source : RequestSlotSource

        # Whether the response sends only its status line and headers.
        getter? discards_its_body : Bool

        # Records the connection decision even if a handler resets the
        # response headers or changes them after a flush.
        getter? closes_connection = false

        @requires_final_status = false
        @handler_response_refused = false
        @chunks_its_body = false
        @answers_connect = false
        @handoff_started = false
        @headers_started = false
        @handoff_canceled = false
        # Whether a committed `Content-Length` frames the body on the wire.
        # Kept here, in this response's padding after the flags above, so
        # the per-request `SlotOutput` stays within ten 16-byte granules
        # (decision 0041).
        @has_declared_length = false

        # How a handler's `Transfer-Encoding` list frames the body.
        # :nodoc:
        enum TransferCodingFraming : UInt8
          # No `Transfer-Encoding` field.
          None
          # `chunked` is the final coding and appears once.
          Chunked
          # The final coding is not `chunked`; closing the connection ends the body.
          CloseDelimited
          # `chunked` is not last or appears twice, or the list names no coding.
          Refused
        end

        # Whether the committed headers' final transfer coding is `chunked`
        # (RFC 9112 §7), so the output frames the body in chunks.
        getter? chunks_its_body : Bool

        # Returns whether writing a content byte should commit headers only.
        def commits_only_headers? : Bool
          @handler_response_refused || @status.informational? || @status.no_content? || @status.not_modified? ||
            @handoff_started || (@answers_connect && @status.success?)
        end

        # Whether the `Content-Length` committed with the headers frames the
        # body on the wire (RFC 9112 §6.3 item 6). Kept apart from the bytes
        # `SlotOutput` still allows, since `UInt64::MAX` is also a legal
        # length. `false` until the headers commit.
        # collar: none, read only by SlotOutput's writes and #close; the short-body and "at the boundary" cases of response_content_length_spec.cr drive 0, 10 and 18446744073709551615, HEAD, 304 and chunked
        def has_declared_length? : Bool
          @has_declared_length
        end

        # :nodoc:
        #
        # Records, as the headers commit, whether a `Content-Length` frames
        # the body (*is_declared*).
        # collar: none, :nodoc: called only by SlotOutput#ensure_headers_written; response_content_length_spec.cr drives a length committed by a flush and by close, and none for HEAD, 304 and chunked
        def record_declared_length(is_declared : Bool) : Nil
          @has_declared_length = is_declared
        end

        # Marks this response as the last one on the connection.
        def close_after_response : Nil
          @closes_connection = true
        end

        # Cancels a pending upgrade after a failed body read or header write.
        def cancel_handoff_and_close : Nil
          @handoff_canceled = true
          @upgrade_handler = nil
          close_after_response
        end

        # Returns the owner only after a complete successful CONNECT
        # response, or an ordinary upgrade whose handoff still stands.
        def committed_upgrade_handler : Proc(IO, Nil)?
          return nil if @handoff_canceled
          return nil if @answers_connect && (!headers_written? || !@handoff_started)
          @upgrade_handler
        end

        # Applies the client's persistence options before the handler runs.
        def apply_request_connection(request : HTTP::Request) : Nil
          @requires_final_status = true
          @answers_connect = request.request_line_method == "CONNECT"
          if keeps_alive?(request.version, request.headers)
            @headers["Connection"] = "keep-alive"
          else
            close_after_response
          end
        end

        # Applies RFC 9112 §§6.3, 9.3 and 9.6 before Output emits headers.
        # On a buffered close Output computes the length. On an earlier
        # write, an HTTP/1.0 body without a declared length needs EOF.
        def prepare_connection_header : Nil
          return if headers_written?
          @headers_started = true
          # RFC 9110 §15.2. This is the handler's final response slot.
          # Only a protocol switch with an owner can end HTTP with 1xx.
          if @requires_final_status && @status.informational?
            unless @status.switching_protocols? && @upgrade_handler && !@answers_connect
              @handler_response_refused = true
              refuse_final_status(HTTP::Status::INTERNAL_SERVER_ERROR)
              return
            end
          end
          if @answers_connect
            if @status.success?
              prepare_connect(!@upgrade_handler.nil?)
              return
            end
            @upgrade_handler = nil
          end
          remove_prohibited_framing
          framing = transfer_coding_framing
          if framing.refused?
            @handler_response_refused = true
            refuse_final_status(HTTP::Status::INTERNAL_SERVER_ERROR)
            return
          end
          @chunks_its_body = framing.chunked?
          if @status.switching_protocols?
            @handoff_started = true
            return
          end
          forced = closes_connection? || @source.http1_closing? || close_delimited?(framing)
          return if !forced && keeps_alive?(@version, @headers)

          # A reset can remove the HTTP/1.0 keep-alive option. Decide
          # persistence while there is still time to announce the close.
          close_after_response
          @headers.delete("Keep-Alive")
          return if !forced && announces_close?
          @headers["Connection"] = final_connection_options
        end

        # RFC 9110 §8.6 and RFC 9112 §6.1 permit representation metadata
        # on HEAD and 304 but forbid both fields on 1xx and 204.
        private def remove_prohibited_framing : Nil
          if @status.informational? || @status.no_content?
            @headers.delete("Content-Length")
            @headers.delete("Transfer-Encoding")
          elsif @version == "HTTP/1.0"
            @headers.delete("Transfer-Encoding")
          elsif @headers.has_key?("Transfer-Encoding")
            # RFC 9112 §6.2. A coding and a length cannot coexist.
            @headers.delete("Content-Length")
          end
        end

        # RFC 9112 §6.3 item 2. Once CONNECT succeeds the next byte belongs
        # to the new owner. Without an owner, end HTTP with an empty refusal.
        private def prepare_connect(has_handoff : Bool) : Nil
          @handoff_started = true
          close_after_response
          if has_handoff
            @headers.delete("Connection")
            @headers.delete("Keep-Alive")
            @headers.delete("Content-Length")
            @headers.delete("Transfer-Encoding")
          else
            refuse_final_status(HTTP::Status::NOT_IMPLEMENTED)
          end
        end

        private def refuse_final_status(status : HTTP::Status) : Nil
          cancel_handoff_and_close
          @status = status
          @status_message = nil
          @headers.clear
          @headers["Connection"] = "close"
          @headers["Content-Length"] = "0"
        end

        # Leave the handler's explicit close list intact when it alone
        # ended reuse. A forced close still removes keep-alive options.
        private def announces_close? : Bool
          value = @headers["Connection"]? || return false
          each_connection_option(value) do |token|
            return true if token_is?(token, "close")
          end
          false
        end

        # RFC 9110 §7.6.1 requires retaining the handler's field nominations
        # even when the client or EOF framing makes this the last response.
        private def final_connection_options : String
          value = @headers["Connection"]?
          return "close" unless value
          return "close" if value == "keep-alive" || value == "close"

          String.build do |options|
            options << "close"
            each_connection_option(value) do |token|
              next if token_is?(token, "keep-alive") || token_is?(token, "close")
              options << ", "
              options.write(token)
            end
          end
        end

        # Whether the message keeps its connection open, read as stdlib 1.22.3
        # reads it: HTTP/1.1 unless a `Connection` token is `close` or
        # `upgrade`, HTTP/1.0 only with a `keep-alive` token. Each
        # comma-separated token counts, so `Connection: close, keep-alive`
        # closes. Stdlib 1.22.0 to 1.22.2 compare the whole header value
        # instead, and kept such a connection open for another request. The
        # tokens are compared in place. A single field needs no joined
        # string. For repeated lines, HTTP::Headers joins the values first.
        # collar: none, shared by request and response framing; the close-token and keep-alive cases of request_loop_spec.cr drive it on every 1.22 release
        private def keeps_alive?(version : String, headers : HTTP::Headers) : Bool
          keeps_alive = version != "HTTP/1.0"
          value = headers["Connection"]?
          return keeps_alive unless value
          each_connection_option(value) do |token|
            return false if token_is?(token, "close") || token_is?(token, "upgrade")
            keeps_alive = true if token_is?(token, "keep-alive")
          end
          keeps_alive
        end

        # Yields nonempty options as views into the header, excluding SP and HTAB.
        private def each_connection_option(value : String, & : Bytes ->) : Nil
          bytes = value.to_slice
          start = 0_u32
          while start < bytes.size
            stop = (bytes.index(','.ord.to_u8, start) || bytes.size).to_u32
            first = start
            last = stop
            while first < last && (bytes[first] == ' '.ord || bytes[first] == '\t'.ord)
              first += 1_u32
            end
            while last > first && (bytes[last - 1_u32] == ' '.ord || bytes[last - 1_u32] == '\t'.ord)
              last -= 1_u32
            end
            yield bytes[first, last - first] if first < last
            start = stop + 1_u32
          end
        end

        # Whether *token* is *word* (lowercase ASCII) in any letter case.
        # collar: none, shared by persistence and forced close on every 1.22 release
        private def token_is?(token : Bytes, word : String) : Bool
          return false unless token.size == word.bytesize
          token.each_with_index do |byte, index|
            lowered = 'A'.ord <= byte <= 'Z'.ord ? byte + 32_u8 : byte
            return false unless lowered == word.to_unsafe[index]
          end
          true
        end

        # Whether only closing the connection can end this body: an HTTP/1.0
        # body without a length, or a final coding other than `chunked`
        # (RFC 9112 §6.1, §6.3 item 7).
        private def close_delimited?(framing : TransferCodingFraming) : Bool
          return false if discards_its_body? || @status.informational? || @status.no_content? || @status.not_modified?
          return framing.close_delimited? unless @version == "HTTP/1.0"
          !@headers.has_key?("Content-Length")
        end

        # Reads the handler's `Transfer-Encoding` list (RFC 9112 §§6.1, 7)
        # through `Amber::Support::FieldList`, so a comma inside a quoted
        # parameter does not split a coding (RFC 9110 §§5.6.1, 5.6.4) and
        # empty list elements are skipped. Each element must be a transfer
        # coding: a token name, compared in any letter case, then
        # `transfer-parameter`s. A malformed element or quoted string, a
        # coding after `chunked` (which covers `chunked` twice) or an empty
        # list is refused.
        private def transfer_coding_framing : TransferCodingFraming
          value = @headers["Transfer-Encoding"]? || return TransferCodingFraming::None
          names_a_coding = false
          last_is_chunked = false
          is_well_formed = Amber::Support::FieldList.each_element(value) do |coding|
            return TransferCodingFraming::Refused if last_is_chunked
            name, parameters = Amber::Support::FieldList.name_and_parameters(coding)
            return TransferCodingFraming::Refused unless Amber::Support::FieldList.token?(name)
            return TransferCodingFraming::Refused unless Amber::Support::FieldList.valid_parameters?(parameters, :transfer_coding)
            names_a_coding = true
            last_is_chunked = Amber::Support::FieldList.same_token?(name, "chunked")
          end
          return TransferCodingFraming::Refused unless is_well_formed && names_a_coding
          last_is_chunked ? TransferCodingFraming::Chunked : TransferCodingFraming::CloseDelimited
        end

        def initialize(io : IO, @source : RequestSlotSource, version : String = "HTTP/1.1", *, @discards_its_body : Bool = false)
          check_stdlib_internals
          @io = io
          @version = version
          @headers = HTTP::Headers.new
          @status = HTTP::Status::OK
          @wrote_headers = false
          body_io = @discards_its_body ? DiscardedResponseBody.new(io) : io
          slot_output = SlotOutput.new(body_io, source)
          @output = slot_output
          @original_output = slot_output
          slot_output.response = self
        end

        # Whether the response's request has finished.
        def retired? : Bool
          @io.same?(RetiredIO::INSTANCE)
        end

        # The output the response was made with, whatever `#output` now
        # points to (the compression pipe wraps it).
        def slot_output : SlotOutput
          output = @original_output
          raise RequestSlotLease::StateError.new("A SlotResponse was made with another output") unless output.is_a?(SlotOutput)
          output
        end

        # Whether the status line and headers were written.
        def headers_written? : Bool
          wrote_headers?
        end

        # Retires the output (see `SlotOutput#retire`) and then the response.
        # Returns `true` when the output's lease had no write in flight.
        def retire : Bool
          released_cleanly = slot_output.retire
          @io = RetiredIO::INSTANCE
          released_cleanly
        end

        # :nodoc:
        #
        # Writes the status line and headers as Crystal does, after checking
        # that a `Content-Length` field is 1*DIGIT within `UInt64` (RFC 9110
        # section 8.6). Every HTTP/1.1 head commits here: the output's first
        # write, flush or close, and `#upgrade`. A field that is not raises
        # `InvalidContentLength` before any byte is written, so no malformed
        # head reaches the connection (decision 0036). Public, unlike the
        # method it overrides, because Crystal's output calls it from outside
        # this class's namespace.
        # collar: none, :nodoc: called by Crystal's output and #upgrade; the "just past the boundary" cases of response_content_length_spec.cr assert the error and an empty wire at the handler's flush and at the loop's own close
        def write_headers : Bool
          InvalidContentLength.declared_length(@headers)
          # An early refusal is sent before the deadline starts on its request,
          # so it keeps Crystal's separate writes.
          connection = @io
          return super unless connection.is_a?(ConnectionWithDeadlines) && connection.deadline.state.handling_request?
          return super unless @version == "HTTP/1.1" && @status.ok? && status_message == "OK"

          # This write starts the response's deadline before the fields are
          # visited. A CONNECT writer can suspend after the status line, before
          # the final blank line.
          @io << "HTTP/1.1 200 OK\r\n"
          storage = uninitialized UInt8[1_024]
          buffer = storage.to_slice
          used : UInt16? = 0_u16
          headers.each do |field_name, values|
            values.each do |value|
              {field_name, ": ", value, "\r\n"}.each do |piece|
                used = write_head_piece(buffer, used, piece)
              end
            end
          end
          used = write_head_piece(buffer, used, "\r\n")
          @io.write(buffer[0, used]) if used
          @wrote_headers = true
        end

        # Only the prefix can be joined. On the first piece that will not
        # fit, send the prefix and keep every subsequent write boundary so
        # the same piece triggers each 64 KiB progress extension. Returns the
        # bytes waiting in the buffer, or nil once pieces go out one by one.
        private def write_head_piece(buffer : Bytes, used : UInt16?, piece : String) : UInt16?
          if used
            if piece.bytesize <= buffer.size - used
              buffer[used, piece.bytesize].copy_from(piece.to_slice)
              return (used + piece.bytesize).to_u16
            end
            @io.write(buffer[0, used]) if used > 0
          end
          @io << piece
          nil
        end

        # Crystal checks this before changing the status, reason or version.
        # Its own written flag is set only after the final header byte.
        private def check_headers : Nil
          raise IO::Error.new("Headers already sent") if @headers_started
          super
        end

        # Lock ownership for committed protocol switches. Ordinary responses
        # still allow installing a callback between output close and retirement.
        private def check_mutable_owner : Nil
          raise IO::Error.new("Closed stream: this response's request has finished") if retired?
          raise IO::Error.new("CONNECT headers already sent") if @answers_connect && (@handoff_started || headers_written?)
          raise IO::Error.new("Headers already sent") if @handler_response_refused || @handoff_started
        end

        # Resets a pending response before its headers go on the wire.
        def reset : Nil
          check_mutable_owner
          raise IO::Error.new("Headers already sent") if @headers_started
          slot_output.synchronize_calls do
            check_mutable_owner
            raise IO::Error.new("Headers already sent") if @headers_started
            super
            @upgrade_handler = nil
            @has_declared_length = false
          end
        end

        # Writes the status line and headers to the connection and sets the
        # handler `RequestLoop` hands the connection to, as one counted call
        # on the output (review 1, finding M2). Raises `IO::Error` once the
        # response starts or its request has finished.
        def upgrade(&block : IO ->) : Nil
          # Explicit close can retire the output before the response.
          # Preserve the owner error both before and inside the call lock.
          check_mutable_owner
          check_headers
          slot_output.counted_call do
            check_mutable_owner
            check_headers
            next if @requires_final_status && @status.informational? && !@status.switching_protocols?
            if @answers_connect
              next unless @status.success?
              prepare_connect(true)
            else
              remove_prohibited_framing
              # Reject reentrant changes even while the first write is suspended.
              @handoff_started = true if @status.switching_protocols?
            end
            @headers_started = true
            # The standard upgrade path writes directly, outside SlotOutput.
            begin
              super(&block)
            rescue error : IO::Error
              slot_output.fail_header_write(error)
            end
          end
        end

        # Sets the handler `RequestLoop` hands the connection to. Raises
        # `IO::Error` once the response's request has finished. The loop
        # reads the handler once, before it retires the response, so a
        # handler set after that read is never used.
        def upgrade_handler=(handler : (IO ->)?) : (IO ->)?
          check_mutable_owner
          slot_output.synchronize_calls do
            check_mutable_owner
            super
          end
        end

        def respond_with_status(status : HTTP::Status, message : String? = nil) : Nil
          raise IO::Error.new("Closed stream: this response's request has finished") if retired?
          super
        end

        # Fails the build, naming what changed, when this Crystal's
        # `HTTP::Server::Response` no longer has the internals this response
        # builds on (design section 3.2).
        private def check_stdlib_internals : Nil
          \{% begin %}
            \{% list_of_ivars = @type.instance_vars %}
            \{% for expected in [{"io", "IO"}, {"original_output", "HTTP::Server::Response::Output"}, {"output", "IO"}, {"wrote_headers", "Bool"}] %}
              \{% ivar = list_of_ivars.find { |var| var.name.stringify == expected[0] } %}
              \{% unless ivar && ivar.type.stringify == expected[1] %}
                \{% raise "Amber::Server::SlotResponse needs @#{expected[0].id} : #{expected[1].id} from HTTP::Server::Response, which Crystal #{Crystal::VERSION} changed; request slots cannot be built on it" %}
              \{% end %}
            \{% end %}
          \{% end %}
        end
      end
    {% end %}
  end
end
