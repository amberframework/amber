require "http/server"
require "./http1_shutdown"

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
        @read_failure : ArgumentError? = nil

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

        # Keeps Crystal's status for an oversized line or section. A body
        # can retain this IO, so stop inspecting lines before dispatch.
        def parse(& : -> HTTP::Request | HTTP::Status | Nil) : HTTP::Request | HTTP::Status | Nil
          @reading_head = true
          @request_line_pending = true
          request = yield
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
        def gets(limit : Int32, chomp : Bool = false) : String?
          head_read { checked_gets(super, chomp) }
        end

        private def checked_peek(bytes : Bytes?) : Bytes?
          if @reading_head && bytes && (lf = bytes.index('\n'.ord.to_u8))
            length = lf.to_u32
            length -= 1_u32 if length > 0 && bytes[length - 1_u32] == '\r'.ord
            line = refused_line(bytes[0, lf + 1], length) || bytes
            if adjusted = normalized_line(line[0, lf + 1], length)
              return adjusted
            end
            return line
          end
          bytes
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
            return
          end
          return if length == 0 || length > @field_limit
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
