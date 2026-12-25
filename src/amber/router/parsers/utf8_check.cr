module Amber::Router::Parsers
  # :nodoc:
  #
  # Tells whether a stream of bytes is UTF-8, wherever the reads cut it. It
  # follows the byte ranges of RFC 3629 section 4, so an overlong form, a
  # surrogate and a code point above U+10FFFF break it.
  class UTF8Check
    # Whether a byte seen so far cannot stand where it stands.
    getter? broken : Bool = false

    # The next byte must continue a character while *@bytes_to_come* is above
    # zero, and lies between the other two then.
    @bytes_to_come : UInt8 = 0_u8
    @lowest_byte : UInt8 = 0x80_u8
    @highest_byte : UInt8 = 0xBF_u8

    # Takes the next bytes of the stream.
    def feed(bytes : Bytes) : Nil
      bytes.each do |byte|
        return if broken?
        @bytes_to_come == 0 ? start_character(byte) : continue_character(byte)
      end
    end

    # Whether the bytes so far are whole characters.
    def valid? : Bool
      !broken? && @bytes_to_come == 0
    end

    private def start_character(byte : UInt8) : Nil
      case byte
      when 0x00..0x7F then nil
      when 0xC2..0xDF then expect(1_u8)
      when 0xE0       then expect(2_u8, lowest_byte: 0xA0_u8)
      when 0xED       then expect(2_u8, highest_byte: 0x9F_u8)
      when 0xE1..0xEF then expect(2_u8)
      when 0xF0       then expect(3_u8, lowest_byte: 0x90_u8)
      when 0xF1..0xF3 then expect(3_u8)
      when 0xF4       then expect(3_u8, highest_byte: 0x8F_u8)
      else                 @broken = true
      end
    end

    private def continue_character(byte : UInt8) : Nil
      if @lowest_byte <= byte <= @highest_byte
        expect(@bytes_to_come - 1)
      else
        @broken = true
      end
    end

    private def expect(bytes_to_come : UInt8, lowest_byte : UInt8 = 0x80_u8, highest_byte : UInt8 = 0xBF_u8) : Nil
      @bytes_to_come = bytes_to_come
      @lowest_byte = lowest_byte
      @highest_byte = highest_byte
    end
  end
end
