require "./error"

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
  #   with a soft line break (`=` at the end of the line), placed only
  #   between whole characters, so the `=XX` escapes of one multibyte
  #   character always stay on one line.
  # - Text that is not valid UTF-8 raises `InvalidEmailError` before any of
  #   it is written.
  module QuotedPrintable
    MAX_LINE_LENGTH = 76
    CRLF            = "\r\n"

    private HEX_DIGITS = "0123456789ABCDEF"

    # Encodes UTF-8 text, folding between complete characters.
    def self.encode(text : String) : String
      String.build do |io|
        encode(text, io)
      end
    end

    # Writes quoted-printable UTF-8 text. Raises `InvalidEmailError` before
    # writing any bytes when *text* is malformed.
    def self.encode(text : String, io : IO) : Nil
      raise InvalidEmailError.new("Quoted-printable text must be valid UTF-8") unless text.valid_encoding?

      bytes = text.to_slice
      line_length = 0_u8
      index = 0_u32
      previous_was_cr = false

      text.each_char do |char|
        if char == '\r' || char == '\n'
          io << CRLF unless previous_was_cr && char == '\n'
          previous_was_cr = char == '\r'
          index += 1_u32
          line_length = 0_u8
          next
        end
        previous_was_cr = false

        # Reserve all encoded octets for a character together. Only the
        # last character on a hard line may use column 76 for data.
        byte_count = char.bytesize.to_u8
        next_index = index + byte_count.to_u32
        next_byte = bytes[next_index]?
        is_at_end_of_line = next_byte.nil? || next_byte == 0x0D_u8 || next_byte == 0x0A_u8
        is_written_literally = literal?(bytes[index], is_at_end_of_line)
        width = is_written_literally ? 1_u8 : byte_count * 3_u8
        room = is_at_end_of_line ? MAX_LINE_LENGTH.to_u8 : MAX_LINE_LENGTH.to_u8 - 1_u8
        if line_length + width > room
          io << '=' << CRLF
          line_length = 0_u8
        end

        while index < next_index
          byte = bytes[index]
          if is_written_literally
            io.write_byte(byte)
          else
            io << '=' << HEX_DIGITS[byte >> 4] << HEX_DIGITS[byte & 0x0F]
          end
          index += 1_u32
        end
        line_length += width
      end
    end

    private def self.literal?(byte : UInt8, is_at_end_of_line : Bool) : Bool
      return !is_at_end_of_line if byte == 0x20_u8 || byte == 0x09_u8
      return false if byte == 0x3D_u8 # "="
      byte >= 0x21_u8 && byte <= 0x7E_u8
    end
  end
end
