module Amber::Support
  # :nodoc:
  # Reads the media ranges of an HTTP Accept header in place, without
  # allocating, and ranks how specifically each range names a media type, as
  # RFC 9110, section 12.5.1 describes. `respond_with` and the schema
  # responder both negotiate through it, so they read every header the same
  # way; each says which parameters its own formats have.
  module AcceptHeader
    # Adds Accept to Vary for representation and route selection (RFC 9110
    # section 12.5.5). Preserves any existing fields, spelling and wildcard.
    # collar: none, Internal module called from Pipeline and Responders. accept_spec.cr drives this method directly and pipeline_spec.cr checks its HTTP output.
    def self.vary_by_accept(headers : HTTP::Headers) : Nil
      if vary = headers["Vary"]?
        vary.split(',') do |field|
          key = field.strip
          return if key == "*" || key.compare("Accept", case_insensitive: true) == 0
        end
        headers["Vary"] = "#{vary}, Accept"
      else
        headers["Vary"] = "Accept"
      end
    end

    WILDCARD_MEDIA_RANGE = "*/*".to_slice

    # Returns the first unquoted separator or the input length. A quoted
    # pair consumes exactly the next octet (RFC 9110 section 5.6.4).
    # collar: none, The constraint and controller exercise both separators.
    def self.delimiter_offset(input : Bytes, delimiter : UInt8, start : UInt32) : UInt32
      quoted = false
      escaped = false
      offset = start
      while offset < input.size
        byte = input[offset]
        if escaped
          escaped = false
        elsif quoted && byte == '\\'.ord
          escaped = true
        elsif byte == '"'.ord
          quoted = !quoted
        elsif !quoted && byte == delimiter
          return offset
        end
        offset += 1_u32
      end
      input.size.to_u32
    end

    # How specifically a media range names a media type (see `specificity`),
    # lowest first.
    NO_MATCH                     = -1
    TYPE_WITH_FOREIGN_PARAMETERS =  0
    ANY_TYPE                     =  1
    ANY_SUBTYPE                  =  2
    BARE_TYPE                    =  3
    TYPE_WITH_FORMAT_PARAMETERS  =  4

    # Yields each comma-separated media range of *accept*, without
    # surrounding whitespace, with its media type parameters and its `q`
    # weight in thousandths (see `read_parameters`). Empty ranges are
    # skipped.
    #
    # With *keeps_positive_weights*, a weight above 0 never counts as 0: one
    # that `quality_thousandths` reads as 0 is read again by
    # `positive_number_thousandths`.
    # collar: none, The controller and schema responders consume these entries. The controller specs cover quoted commas and escaped quotes.
    def self.each_media_range(accept : String, keeps_positive_weights : Bool = false, & : Bytes, Bytes, Int32 ->) : Nil
      header = accept.to_slice
      segment_start = 0
      while segment_start <= header.size
        segment_end = delimiter_offset(header, ','.ord.to_u8, segment_start.to_u32).to_i32
        segment = header[segment_start, segment_end - segment_start]
        segment_start = segment_end + 1

        parameters_index = segment.index(';'.ord.to_u8)
        media_range = trim(parameters_index ? segment[0, parameters_index] : segment)
        next if media_range.empty?

        if parameters_index
          quality, range_parameters = read_parameters(segment[parameters_index + 1..], keeps_positive_weights)
        else
          quality, range_parameters = 1000, Bytes.empty
        end
        yield media_range, range_parameters, quality
      end
    end

    # Returns what the block gives for the media range of *accept* with the
    # highest weight above 0 for which the block gives a value (RFC 9110
    # sections 12.4.2 and 12.5.1); the earlier range wins a tie. The block
    # gets each range's media type in lowercase, without its parameters.
    # Empty ranges are skipped (section 5.6.1) and a range weighted `q=0` is
    # never chosen. Returns nil when no range gives a value.
    #
    # ```
    # Amber::Support::AcceptHeader.preferred("application/json;q=0, text/html") { |type| type if type == "text/html" } # => "text/html"
    # ```
    # collar: none, internal; mime_types_spec.cr (get_request_format) and error_spec.cr (the error page) drive it through both boundary contexts
    def self.preferred(accept : String, & : String -> String?) : String?
      chosen = nil
      chosen_quality = 0
      each_media_range(accept) do |media_range, _, quality|
        next unless quality > chosen_quality
        if value = yield String.new(media_range).downcase
          chosen = value
          chosen_quality = quality
        end
      end
      chosen
    end

    # How specifically a media range (*media_range* with *range_parameters*)
    # names a format sent as *media_type* with *format_parameters*: one of
    # the constants above. Media types and parameters compare without
    # regard to ASCII case.
    #
    # RFC 9110 section 12.5.1 lets `text/html;level=1` take precedence only
    # for a representation with `level=1`, so the bare `text/html` range
    # governs a plain `text/html` format, and `text/*` or `*/*` do too. A
    # range whose parameters all appear on the format, such as
    # `application/json;charset=utf-8` for a format sent with that charset,
    # is the most specific match. A range with a parameter the format lacks
    # still applies when nothing else matches, so `text/html;level=1` alone
    # selects a plain `text/html` format.
    def self.specificity(media_range : Bytes, range_parameters : Bytes, media_type : Bytes, format_parameters : Bytes) : Int32
      if same_ascii_text?(media_range, media_type)
        return BARE_TYPE if range_parameters.empty?
        return TYPE_WITH_FORMAT_PARAMETERS if all_parameters_present?(range_parameters, format_parameters)
        return TYPE_WITH_FOREIGN_PARAMETERS
      end
      return ANY_TYPE if media_range == WILDCARD_MEDIA_RANGE

      slash_index = media_type.index('/'.ord.to_u8) || media_type.size
      is_type_wildcard = media_range.size == slash_index + 2 && media_range[slash_index] === '/' && media_range[slash_index + 1] === '*'
      return ANY_SUBTYPE if is_type_wildcard && same_ascii_text?(media_range[0, slash_index], media_type[0, slash_index])
      NO_MATCH
    end

    # How a matching range ranks when qualities tie between formats: a range
    # that names the type (with any parameters) over `type/*` over `*/*`.
    def self.range_rank(specificity : Int32) : Int32
      names_the_type = specificity == TYPE_WITH_FOREIGN_PARAMETERS || specificity == TYPE_WITH_FORMAT_PARAMETERS
      names_the_type ? BARE_TYPE : specificity
    end

    # Whether every `;`-separated `name=value` in *range_parameters* appears
    # in *format_parameters*. A quoted value equals its unquoted form.
    # collar: none, The controller checks format parameters through specificity. The quoted parameter and foreign-parameter specs cover its decisions.
    def self.all_parameters_present?(range_parameters : Bytes, format_parameters : Bytes) : Bool
      parameter_start = 0
      while parameter_start <= range_parameters.size
        parameter_end = delimiter_offset(range_parameters, ';'.ord.to_u8, parameter_start.to_u32).to_i32
        parameter = range_parameters[parameter_start, parameter_end - parameter_start]
        parameter_start = parameter_end + 1
        next if trim(parameter).empty?
        return false unless parameter_present?(parameter, format_parameters)
      end
      true
    end

    # collar: none, The controller and schema responders compare parameter lists through specificity. The controller tests cover quoted values.
    private def self.parameter_present?(parameter : Bytes, format_parameters : Bytes) : Bool
      name, value = name_and_value(parameter)
      parameter_start = 0
      while parameter_start <= format_parameters.size
        parameter_end = delimiter_offset(format_parameters, ';'.ord.to_u8, parameter_start.to_u32).to_i32
        format_parameter = format_parameters[parameter_start, parameter_end - parameter_start]
        parameter_start = parameter_end + 1
        format_name, format_value = name_and_value(format_parameter)
        return true if same_ascii_text?(name, format_name) && same_ascii_text?(value, format_value)
      end
      false
    end

    # Splits `name=value` into its trimmed name and its trimmed, unquoted
    # value.
    private def self.name_and_value(parameter : Bytes) : {Bytes, Bytes}
      equals_index = parameter.index('='.ord.to_u8)
      return {trim(parameter), Bytes.empty} unless equals_index
      value = trim(parameter[equals_index + 1..])
      is_quoted = value.size >= 2 && value[0] === '"' && value[-1] === '"'
      {trim(parameter[0, equals_index]), is_quoted ? value[1, value.size - 2] : value}
    end

    # Reads *parameters* (the text after a media range's first `;`). Returns
    # the `q` weight in thousandths, 0 to 1000 (1000 when absent, 0 when it
    # is not a number; the last `q` counts), and the media type parameters,
    # which are those before the first `q`. RFC 9110 ends a media range at
    # its weight, so parameters after the weight are ignored. For
    # *keeps_positive_weights*, see `each_media_range`.
    # collar: none, Both the route constraint and the controller score each parameter. Their specs assert quoted separators and zero weights.
    def self.read_parameters(parameters : Bytes, keeps_positive_weights : Bool = false) : {Int32, Bytes}
      quality = 1000
      media_type_parameters_end = parameters.size
      has_read_quality = false
      parameter_start = 0
      while parameter_start <= parameters.size
        parameter_end = delimiter_offset(parameters, ';'.ord.to_u8, parameter_start.to_u32).to_i32
        parameter = parameters[parameter_start, parameter_end - parameter_start]

        equals_index = parameter.index('='.ord.to_u8)
        name = trim(equals_index ? parameter[0, equals_index] : parameter)
        if name.size == 1 && (name[0] === 'q' || name[0] === 'Q')
          weight = equals_index ? trim(parameter[equals_index + 1..]) : Bytes.empty
          quality = quality_thousandths(weight)
          quality = positive_number_thousandths(weight) if quality == 0 && keeps_positive_weights
          media_type_parameters_end = Math.max(parameter_start - 1, 0) unless has_read_quality
          has_read_quality = true
        end
        parameter_start = parameter_end + 1
      end
      {quality, trim(parameters[0, media_type_parameters_end])}
    end

    # Reads a qvalue such as `0.5`, `.25` or `1` as thousandths, clamped to
    # 0 through 1000. Digits past the third decimal are ignored; any other
    # text makes the value 0.
    def self.quality_thousandths(value : Bytes) : Int32
      index = 0
      whole = 0
      digit_count = 0
      while index < value.size && (digit = value[index].unsafe_chr.to_i?)
        whole = Math.min(whole * 10 + digit, 1000)
        digit_count += 1
        index += 1
      end
      thousandths = 0
      if index < value.size && value[index] === '.'
        index += 1
        place = 100
        while index < value.size && (digit = value[index].unsafe_chr.to_i?)
          thousandths += digit * place
          place //= 10
          digit_count += 1
          index += 1
        end
      end
      return 0 unless index == value.size && digit_count > 0
      Math.min(whole * 1000 + thousandths, 1000)
    end

    # Reads any number above 0 that `String#to_f?` reads, such as `5e-1`,
    # `+0.5` or `0.0004`, as thousandths from 1 to 1000. Infinity is above 1,
    # so it counts as 1000, as `7` does. Zero, a negative number, NaN and any
    # other text are 0.
    def self.positive_number_thousandths(value : Bytes) : Int32
      number = String.new(value).to_f?
      return 0 unless number && number > 0
      (Math.min(number, 1.0) * 1000).round.to_i.clamp(1, 1000)
    end

    # Strips whitespace from both ends of *bytes*, as `String#strip` would:
    # ASCII whitespace (HTTP's spaces and tabs among it) in place, and
    # Unicode whitespace through `String#strip` when an end of what is left
    # is a non-ASCII byte, which is the only case that allocates.
    def self.trim(bytes : Bytes) : Bytes
      first = 0
      last = bytes.size
      while first < last && bytes[first].unsafe_chr.ascii_whitespace?
        first += 1
      end
      while last > first && bytes[last - 1].unsafe_chr.ascii_whitespace?
        last -= 1
      end
      trimmed = bytes[first, last - first]
      return trimmed if trimmed.empty? || (trimmed[0] < 0x80 && trimmed[-1] < 0x80)

      String.new(trimmed).strip.to_slice
    end

    # Whether *left* and *right* hold the same text, ignoring the case of
    # ASCII letters.
    def self.same_ascii_text?(left : Bytes, right : Bytes) : Bool
      return false unless left.size == right.size
      left.size.times do |index|
        return false unless ascii_downcase(left[index]) == ascii_downcase(right[index])
      end
      true
    end

    private def self.ascii_downcase(byte : UInt8) : UInt8
      'A'.ord <= byte <= 'Z'.ord ? byte + 32 : byte
    end
  end
end
