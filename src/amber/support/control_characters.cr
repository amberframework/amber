module Amber::Support
  # :nodoc:
  #
  # Knows the control characters and writes them as escapes. It stands on its
  # own, so the HTTP/1.1 and HTTP/2 servers can use it without the rest of Amber.
  module ControlCharacters
    # See `Amber::Pipe::Logger.escape_control_characters`.
    def self.escape(value : String) : String
      return value unless found_in?(value)

      String.build(value.bytesize + 16) do |line|
        reader = Char::Reader.new(value)
        while reader.has_next?
          if invalid_byte = reader.error
            line << "\\x"
            invalid_byte.to_s(line, 16, precision: 2, upcase: true)
          else
            write_escaped(line, reader.current_char)
          end
          reader.next_char
        end
      end
    end

    # Whether *value* holds a byte `.escape` rewrites. Text in ASCII without
    # controls is returned at once; any other byte at or above 0x80 sends the
    # value through the full check.
    private def self.found_in?(value : String) : Bool
      if value.ascii_only?
        value.each_byte.any? { |byte| byte < 0x20_u8 || byte == 0x7F_u8 }
      else
        !value.valid_encoding? || value.each_char.any? { |char| control_character?(char) }
      end
    end

    # Whether *char* is a control character: C0 (U+0000 to U+001F), DEL
    # (U+007F) or C1 (U+0080 to U+009F), Unicode's general category Cc.
    # `Char#control?` answers true for all of category C, so also for the
    # joiner U+200D inside an emoji, which is part of the text.
    def self.control_character?(char : Char) : Bool
      char.ord < 0x20 || (0x7F..0x9F).includes?(char.ord)
    end

    private def self.write_escaped(line : IO, char : Char) : Nil
      case char
      when '\r' then line << "\\r"
      when '\n' then line << "\\n"
      when '\t' then line << "\\t"
      when '\e' then line << "\\e"
      else
        if control_character?(char)
          line << "\\u"
          char.ord.to_s(line, 16, precision: 4, upcase: true)
        else
          line << char
        end
      end
    end
  end
end
