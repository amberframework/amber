require "http/server"
require "./http1_shutdown"
require "./request_transfer_coding_state"

module Amber
  # Serves HTTP requests through the protocol-specific connection loops.
  class Server
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      # Checks the wire field before Crystal interprets its value. Only the
      # request parser sees the adjusted line. Body reads pass through unchanged.
      private class RequestHeadIO < IO::Stapled
        private alias Head = {HTTP::Request | HTTP::Status | Nil, Bool}
        @waiting = Atomic(Bool).new(false)
        @reading_head = false
        @request_line_pending = false
        @invalid_whitespace = false
        @section_too_large = false
        # RFC 9112 §6.1: this head's request line names HTTP/1.0, and one
        # of its field lines is a Transfer-Encoding (see #parse).
        @http_1_0_request = false
        @transfer_coding = RequestTransferCodingState::Absent
        # Bytes of the field lines read so far in this head, each with its
        # line ending, on whichever path Crystal read it (see #gets).
        @section_byte_count = 0_u32
        @read_failure : ArgumentError? = nil

        private TRANSFER_ENCODING_NAME = "transfer-encoding".to_slice
        private CHUNKED_CODING         = "chunked".to_slice
        private HTTP_1_0_SUFFIX        = " HTTP/1.0".to_slice

        # Shares the transport's buffers and addresses. The read side can
        # be a raw socket beneath TLS, replay or a deadline wrapper.
        def initialize(@transport : IO, @field_limit : UInt32, @read_side : IO)
          super(@transport, @transport)
        end

        # Publishes the wait before checking shutdown. Either this read
        # sees the flag or the closing processor can wake the read.
        def await_head(shutdown : HTTP1Shutdown, & : -> Head) : Head
          @waiting.set(true)
          return {nil, false} if shutdown.requested?
          yield
        ensure
          @waiting.set(false)
        end

        # Lets server shutdown interrupt a request body drain after the
        # handler has returned, while the HTTP processor still owns the read.
        def await_drain(shutdown : HTTP1Shutdown, & : -> Nil) : Bool
          @waiting.set(true)
          return false if shutdown.requested?
          yield
          !shutdown.requested?
        ensure
          @waiting.set(false)
        end

        # Wakes the read without flushing the writer or entering TLS.
        def interrupt_head_read : Nil
          return unless @waiting.get
          input = @read_side
          if input.is_a?(::Socket)
            input.close_read
          else
            input.close
          end
        rescue IO::Error
          # The peer or the deadline reaper already closed it.
        end

        # Answers 431 for a section this IO found too large, else Crystal's
        # status. A body can retain this IO, so stop inspecting lines before dispatch.
        #
        # RFC 9112 §6.1: a server that receives an HTTP/1.0 message with a
        # Transfer-Encoding field "MUST treat the message as if the framing
        # is faulty". Such a head is answered 400 whatever the coding, so
        # `chunked` is not decoded and `gzip` gets 400, not Crystal's 501;
        # the request loop closes the connection after the answer
        # (decision 0054).
        def parse(& : -> HTTP::Request | HTTP::Status | Nil) : HTTP::Request | HTTP::Status | Nil
          @reading_head = true
          @request_line_pending = true
          request = yield
          return HTTP::Status::REQUEST_HEADER_FIELDS_TOO_LARGE if @section_too_large
          if request && !@transfer_coding.absent?
            # Only a single final chunked coding lets Crystal's 501 stand
            # for an unsupported preceding coding (RFC 9112 §§6.1, 6.3).
            return HTTP::Status::BAD_REQUEST if @http_1_0_request || !@transfer_coding.chunked?
          end
          return HTTP::Status::BAD_REQUEST if @invalid_whitespace && request.is_a?(HTTP::Request)
          request
        rescue error : ArgumentError
          # Crystal raises ArgumentError when it converts a head it has read:
          # the method token, the target, the version and Content-Length.
          # The same error from a read is a server fault, not the client's.
          # That includes a decoder's ArgumentError when the connection IO
          # has an encoding set: it propagates, with no 400 written.
          raise error if error.same?(@read_failure)
          HTTP::Status::BAD_REQUEST
        ensure
          @reading_head = false
          @request_line_pending = false
          @invalid_whitespace = false
          @section_too_large = false
          @http_1_0_request = false
          @transfer_coding = RequestTransferCodingState::Absent
          @section_byte_count = 0_u32
          @read_failure = nil
        end

        # Checks a complete line without consuming it. Crystal falls back
        # to gets when the line spans more than one transport buffer.
        def peek : Bytes?
          head_read { checked_peek(super) }
        end

        # Crystal's head parser reads through peek, skip and gets only.
        def skip(bytes_count : Int) : Nil
          head_read { super }
        end

        # Matches the signed limit that HTTP::Request passes to IO#gets.
        # With chomp enabled the line separator has already been removed.
        #
        # RFC 9112 §5 and RFC 9110 §5.4: the header section limit counts
        # each field line with its CRLF on every path. Crystal charges a
        # line it peeks with its line ending, but one it reads with gets
        # (a line that spans input splits, or a reader without peek)
        # without it, and answers an over-long gets line with 400; its two
        # counts also never meet when a head mixes the paths. This IO keeps
        # the one count itself (`@section_byte_count` against the
        # `max_headers_size` it was given): a field line read here is read
        # with its ending and charged in full, a peeked one is charged in
        # `#checked_peek`, and a line past the limit stops the parser so
        # `parse` answers 431. The blank line that ends the head is never
        # charged, as on Crystal's peek path. A line returned is never longer than *limit* allows.
        def gets(limit : Int32, chomp : Bool = false) : String?
          head_read do
            if @reading_head && chomp && !@request_line_pending
              remaining = section_bytes_left
              checked_gets(charged_field_line(super(read_window(remaining), false), remaining), chomp)
            else
              checked_gets(super, chomp)
            end
          end
        end

        private def checked_peek(bytes : Bytes?) : Bytes?
          if @reading_head && bytes && (lf = bytes.index('\n'.ord.to_u8))
            length = lf.to_u32
            length -= 1_u32 if length > 0 && bytes[length - 1_u32] == '\r'.ord
            # Crystal's read_header_line skips a peeked field line whole once it
            # parses it, so it is charged here; past the limit, an empty peek ends the parse (431).
            unless @request_line_pending || length == 0
              return Bytes.empty unless charged?(lf.to_u32 + 1_u32)
            end
            line = refused_line(bytes[0, lf + 1], length) || bytes
            if adjusted = normalized_line(line[0, lf + 1], length)
              return adjusted
            end
            return line
          end
          bytes
        end

        # The section bytes still free under the `max_headers_size` limit.
        private def section_bytes_left : UInt32
          @section_byte_count < @field_limit ? @field_limit - @section_byte_count : 0_u32
        end

        # Bytes a gets-path read may take: enough for a line that fits
        # *remaining*, or for the blank line, plus one to see a longer
        # line. Capped at Int32::MAX, the most IO#gets takes.
        private def read_window(remaining : UInt32) : Int32
          Math.min(Math.max(remaining, 2_u32).to_u64 + 1_u64, Int32::MAX.to_u64).to_i32
        end

        # Charges *size* bytes of one field line. Returns false, marking the
        # section too large, when they do not fit.
        private def charged?(size : UInt32) : Bool
          # Defense in depth: every refusal ends the parse, so no line is
          # charged after the flag is set; the check keeps the refusal
          # sticky if a later Crystal reads on after one.
          if @section_too_large || size > section_bytes_left
            @section_too_large = true
            return false
          end
          @section_byte_count += size
          true
        end

        # Charges a field line read with its ending against *remaining*
        # and returns it without the ending, the form Crystal expects from
        # `gets(chomp: true)`. Returns nil, which ends the parse, for a
        # line past the limit: complete and longer than *remaining*, or
        # with no LF within the bytes read. A line cut short by the end of
        # input passes unchanged, so Crystal refuses it as before.
        private def charged_field_line(line : String?, remaining : UInt32) : String?
          return line unless line
          # Defense in depth, as in `#charged?`: unreachable today, because
          # the parse ends at the first refused line.
          return if @section_too_large
          size = line.bytesize.to_u32
          unless line.ends_with?('\n')
            return line if size <= Math.max(remaining, 2_u32)
            @section_too_large = true
            return
          end

          ending = line.ends_with?("\r\n") ? 2_u32 : 1_u32
          return "" if size == ending
          return unless charged?(size)
          line.byte_slice(0, size - ending)
        end

        private def checked_gets(line : String?, chomp : Bool) : String?
          if @reading_head && chomp && line
            refused = refused_line(line.to_slice, line.bytesize.to_u32)
            if adjusted = normalized_line(refused || line.to_slice, line.bytesize.to_u32)
              return String.new(adjusted)
            end
            return String.new(refused) if refused
          end
          line
        end

        # Preserves the address HTTP::Request.from_io copies from a socket.
        def remote_address : Socket::Address?
          transport = @transport
          transport.remote_address if transport.responds_to?(:remote_address)
        end

        # Preserves the local endpoint on the parsed request.
        def local_address : Socket::Address?
          transport = @transport
          transport.local_address if transport.responds_to?(:local_address)
        end

        # RFC 9110 §5.5 and RFC 9112 §5.1 exclude outer SP and HTAB before
        # evaluation. Crystal strips leading padding but interprets some
        # fields, such as Content-Length, while building the request. Move
        # trailing padding to the front of the value in a private copy of
        # the current field line, so the parser charges the original byte
        # count, including CRLF. The request line keeps its bytes.
        private def normalized_line(bytes : Bytes, length : UInt32) : Bytes?
          if @request_line_pending
            @request_line_pending = false
            @http_1_0_request = http_1_0_request_line?(bytes[0, length])
            return
          end
          return if length == 0 || length > @field_limit
          moved = padding_moved_to_front(bytes, length)
          lowercased_chunked(moved || bytes, length, copy: moved.nil?) || moved
        end

        private def padding_moved_to_front(bytes : Bytes, length : UInt32) : Bytes?
          return unless padding?(bytes[length - 1_u32])
          colon = bytes.index(':'.ord.to_u8) || return
          start = colon.to_u32 + 1_u32
          stop = length
          while stop > start && padding?(bytes[stop - 1_u32])
            stop -= 1_u32
          end
          return if stop == start

          # Copy only the current line. The original buffer can also hold
          # body bytes and a subsequent request on the same connection.
          padding = length - stop
          adjusted = bytes.dup
          adjusted[start, padding].fill(' '.ord.to_u8)
          adjusted[start + padding, stop - start].copy_from(bytes[start, stop - start])
          adjusted
        end

        # RFC 9112 §7: transfer-coding names are case-insensitive, but
        # Crystal builds a request body only for a Transfer-Encoding value
        # of exactly `chunked` and answers 501 for any other spelling. A
        # field line whose whole value is `chunked` in any letter case gets
        # the lowercase name, in a private copy unless *copy* is false
        # (the line is already a copy). Track other values before Crystal
        # combines field lines and returns a status instead of a request.
        private def lowercased_chunked(line : Bytes, length : UInt32, *, copy : Bool) : Bytes?
          return unless transfer_encoding_line?(line, length)
          start = TRANSFER_ENCODING_NAME.size.to_u32 + 1_u32
          stop = length
          while start < stop && padding?(line[start])
            start += 1_u32
          end
          while stop > start && padding?(line[stop - 1_u32])
            stop -= 1_u32
          end
          value = line[start, stop - start]
          unless value.size == CHUNKED_CODING.size && same_letters?(value, CHUNKED_CODING)
            # Only the unsupported path copies a bounded field for list parsing.
            @transfer_coding = @transfer_coding.after_field(String.new(value))
            return
          end
          @transfer_coding = @transfer_coding.after_chunked
          return if value == CHUNKED_CODING
          adjusted = copy ? line.dup : line
          adjusted[start, CHUNKED_CODING.size].copy_from(CHUNKED_CODING)
          adjusted
        end

        # Whether *line* is a Transfer-Encoding field line, the name in any
        # letter case (RFC 9110 §5.1).
        private def transfer_encoding_line?(line : Bytes, length : UInt32) : Bool
          name = TRANSFER_ENCODING_NAME
          length > name.size && line[name.size] == ':'.ord && same_letters?(line[0, name.size], name)
        end

        # Whether *line* (without its line ending) names HTTP/1.0 the way
        # Crystal's parser reads it (stdlib `HTTP::Request.parse_request_line`,
        # Crystal 1.22.0 to 1.22.3): the version is the last SP-separated
        # token, and any SP after it is skipped, so `POST / HTTP/1.0 ` is
        # HTTP/1.0. A line Crystal refuses (other trailing bytes, a missing
        # part) gets its own 400 whatever this answers.
        private def http_1_0_request_line?(line : Bytes) : Bool
          stop = line.size
          while stop > 0 && line[stop - 1] == ' '.ord
            stop -= 1
          end
          suffix = HTTP_1_0_SUFFIX
          stop >= suffix.size && line[stop - suffix.size, suffix.size] == suffix
        end

        # Compares ASCII letters in any case with *lowercase*.
        private def same_letters?(bytes : Bytes, lowercase : Bytes) : Bool
          bytes.each_with_index do |byte, index|
            byte += 32_u8 if 'A'.ord <= byte <= 'Z'.ord
            return false unless byte == lowercase[index]
          end
          true
        end

        # Marks an ArgumentError raised while reading the head, so parse
        # can tell a read failure from Crystal's conversion of the head.
        private def head_read(& : -> T) : T forall T
          yield
        rescue error : ArgumentError
          @read_failure = error if @reading_head
          raise error
        end

        private def padding?(byte : UInt8) : Bool
          byte == ' '.ord || byte == '\t'.ord
        end

        # Crystal before 1.22.3 strips leading VT, FF and CR from a field
        # value, where 1.22.3 refuses the field at its own line. In a
        # private copy of the line, NUL replaces each of those bytes, so the
        # older parser refuses the same line and reads no further. The flag
        # keeps the 400 for a request line, which no field check covers.
        private def refused_line(bytes : Bytes, length : UInt32) : Bytes?
          {% if compare_versions(Crystal::VERSION, "1.22.3") < 0 %}
            adjusted = nil
            bytes[0, length].each_with_index do |byte, index|
              case byte
              when '\v'.ord, '\f'.ord, '\r'.ord
                @invalid_whitespace = true
                copy = adjusted ||= bytes.dup
                copy[index] = 0_u8
              end
            end
            adjusted
          {% end %}
        end
      end
    {% end %}
  end
end
