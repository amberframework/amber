module Amber::Router
  # Normalizes Route paths for comparison and capture.
  # RFC 3986 sections 2.2, 6.2.2.2 and 6.2.2.3 apply after HTTP validation.
  module RoutePath
    # Normalizes the path used for comparisons. A bad escape cannot match.
    def self.for_match(path : String) : String?
      if path.includes?('%')
        path = decode(path, for_capture: false) || return nil
      end
      return path unless path.includes?("/.") || path.starts_with?('.')

      # Section 5.2.4. An empty component can itself be removed by "..".
      list_of_segments = [] of String
      path.split('/') do |segment|
        next if segment == "."
        if segment == ".."
          list_of_segments.pop?
        else
          list_of_segments << segment
        end
      end
      list_of_segments.reject!(&.empty?)
      list_of_segments.join('/')
    end

    # Decodes data such as spaces in an already matched value. Keep
    # escaped delimiters and percent signs distinct from literal ones.
    def self.for_capture(value : String) : String
      return value unless value.includes?('%')
      decode(value, for_capture: true) || value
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

          return nil if offset + 2 >= value.bytesize
          digits = value.byte_slice(offset + 1, 2)
          return nil unless hex_digit?(digits.byte_at(0)) && hex_digit?(digits.byte_at(1))
          decoded = digits.to_u8?(16) || return nil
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

    private def self.hex_digit?(byte : UInt8) : Bool
      char = byte.unsafe_chr
      '0' <= char <= '9' || 'a' <= char <= 'f' || 'A' <= char <= 'F'
    end
  end
end
