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
    # An absent filename is nil. An explicit empty filename is the empty
    # string. Only a nonempty filename selects a file upload.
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
    # Raises HTTP::FormData::Error for malformed disposition metadata and
    # ArgumentError for a size outside the UInt64 grammar. The multipart
    # reader reports either failure as an HTTP 400 BadRequest.
    #
    # ```
    # headers = HTTP::Headers{"Content-Disposition" => "form-data; name=doc"}
    # part = Part.new(headers, IO::Memory.new("data"))
    # ```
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
        when "creation-date"     then @creation_time = parse_optional_date(text)
        when "modification-date" then @modification_time = parse_optional_date(text)
        when "read-date"         then @read_time = parse_optional_date(text)
        end
      end
      raise HTTP::FormData::Error.new("Invalid Content-Disposition: no name field") unless field
      @name = field
    end

    # RFC 2183 section 2 dates are optional. A date that does not parse
    # leaves only that date unset. HTTP.parse_time rescues only
    # Time::Format::Error, while the stdlib raises other classes for
    # malformed client text: ArgumentError for hour 25, a Time::Error for
    # a zone offset of +2600 and a plain Exception ("Unexpected char", from
    # Time::Format::Parser#whitespace) for a stray character. Any other
    # error is not a malformed date and is raised again.
    private def parse_optional_date(text : String) : Time?
      HTTP.parse_time(text)
    rescue error : Exception
      raise error unless error.is_a?(ArgumentError) || error.is_a?(Time::Error) || error.class == Exception
      nil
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

    # RFC 2045 section 5.1 permits braces in MIME parameter tokens.
    # Check ASCII bytes so a non-ASCII character cannot match a letter.
    private def token?(value : String) : Bool
      return false if value.empty?
      value.each_byte do |byte|
        case byte
        when 48..57, 65..90, 97..122
          # DIGIT or ALPHA
        when 33, 35..39, 42, 43, 45, 46, 94..96, 123..126
          # The remaining MIME token punctuation.
        else
          return false
        end
      end
      true
    end

    # The scanner has already checked the closing quote. A quoted pair
    # strips one backslash and leaves the next octet in its original encoding.
    private def unescape_bytes(text : String) : String
      return text unless text.includes?('\\')
      String.build do |output|
        escaped = false
        text.each_byte do |byte|
          if !escaped && byte == '\\'.ord
            escaped = true
          else
            output.write_byte(byte)
            escaped = false
          end
        end
      end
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
        value = unescape_bytes(value.byte_slice(1, value.bytesize - 2))
      elsif !token?(value)
        raise HTTP::FormData::Error.new(MALFORMED)
      end
      {key.downcase, value}
    end
  end
end
