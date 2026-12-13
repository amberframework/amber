# Crystal 1.20 and 1.22 split Content-Disposition at quoted semicolons.
# Keep the MIME reader and original headers. Revisit this adapter when
# every supported compiler includes crimson-knight/crystal#454.
module Amber::Router::Parsers::Multipart
  # A streaming form-data part with case-preserving metadata (RFC 7578
  # section 4.2). Its body is valid only during the each_part block.
  struct Part
    # The field name, including an explicitly empty quoted name.
    getter name : String = ""
    # The part stream, limited by the request reader.
    getter body : IO
    # The original part headers.
    getter headers : HTTP::Headers
    # The supplied filename, when this is a file part.
    getter filename : String?
    # The file creation time declared by the client.
    getter creation_time : Time?
    # The file modification time declared by the client.
    getter modification_time : Time?
    # The last read time declared by the client.
    getter read_time : Time?
    # The declared length. Amber counts actual upload bytes separately.
    getter size : UInt64?

    private MALFORMED = "Invalid Content-Disposition: malformed parameter"

    # Reads only the bounded part headers, leaving the body for the caller.
    def initialize(@headers : HTTP::Headers, @body : IO)
      values = headers.get?("Content-Disposition")
      value = values.first? if values
      raise HTTP::FormData::Error.new("Failed to parse form-data: Content-Disposition not found") unless value

      disposition, _, parameters = value.partition(';')
      kind = disposition.strip(" \t")
      unless kind.ascii_only? && kind.compare("form-data", case_insensitive: true) == 0
        raise HTTP::FormData::Error.new("Invalid Content-Disposition: not form-data")
      end

      field = nil
      each_parameter(parameters) do |key, text|
        case key
        when "name"              then field = text
        when "filename"          then @filename = text
        when "size"              then @size = text.to_u64
        when "creation-date"     then @creation_time = HTTP.parse_time(text)
        when "modification-date" then @modification_time = HTTP.parse_time(text)
        when "read-date"         then @read_time = HTTP.parse_time(text)
        end
      end
      raise HTTP::FormData::Error.new("Invalid Content-Disposition: no name field") unless field
      @name = field
    end

    # A quoted pair consumes exactly one following byte. Only a semicolon
    # outside a quoted string starts the next parameter (RFC 9110 §5.6.4).
    private def each_parameter(parameters : String, & : String, String ->) : Nil
      return if parameters.empty?
      start = 0_u32
      offset = 0_u32
      quoted = false
      escaped = false
      closed = false
      parameters.each_byte do |byte|
        validate_byte(byte, closed)
        if escaped
          escaped = false
        elsif quoted && byte == '\\'.ord
          escaped = true
        elsif !quoted && byte == ';'.ord
          key, text = parameter(parameters.byte_slice(start, offset - start))
          yield key, text
          start = offset + 1_u32
          closed = false
        elsif byte == '"'.ord
          closed = quoted
          quoted = !quoted
        end
        offset += 1_u32
      end
      raise HTTP::FormData::Error.new(MALFORMED) if quoted
      key, text = parameter(parameters.byte_slice(start, offset - start))
      yield key, text
    end

    # After a closing quote only optional whitespace or the next
    # parameter delimiter can follow.
    private def validate_byte(byte : UInt8, closed : Bool) : Nil
      if (byte < 32 && byte != 9) || byte == 127
        raise HTTP::FormData::Error.new(MALFORMED)
      end
      if closed && byte != 32 && byte != 9 && byte != ';'.ord
        raise HTTP::FormData::Error.new(MALFORMED)
      end
    end

    # RFC 9110 section 5.6.2. Crystal 1.20 lacks HTTP.valid_token?.
    # Check ASCII bytes so a non-ASCII character cannot match a letter.
    private def token?(value : String) : Bool
      return false if value.empty?
      value.each_byte do |byte|
        case byte
        when 48..57, 65..90, 97..122
          # DIGIT or ALPHA
        when 33, 35..39, 42, 43, 45, 46, 94..96, 124, 126
          # The remaining tchar punctuation.
        else
          return false
        end
      end
      true
    end

    private def parameter(part : String) : {String, String}
      attribute, separator, raw = part.partition('=')
      key = attribute.strip(" \t")
      value = raw.strip(" \t")
      if separator.empty? || !token?(key)
        raise HTTP::FormData::Error.new(MALFORMED)
      end
      if value.starts_with?('"')
        unless value.bytesize >= 2 && value.ends_with?('"')
          raise HTTP::FormData::Error.new(MALFORMED)
        end
        value = HTTP.dequote_string(value.byte_slice(1, value.bytesize - 2))
      elsif !token?(value)
        raise HTTP::FormData::Error.new(MALFORMED)
      end
      {key.downcase, value}
    end
  end
end
