# Type coercion system for Schema API
# Provides flexible and extensible type conversion from strings to Crystal types
module Amber::Schema
  module TypeCoercion
    # Alias for custom coercion functions
    alias CoercionFunction = Proc(JSON::Any, JSON::Any?)

    # Registry for custom type coercion functions
    @@custom_coercions = {} of String => CoercionFunction

    # Common boolean string representations
    TRUE_VALUES  = {"true", "1", "yes", "y", "on", "t", "enabled", "active"}
    FALSE_VALUES = {"false", "0", "no", "n", "off", "f", "disabled", "inactive"}

    # Common time formats for parsing
    TIME_FORMATS = [
      "%Y-%m-%dT%H:%M:%S.%LZ",   # ISO8601 with milliseconds and Z
      "%Y-%m-%dT%H:%M:%S.%L%:z", # ISO8601 with milliseconds and timezone
      "%Y-%m-%dT%H:%M:%S%:z",    # ISO8601 with timezone
      "%Y-%m-%dT%H:%M:%SZ",      # ISO8601 with Z
      "%Y-%m-%d %H:%M:%S",       # Common format
      "%Y-%m-%d %H:%M:%S %z",    # Common format with timezone
      "%Y-%m-%d %H:%M:%S.%L",    # Common format with milliseconds
      "%Y/%m/%d %H:%M:%S",       # Alternative format
      "%Y-%m-%d",                # Date only (unambiguous)
      "%Y/%m/%d",                # Date only with slashes (unambiguous)
      "%m/%d/%Y %H:%M:%S",       # American format
      "%d/%m/%Y %H:%M:%S",       # European format
      "%m-%d-%Y",                # American date
      "%d-%m-%Y",                # European date
      "%m/%d/%Y",                # American date with slashes
      "%d/%m/%Y",                # European date with slashes
    ]

    # Converts a submitted field according to its declared type.
    def self.coerce(value : JSON::Any, target_type : String) : JSON::Any?
      # Return nil if value is null
      return if value.raw.nil?

      # Check for custom coercion first
      if custom_func = @@custom_coercions[target_type]?
        return custom_func.call(value)
      end

      # Handle built-in types, normalizing optional root `::` qualifiers.
      normalized_type = target_type.lchop("::")
      case normalized_type
      when "String"
        coerce_to_string(value)
      when "Int32", "Int64", "Float32", "Float64", "Bool", "Time"
        coerce_numeric_input(value, normalized_type)
      when "UUID"
        coerce_to_uuid(value)
      when "JSON::Any"
        value
      else
        if element_type = TypeNames.array_element_type(normalized_type)
          coerce_to_array(value, element_type)
        elsif value_type = TypeNames.string_hash_value_type(normalized_type.starts_with?("Hash(::String, ") ? "Hash(String, #{normalized_type[15..]}" : normalized_type)
          coerce_to_hash(value, value_type)
        end
      end
    rescue
      nil
    end

    # Selects the declared type before interpreting numeric form text.
    private def self.coerce_numeric_input(value : JSON::Any, type : String) : JSON::Any?
      case type
      when "Int32"
        coerce_to_int32(value)
      when "Int64"
        coerce_to_int64(value)
      when "Float32"
        coerce_to_float32(value)
      when "Float64"
        coerce_to_float64(value)
      when "Bool"
        coerce_to_bool(value)
      when "Time"
        coerce_to_time(value)
      end
    end

    # Register a custom coercion function for a type
    def self.register(type : String, &block : JSON::Any -> JSON::Any?)
      @@custom_coercions[type] = block
    end

    # Clear all custom coercions
    def self.clear_custom_coercions
      @@custom_coercions.clear
    end

    # Coercion implementations for built-in types

    private def self.coerce_to_string(value : JSON::Any) : JSON::Any?
      case raw = value.raw
      when String
        value
      when Number
        JSON::Any.new(raw.to_s)
      when Bool
        JSON::Any.new(raw.to_s)
      end
    end

    # Parses decimal and exponent notation exactly, so a fractional tail
    # cannot disappear through Float64 rounding. Only the final 19 digits
    # can reach Int64 conversion, even with an enormous positive exponent.
    private def self.parse_integral_text(text : String) : Int64?
      if integer = text.to_i64?
        return integer
      end
      mantissa, marker, power = text.downcase.partition('e')
      exponent = 0_i32
      unless marker.empty?
        parsed = power.to_i32?(whitespace: false)
        return unless parsed
        exponent = parsed
      end

      # Preserve the stricter exponent grammar, including its last digit.
      scale_mantissa(marker.empty? ? mantissa.strip : mantissa, exponent)
    end

    private def self.scale_mantissa(mantissa : String, exponent : Int32) : Int64?
      negative = mantissa.starts_with?('-')
      if negative || mantissa.starts_with?('+')
        mantissa = mantissa.byte_slice(1, mantissa.bytesize - 1)
      end
      whole, _, fraction = mantissa.partition('.')
      return if whole.empty? && fraction.empty?
      digits = whole + fraction
      digits.each_byte do |byte|
        return unless 48_u8 <= byte <= 57_u8
      end

      significant = digits.lstrip('0')
      return 0_i64 if significant.empty?
      coefficient = significant.rstrip('0')
      trailing = significant.bytesize.to_u32 - coefficient.bytesize.to_u32
      shift = exponent.to_i64 - fraction.bytesize.to_i64 + trailing.to_i64
      return if shift < 0 || coefficient.bytesize.to_i64 + shift > 19

      magnitude = coefficient + "0" * shift.to_u8
      (negative ? "-#{magnitude}" : magnitude).to_i64?
    end

    private def self.coerce_to_int32(value : JSON::Any) : JSON::Any?
      case raw = value.raw
      when Int32
        value
      when Int64
        if raw >= Int32::MIN && raw <= Int32::MAX
          JSON::Any.new(raw.to_i32)
        end
      when Float32, Float64
        int_value = whole_int64(raw)
        if int_value && Int32::MIN <= int_value <= Int32::MAX
          JSON::Any.new(int_value.to_i32)
        end
      when String
        if int_value = parse_integral_text(raw)
          return unless Int32::MIN <= int_value <= Int32::MAX
          JSON::Any.new(int_value.to_i32)
        end
      end
    end

    private def self.coerce_to_int64(value : JSON::Any) : JSON::Any?
      case raw = value.raw
      when Int64
        value
      when Int32
        JSON::Any.new(raw.to_i64)
      when Float32, Float64
        if int_value = whole_int64(raw)
          JSON::Any.new(int_value)
        end
      when String
        if int_value = parse_integral_text(raw)
          JSON::Any.new(int_value)
        end
      end
    end

    # 2 to the 63rd power, the first Float64 above every Int64.
    private FIRST_FLOAT_ABOVE_INT64 = 9_223_372_036_854_775_808.0
    private FORM_YEARS              = 1000_u16..9999_u16

    # Returns *number* as an Int64, or nil when it has a fraction or an Int64
    # cannot hold it. NaN and the infinities fail the range check.
    private def self.whole_int64(number : Float32 | Float64) : Int64?
      return unless number >= -FIRST_FLOAT_ABOVE_INT64 && number < FIRST_FLOAT_ABOVE_INT64
      return unless number == number.trunc

      number.to_i64
    end

    private def self.coerce_to_float32(value : JSON::Any) : JSON::Any?
      case raw = value.raw
      when Float32
        raw.finite? ? value : nil
      when Float64
        converted = raw.to_f32
        converted.finite? ? JSON::Any.new(converted) : nil
      when Int32, Int64
        converted = raw.to_f32
        converted.finite? ? JSON::Any.new(converted) : nil
      when String
        # Handle empty string
        return if raw.empty?

        # Try to parse
        if float_value = raw.to_f32?
          float_value.finite? ? JSON::Any.new(float_value) : nil
        end
      end
    end

    private def self.coerce_to_float64(value : JSON::Any) : JSON::Any?
      case raw = value.raw
      when Float64
        raw.finite? ? value : nil
      when Float32
        raw.finite? ? JSON::Any.new(raw.to_f64) : nil
      when Int32, Int64
        JSON::Any.new(raw.to_f64)
      when String
        # Handle empty string
        return if raw.empty?

        # Try to parse
        if float_value = raw.to_f64?
          float_value.finite? ? JSON::Any.new(float_value) : nil
        end
      end
    end

    private def self.coerce_to_bool(value : JSON::Any) : JSON::Any?
      case raw = value.raw
      when Bool
        value
      when String
        normalized = raw.downcase.strip

        if TRUE_VALUES.includes?(normalized)
          JSON::Any.new(true)
        elsif FALSE_VALUES.includes?(normalized)
          JSON::Any.new(false)
        elsif Parser::FormKey.decimal?(normalized.lchop('+'))
          case parse_integral_text(raw)
          when 0_i64 then JSON::Any.new(false)
          when 1_i64 then JSON::Any.new(true)
          end
        end
      when Int32, Int64, Float32, Float64
        case raw
        when 0 then JSON::Any.new(false)
        when 1 then JSON::Any.new(true)
        end
      end
    end

    private def self.coerce_to_time(value : JSON::Any) : JSON::Any?
      case raw = value.raw
      when String
        # Handle empty string
        return if raw.empty?

        seconds_text = raw.strip
        if Parser::FormKey.integer?(seconds_text.lchop('+')) && (seconds = seconds_text.to_i64?)
          return coerce_to_time(JSON::Any.new(seconds))
        end
        zoned_raw = with_utc_zone(raw)
        if Amber::Support::TextFormats.iso8601_datetime?(zoned_raw, allow_space_separator: true)
          if zoned_raw == raw
            if timestamp = normalize_timestamp(raw)
              return JSON::Any.new(timestamp)
            end
          elsif time = parse_strict_iso8601(zoned_raw)
            return JSON::Any.new(format_rfc3339(time)) if supported_form_year?(time)
          end
          return
        end

        parse_form_time(raw)
      when Int32, Int64
        # Treat as Unix timestamp
        begin
          time = Time.unix(raw.to_i64)
          JSON::Any.new(time.to_rfc3339)
        rescue ArgumentError | OverflowError
          # Outside the years 1 to 9999, or past Int64 once the epoch is added.
          nil
        end
      end
    end

    private def self.parse_form_time(raw : String) : JSON::Any?
      # Try parsing with each non-ISO format, verifying full-string consumption
      # so trailing garbage or invalid timestamps are never truncated.
      # One-digit fields such as `1/5/2026` are padded for that check, since
      # every format writes at least two digits.
      padded_raw = pad_single_digits(raw)
      has_iso_t = raw.includes?('T')
      TIME_FORMATS.each do |format|
        next if !has_iso_t && format.includes?('T')
        begin
          time = Time.parse(raw, format, Time::Location::UTC)
          # Reject out-of-range offsets such as +2400 accepted by POSIX TZ.
          next unless time.offset.abs < 86_400
          # Validate the parsed time makes sense (year should be reasonable)
          # and consumed the entire string without ignoring trailing text.
          if supported_form_year?(time) && time.to_s(format) == padded_raw
            return JSON::Any.new(format_rfc3339(time))
          end
        rescue Time::Format::Error | Time::Error | ArgumentError
          # Continue to next format
        end
      end

      nil
    end

    # Returns *text* with the UTC zone added when it is a date and time with no
    # zone, such as `2026-01-15T10:30:00` or the `2026-01-15T10:30` a browser's
    # `datetime-local` field sends. Any other text comes back unchanged.
    private def self.with_utc_zone(text : String) : String
      is_minute_precision = text.bytesize == "2026-01-15T10:30".bytesize
      zoned_text = is_minute_precision ? "#{text}:00Z" : "#{text}Z"
      Amber::Support::TextFormats.iso8601_datetime?(zoned_text, allow_space_separator: true) ? zoned_text : text
    end

    # Writes each digit that stands alone as two digits: `1/5/2026` becomes
    # `01/05/2026`.
    private def self.pad_single_digits(text : String) : String
      String.build(text.bytesize + 4) do |io|
        previous_is_digit = false
        reader = Char::Reader.new(text)
        while reader.has_next?
          char = reader.current_char
          next_char = reader.next_char
          is_digit = char.ascii_number?
          io << '0' if is_digit && !previous_is_digit && !next_char.ascii_number?
          io << char
          previous_is_digit = is_digit
        end
      end
    end

    # Crystal Time starts at 0001. Validate 0000 and 0001 one Gregorian
    # cycle later so offsets can cross their shared boundary in either
    # direction. The largest offset moves the date by at most one day.
    private def self.normalize_timestamp(text : String) : String?
      if text.starts_with?("0000-") || text.starts_with?("0001-")
        shifted = parse_strict_iso8601("04" + text.byte_slice(2_u8))
        return unless shifted && shifted.to_utc.year >= 400_u16

        return "00" + format_rfc3339(shifted).byte_slice(2_u8)
      end

      time = parse_strict_iso8601(text)
      return unless time && time.to_utc.year <= 9999_u16

      format_rfc3339(time)
    end

    private def self.parse_strict_iso8601(raw : String) : Time?
      Time.parse_rfc3339(raw)
    rescue Time::Format::Error
      begin
        Time.parse_iso8601(raw)
      rescue Time::Format::Error | Time::Error | ArgumentError
        nil
      end
    rescue Time::Error | ArgumentError
      nil
    end

    # Years 1000 to 9999 both as written and after the move to UTC, so an
    # offset never carries the normalized timestamp outside the range.
    private def self.supported_form_year?(time : Time) : Bool
      FORM_YEARS.includes?(time.year) && FORM_YEARS.includes?(time.to_utc.year)
    end

    # Crystal's `Time#to_rfc3339` accepts only 0, 3, 6, or 9 fraction digits.
    private def self.format_rfc3339(time : Time) : String
      nanosecond = time.nanosecond
      return time.to_rfc3339 if nanosecond == 0

      fraction_digits = if nanosecond % 1_000_000 == 0
                          3
                        elsif nanosecond % 1_000 == 0
                          6
                        else
                          9
                        end
      time.to_rfc3339(fraction_digits: fraction_digits)
    end

    # :nodoc:
    # Shared facts for the one UUID rule used by typed `UUID` fields,
    # `format: "uuid"` and `Validator::Format` (RFC 9562 section 4, RFC 8141
    # section 3.1).
    module UUIDRule
      # Accepted UUID spellings and their exact byte lengths.
      enum Form : UInt8
        Compact    = 32_u8
        Hyphenated = 36_u8
        Urn        = 45_u8
      end

      # Canonical lowercase URN prefix bytes (`urn:uuid:`).
      URN_PREFIX = "urn:uuid:"

      # Byte length of `URN_PREFIX`.
      URN_PREFIX_BYTES = 9_u8

      # Byte offsets of the four `-` separators inside the 36-byte hyphenated form.
      HYPHEN_OFFSETS = {8_u8, 13_u8, 18_u8, 23_u8}

      # ASCII byte of the RFC 9562 section 4 separator (`-`).
      HYPHEN_BYTE = '-'.ord.to_u8

      # Byte offsets of the 16 hex-digit pairs inside the 36-byte hyphenated form.
      HYPHENATED_PAIR_OFFSETS = {
        0_u8, 2_u8, 4_u8, 6_u8,
        9_u8, 11_u8, 14_u8, 16_u8,
        19_u8, 21_u8, 24_u8, 26_u8,
        28_u8, 30_u8, 32_u8, 34_u8,
      }

      # Number of decoded UUID bytes (128 bits).
      DECODED_BYTES = 16_u8
    end

    # The UUID that *text* spells, or `nil`. Accepts 32 hex digits, the
    # 36-byte hyphenated form (RFC 9562 section 4) and that form after a
    # `urn:uuid:` prefix, with the hex digits and the prefix in either case
    # (RFC 8141 section 3.1). Typed `UUID` fields, the `format: "uuid"` check
    # and `Validator::Format` all use it through `UUIDRule`, so they accept the
    # same text.
    def self.parse_uuid?(text : String) : UUID?
      bytes = text.to_slice
      form = uuid_form_for_bytesize(bytes.size.to_u32)
      return unless form

      case form
      when UUIDRule::Form::Compact
        parse_compact_uuid_bytes?(bytes)
      when UUIDRule::Form::Hyphenated
        parse_hyphenated_uuid_bytes?(bytes)
      when UUIDRule::Form::Urn
        return unless uuid_urn_prefix?(bytes)

        parse_hyphenated_uuid_bytes?(bytes[UUIDRule::URN_PREFIX_BYTES, UUIDRule::Form::Hyphenated.value])
      end
    end

    # Returns the accepted UUID form matching *byte_length*, or `nil`.
    private def self.uuid_form_for_bytesize(byte_length : UInt32) : UUIDRule::Form?
      case byte_length
      when UUIDRule::Form::Compact.value.to_u32
        UUIDRule::Form::Compact
      when UUIDRule::Form::Hyphenated.value.to_u32
        UUIDRule::Form::Hyphenated
      when UUIDRule::Form::Urn.value.to_u32
        UUIDRule::Form::Urn
      end
    end

    # Returns `true` when the first `UUIDRule::URN_PREFIX_BYTES` bytes of *bytes*
    # match `UUIDRule::URN_PREFIX` under ASCII case-insensitivity (RFC 8141 section 3.1).
    private def self.uuid_urn_prefix?(bytes : Bytes) : Bool
      return false if bytes.size.to_u32 < UUIDRule::URN_PREFIX_BYTES.to_u32

      expected = UUIDRule::URN_PREFIX.to_slice
      UUIDRule::URN_PREFIX_BYTES.times do |index|
        return false unless ascii_lowercase_byte(bytes[index]) == expected[index]
      end
      true
    end

    # Lowercases an ASCII uppercase letter byte (`A`..`Z`); leaves all other bytes unchanged.
    private def self.ascii_lowercase_byte(byte : UInt8) : UInt8
      (byte >= 'A'.ord.to_u8 && byte <= 'Z'.ord.to_u8) ? (byte + 32_u8) : byte
    end

    # Decodes one ASCII hexadecimal digit byte to `0_u8..15_u8`, or `nil`.
    private def self.hex_nibble?(byte : UInt8) : UInt8?
      if byte >= '0'.ord.to_u8 && byte <= '9'.ord.to_u8
        byte - '0'.ord.to_u8
      elsif byte >= 'a'.ord.to_u8 && byte <= 'f'.ord.to_u8
        byte - 'a'.ord.to_u8 + 10_u8
      elsif byte >= 'A'.ord.to_u8 && byte <= 'F'.ord.to_u8
        byte - 'A'.ord.to_u8 + 10_u8
      end
    end

    # Decodes 32 ASCII hex bytes into a `UUID`, or `nil`.
    private def self.parse_compact_uuid_bytes?(bytes : Bytes) : UUID?
      uuid_bytes = uninitialized StaticArray(UInt8, 16)
      UUIDRule::DECODED_BYTES.times do |pair_index|
        offset = pair_index * 2_u8
        high = hex_nibble?(bytes[offset])
        low = hex_nibble?(bytes[offset + 1_u8])
        return unless high && low

        uuid_bytes[pair_index] = (high << 4) | low
      end
      UUID.new(uuid_bytes)
    end

    # Decodes 36 RFC 9562 section 4 bytes (hyphenated) into a `UUID`, or `nil`.
    private def self.parse_hyphenated_uuid_bytes?(bytes : Bytes) : UUID?
      UUIDRule::HYPHEN_OFFSETS.each do |offset|
        return unless bytes[offset] == UUIDRule::HYPHEN_BYTE
      end

      uuid_bytes = uninitialized StaticArray(UInt8, 16)
      UUIDRule::HYPHENATED_PAIR_OFFSETS.each_with_index do |offset, pair_index|
        high = hex_nibble?(bytes[offset])
        low = hex_nibble?(bytes[offset + 1_u8])
        return unless high && low

        uuid_bytes[pair_index] = (high << 4) | low
      end
      UUID.new(uuid_bytes)
    end

    private def self.coerce_to_uuid(value : JSON::Any) : JSON::Any?
      raw = value.raw
      return unless raw.is_a?(String)

      if uuid = parse_uuid?(raw)
        JSON::Any.new(uuid.to_s)
      end
    end

    private def self.coerce_to_file(value : JSON::Any) : JSON::Any?
      case raw = value.raw
      when Hash
        # This should be a file upload hash with filename, content_type, etc
        hash_value = raw.as(Hash(String, JSON::Any))

        # Validate that it has the expected file upload structure
        if hash_value.has_key?("filename") && hash_value.has_key?("content")
          value # Return the file data as-is
        end
      end
    end

    private def self.coerce_to_array(value : JSON::Any, element_type : String) : JSON::Any?
      normalized_element = element_type.lchop("::")
      case raw = value.raw
      when Array
        return value if normalized_element == "JSON::Any"
        # Already an array, coerce elements
        coerced_elements = [] of JSON::Any
        raw.each do |element|
          if coerced = coerce(element, element_type)
            coerced_elements << coerced
          else
            return
          end
        end

        JSON::Any.new(coerced_elements)
      when String
        # The schema uses JSON::Any to carry fields of different declared
        # types. A generic element keeps the original numeric form text.
        # A concrete element chooses its conversion before JSON decoding.
        if Parser::FormKey.decimal?(raw.strip.lchop('+'))
          element = coerce(value, element_type)
          return element ? JSON::Any.new([element]) : nil
        end

        # Quoted commas belong to the decoded JSON string. Split only
        # when the submitted value has no JSON representation.
        begin
          parsed = JSON.parse(raw)
        rescue JSON::ParseException
          return coerce_delimited_elements(raw, element_type)
        end
        return coerce_to_array(parsed, element_type) if parsed.as_a?
        element = coerce(parsed, element_type)
        element ? JSON::Any.new([element]) : nil
      end
    end

    private def self.coerce_delimited_elements(text : String, element_type : String) : JSON::Any?
      case element_type.lchop("::")
      when "String", "Int32", "Int64", "Float32", "Float64"
        list_of_elements = [] of JSON::Any
        text.split(',') do |element_text|
          converted = coerce(JSON::Any.new(element_text.strip), element_type)
          return unless converted
          list_of_elements << converted
        end
        JSON::Any.new(list_of_elements)
      end
    end

    private def self.coerce_to_hash(value : JSON::Any, value_type : String) : JSON::Any?
      case raw = value.raw
      when Hash
        # Already a hash, coerce values
        coerced_hash = {} of String => JSON::Any

        raw.each do |key, val|
          key_str = key.to_s
          # Special handling for JSON::Any - don't coerce, just keep as-is
          if value_type.lchop("::") == "JSON::Any"
            coerced_hash[key_str] = val.is_a?(JSON::Any) ? val : JSON::Any.new(val)
          elsif coerced = coerce(val, value_type)
            coerced_hash[key_str] = coerced
          else
            return
          end
        end

        JSON::Any.new(coerced_hash)
      when String
        # Try to parse as JSON object
        begin
          parsed = JSON.parse(raw)
          if parsed.as_h?
            coerce_to_hash(parsed, value_type)
          end
        rescue
          nil
        end
      end
    end

    # Error information for coercion failures
    struct CoercionError
      getter field : String
      getter source_type : String
      getter target_type : String
      getter value : String

      def initialize(@field : String, @source_type : String, @target_type : String, @value : String)
      end

      def message : String
        "Cannot coerce #{field} from #{source_type} (#{value}) to #{target_type}"
      end
    end

    # Utility method to check if a value can be coerced to a type
    def self.can_coerce?(value : JSON::Any, target_type : String) : Bool
      !coerce(value, target_type).nil?
    end

    # Get a descriptive error for a failed coercion
    def self.coercion_error(field : String, value : JSON::Any, target_type : String) : CoercionError
      source_type = case value.raw
                    when String  then "String"
                    when Int32   then "Int32"
                    when Int64   then "Int64"
                    when Float32 then "Float32"
                    when Float64 then "Float64"
                    when Bool    then "Bool"
                    when Array   then "Array"
                    when Hash    then "Hash"
                    when Nil     then "Nil"
                    else              value.raw.class.to_s
                    end

      CoercionError.new(
        field: field,
        source_type: source_type,
        target_type: target_type,
        value: value.to_s
      )
    end
  end
end
