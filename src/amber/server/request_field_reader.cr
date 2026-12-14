require "http/server"

module Amber
  # Holds the connection reader used by Amber's HTTP/1 request loop.
  class Server
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      # RFC 9110 section 5.5 excludes outer SP and HTAB before field evaluation.
      # Crystal converts Content-Length inside Request.from_io, so trimming the
      # returned headers would be too late. Give its parser a same-size line
      # with the padding on the side that it already skips.
      private class RequestFieldReader < IO::Stapled
        private enum Section : UInt8
          RequestLine
          Fields
          Body
        end

        @section = Section::Body

        # Shares the connection and bounds copies by its existing field limit.
        def initialize(@transport : IO, @field_limit : UInt32)
          super(@transport, @transport)
        end

        # The body can retain this IO. Only the request head uses line handling.
        def read_request(& : -> HTTP::Request | HTTP::Status | Nil) : HTTP::Request | HTTP::Status | Nil
          @section = Section::RequestLine
          yield
        rescue ArgumentError
          # Crystal raises for a malformed decimal length. Use the same
          # status path as other parser refusals, before handler dispatch.
          HTTP::Status::BAD_REQUEST
        ensure
          @section = Section::Body
        end

        # Returns a borrowed buffer for ordinary lines. Partial lines go
        # through gets, so they do not advance the section here.
        def peek : Bytes?
          bytes = super
          return bytes unless bytes && @section != Section::Body
          lf = bytes.index('\n'.ord.to_u8)
          return bytes unless lf
          length = lf.to_u32
          length -= 1_u32 if length > 0 && bytes[length - 1_u32] == '\r'.ord
          normalized_line(bytes[0, lf + 1], length) || bytes
        end

        # The parser requests a chomped line with a signed IO limit when
        # the transport cannot supply the full line in one buffer.
        def gets(limit : Int32, chomp : Bool = false) : String?
          line = super
          return line unless line && chomp && @section != Section::Body
          if adjusted = normalized_line(line.to_slice, line.bytesize.to_u32)
            return String.new(adjusted)
          end
          line
        end

        # Preserves the endpoint copied by HTTP::Request.from_io.
        def remote_address : Socket::Address?
          transport = @transport
          transport.remote_address if transport.responds_to?(:remote_address)
        end

        # Preserves the listener address copied by HTTP::Request.from_io.
        def local_address : Socket::Address?
          transport = @transport
          transport.local_address if transport.responds_to?(:local_address)
        end

        private def normalized_line(bytes : Bytes, length : UInt32) : Bytes?
          if @section == Section::RequestLine
            @section = Section::Fields
            return
          end
          return if length == 0 || length > @field_limit
          return unless padding?(bytes[length - 1_u32])
          colon = bytes.index(':'.ord.to_u8)
          return unless colon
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

        private def padding?(byte : UInt8) : Bool
          byte == ' '.ord || byte == '\t'.ord
        end
      end
    {% end %}
  end
end
