module Amber::Mailer
  # Encodes text as quoted-printable (RFC 2045, section 6.7).
  #
  # - Every line break in the text (CRLF, a lone LF or a lone CR) is written
  #   as CRLF.
  # - Printable ASCII is written as it is, except `=`, which is written `=3D`.
  # - A space or tab is written as it is, except at the end of a line, where
  #   it is written `=20` or `=09`.
  # - Every other byte is written as `=` and two uppercase hexadecimal digits.
  # - No encoded line is longer than 76 characters: a longer line is broken
  #   with a soft line break (`=` at the end of the line).
  module QuotedPrintable
    MAX_LINE_LENGTH = 76
    CRLF            = "\r\n"

    private HEX_DIGITS = "0123456789ABCDEF"

    def self.encode(text : String) : String
      String.build(text.bytesize + text.bytesize // 8) do |io|
        encode(text, io)
      end
    end

    def self.encode(text : String, io : IO) : Nil
      bytes = text.to_slice
      line_length = 0
      index = 0

      while index < bytes.size
        byte = bytes[index]

        if byte == 0x0D_u8 || byte == 0x0A_u8
          index += 1 if byte == 0x0D_u8 && bytes[index + 1]? == 0x0A_u8
          index += 1
          io << CRLF
          line_length = 0
          next
        end

        next_byte = bytes[index + 1]?
        is_at_end_of_line = next_byte.nil? || next_byte == 0x0D_u8 || next_byte == 0x0A_u8
        is_written_literally = literal?(byte, is_at_end_of_line)
        width = is_written_literally ? 1 : 3

        # A line may hold 76 characters; when more text follows on the same
        # line, the last of them has to be the soft line break.
        room = is_at_end_of_line ? MAX_LINE_LENGTH : MAX_LINE_LENGTH - 1
        if line_length + width > room
          io << '=' << CRLF
          line_length = 0
        end

        if is_written_literally
          io.write_byte(byte)
        else
          io << '=' << HEX_DIGITS[byte >> 4] << HEX_DIGITS[byte & 0x0F]
        end
        line_length += width
        index += 1
      end
    end

    private def self.literal?(byte : UInt8, is_at_end_of_line : Bool) : Bool
      return !is_at_end_of_line if byte == 0x20_u8 || byte == 0x09_u8
      return false if byte == 0x3D_u8 # "="
      byte >= 0x21_u8 && byte <= 0x7E_u8
    end
  end
end
