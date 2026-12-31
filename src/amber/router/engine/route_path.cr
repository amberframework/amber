module Amber::Router
  # Normalizes Route paths for comparison and capture.
  # RFC 3986 sections 2.2, 6.2.2.2 and 6.2.2.3 apply after HTTP validation.
  module RoutePath
    # Normalizes the path used for comparisons. A bad escape cannot match.
    def self.for_match(path : String) : String?
      if path.includes?('%')
        path = decode(path, for_capture: false) || return
      end
      return path unless has_dot_segment?(path)

      remove_dot_segments(path)
    end

    # Decodes data such as spaces in an already matched value. Keep
    # escaped delimiters and percent signs distinct from literal ones.
    def self.for_capture(value : String) : String
      return value unless value.includes?('%')
      decode(value, for_capture: true) || value
    end

    # A dot in a file name needs no new path. Check the two ASCII
    # boundaries after decoding, since an escaped dot can be a segment.
    private def self.has_dot_segment?(path : String) : Bool
      offset = 0_u32
      while index = path.byte_index(0x2e_u8, offset.to_i)
        dot = index.to_u32
        offset = dot + 1
        next unless dot == 0 || path.byte_at(dot - 1) == 0x2f

        offset += 1 if offset < path.bytesize && path.byte_at(offset) == 0x2e
        return true if offset == path.bytesize || path.byte_at(offset) == 0x2f
      end
      false
    end

    private def self.decode(value : String, *, for_capture : Bool) : String?
      String.build do |io|
        offset = 0_u32
        while offset < value.bytesize
          byte = value.byte_at(offset)
          if byte != 0x25_u8
            io.write_byte(byte)
            offset += 1
            next
          end

          return if offset + 2 >= value.bytesize
          digits = value.byte_slice(offset + 1, 2)
          return unless hex_digit?(digits.byte_at(0)) && hex_digit?(digits.byte_at(1))
          decoded = digits.to_u8?(16) || return
          character = decoded.unsafe_chr
          if character.ascii_alphanumeric? || "-._~".includes?(character)
            io.write_byte(decoded)
          elsif for_capture && !":/?#[]@!$&'()*+,;=%".includes?(character)
            io.write_byte(decoded)
          else
            io << '%' << digits.upcase
          end
          offset += 3
        end
      end
    end

    # RFC 3986 section 5.2.4. Keep the separator with its segment so an
    # empty segment can be removed independently and a root stays absolute.
    private def self.remove_dot_segments(path : String) : String
      list_of_output = [] of String
      offset = 0_u32
      size = path.bytesize.to_u32
      while offset < size
        boundary = offset + 1
        while boundary < size && path.byte_at(boundary) != 0x2F_u8
          boundary += 1
        end
        segment = path.byte_slice(offset, boundary - offset)
        offset = boundary
        case segment
        when ".", ".."
          # A leading relative dot segment consumes the following slash.
          offset += 1 if offset < size
        when "/.", "/.."
          list_of_output.pop? if segment == "/.."
          list_of_output << "/" if offset == size
        else
          list_of_output << segment
        end
      end
      list_of_output.join
    end

    private def self.hex_digit?(byte : UInt8) : Bool
      char = byte.unsafe_chr
      '0' <= char <= '9' || 'a' <= char <= 'f' || 'A' <= char <= 'F'
    end
  end
end
