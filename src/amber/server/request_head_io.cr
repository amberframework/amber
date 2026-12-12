require "http/server"

module Amber
  # Serves HTTP requests through the protocol-specific connection loops.
  class Server
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 && compare_versions(Crystal::VERSION, "1.22.3") < 0 %}
      # Crystal 1.22.0–1.22.2 remove all leading ASCII whitespace before
      # HTTP::Headers validates a field. RFC 9112 §5.1 permits only SP and
      # HTAB there. Check only the line Crystal is parsing.
      private class RequestHeadIO < IO::Stapled
        @reading_head = false
        @invalid_whitespace = false

        # Shares the transport's buffers and endpoint addresses.
        def initialize(@transport : IO)
          super(@transport, @transport)
        end

        # Keeps Crystal's status for an oversized line or section. A body
        # can retain this IO, so stop inspecting lines before dispatch.
        def parse(& : -> HTTP::Request | HTTP::Status | Nil) : HTTP::Request | HTTP::Status | Nil
          @reading_head = true
          request = yield
          return HTTP::Status::BAD_REQUEST if @invalid_whitespace && request.is_a?(HTTP::Request)
          request
        ensure
          @reading_head = false
          @invalid_whitespace = false
        end

        # Checks a complete line without consuming it. Crystal falls back
        # to gets when the line spans more than one transport buffer.
        def peek : Bytes?
          bytes = super
          if @reading_head && bytes && (lf = bytes.index('\n'.ord.to_u8))
            length = lf.to_u32
            length -= 1_u32 if length > 0 && bytes[length - 1_u32] == '\r'.ord
            check_line(bytes[0, length])
          end
          bytes
        end

        # Matches the signed limit that HTTP::Request passes to IO#gets.
        # With chomp enabled the line separator has already been removed.
        def gets(limit : Int32, chomp : Bool = false) : String?
          line = super
          check_line(line.to_slice) if @reading_head && chomp && line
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

        private def check_line(line : Bytes) : Nil
          line.each do |byte|
            case byte
            when '\v'.ord, '\f'.ord, '\r'.ord
              @invalid_whitespace = true
              return
            end
          end
        end
      end
    {% end %}
  end
end
