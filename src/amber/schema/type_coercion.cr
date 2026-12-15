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

    # Main coercion method
    def self.coerce(value : JSON::Any, target_type : String) : JSON::Any?
      # Return nil if value is null
      return nil if value.raw.nil?

      # Check for custom coercion first
      if custom_func = @@custom_coercions[target_type]?
        return custom_func.call(value)
      end

      # Handle built-in types, normalizing optional root `::` qualifiers.
      normalized_type = target_type.lchop("::")
      case normalized_type
      when "String"
        coerce_to_string(value)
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
      when "UUID"
        coerce_to_uuid(value)
      when "JSON::Any"
        value
      else
        if element_type = TypeNames.array_element_type(normalized_type)
          coerce_to_array(value, element_type)
        elsif value_type = TypeNames.string_hash_value_type(normalized_type.starts_with?("Hash(::String, ") ? "Hash(String, #{normalized_type[15..]}" : normalized_type)
          coerce_to_hash(value, value_type)
        else
          # Unknown types require an explicitly registered coercion. Silently
          # accepting them would make a declared schema appear stricter than it is.
          nil
        end
      end
    rescue
      nil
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
      else
        nil
      end
    end

    private def self.coerce_to_int32(value : JSON::Any) : JSON::Any?
      case raw = value.raw
      when Int32
        value
      when Int64
        if raw >= Int32::MIN && raw <= Int32::MAX
          JSON::Any.new(raw.to_i32)
        else
          nil
        end
      when Float32, Float64
        int_value = whole_int64(raw)
        if int_value && Int32::MIN <= int_value <= Int32::MAX
          JSON::Any.new(int_value.to_i32)
        else
          nil
        end
      when String
        # Handle empty string
        return nil if raw.empty?

        # Try to parse
        if int_value = raw.to_i32?
          JSON::Any.new(int_value)
        else
          nil
        end
      else
        nil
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
        else
          nil
        end
      when String
        # Handle empty string
        return nil if raw.empty?

        # Try to parse
        if int_value = raw.to_i64?
          JSON::Any.new(int_value)
        else
          nil
        end
      else
        nil
      end
    end

    # 2 to the 63rd power, the first Float64 above every Int64.
    private FIRST_FLOAT_ABOVE_INT64 = 9_223_372_036_854_775_808.0
    private SUPPORTED_YEARS         = 1000..9999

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
        return nil if raw.empty?

        # Try to parse
        if float_value = raw.to_f32?
          float_value.finite? ? JSON::Any.new(float_value) : nil
        else
          nil
        end
      else
        nil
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
        return nil if raw.empty?

        # Try to parse
        if float_value = raw.to_f64?
          float_value.finite? ? JSON::Any.new(float_value) : nil
        else
          nil
        end
      else
        nil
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
        else
          nil
        end
      when Int32, Int64
        case raw
        when 0
          JSON::Any.new(false)
        when 1
          JSON::Any.new(true)
        else
          nil
        end
      when Float32, Float64
        case raw
        when 0.0
          JSON::Any.new(false)
        when 1.0
          JSON::Any.new(true)
        else
          nil
        end
      else
        nil
      end
    end

    private def self.coerce_to_time(value : JSON::Any) : JSON::Any?
      case raw = value.raw
      when String
        # Handle empty string
        return nil if raw.empty?

        zoned_raw = with_utc_zone(raw)
        if Amber::Support::TextFormats.iso8601_datetime?(zoned_raw, allow_space_separator: true)
          if time = parse_strict_iso8601(zoned_raw)
            return JSON::Any.new(format_rfc3339(time)) if supported_year?(time)
          end
          return nil
        end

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
            if supported_year?(time) && time.to_s(format) == padded_raw
              return JSON::Any.new(format_rfc3339(time))
            end
          rescue Time::Format::Error | Time::Error | ArgumentError
            # Continue to next format
          end
        end

        nil
      when Int32, Int64
        # Treat as Unix timestamp
        begin
          time = Time.unix(raw.to_i64)
          JSON::Any.new(time.to_rfc3339)
        rescue ArgumentError | OverflowError
          # Outside the years 1 to 9999, or past Int64 once the epoch is added.
          nil
        end
      else
        nil
      end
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
    private def self.supported_year?(time : Time) : Bool
      SUPPORTED_YEARS.includes?(time.year) && SUPPORTED_YEARS.includes?(time.to_utc.year)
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

    private def self.coerce_to_uuid(value : JSON::Any) : JSON::Any?
      raw = value.raw
      return unless raw.is_a?(String)

      # Validate the URN payload through the same RFC 9562 §4 parser
      # as a bare UUID. Crystal's URN branch skips the separator bytes.
      case raw.bytesize
      when 32, 36
        text = raw
      when 45
        return unless raw.starts_with?("urn:uuid:")
        text = raw.byte_slice(9, 36)
      else
        return
      end

      if uuid = UUID.parse?(text)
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
        else
          nil
        end
      else
        nil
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
            return nil
          end
        end

        JSON::Any.new(coerced_elements)
      when String
        # Try to parse as JSON array
        begin
          parsed = JSON.parse(raw)
          if parsed_array = parsed.as_a?
            coerce_to_array(parsed, element_type)
          else
            # Parsed as JSON but not an array, wrap it
            if coerced = coerce(parsed, element_type)
              JSON::Any.new([coerced])
            else
              nil
            end
          end
        rescue
          # Not valid JSON, try comma-separated values for simple types
          case normalized_element
          when "String", "Int32", "Int64", "Float32", "Float64"
            elements = raw.split(',').map(&.strip)
            coerced_elements = [] of JSON::Any
            elements.each do |elem|
              if coerced = coerce(JSON::Any.new(elem), element_type)
                coerced_elements << coerced
              else
                return nil
              end
            end
            JSON::Any.new(coerced_elements)
          else
            nil
          end
        end
      else
        nil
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
            return nil
          end
        end

        JSON::Any.new(coerced_hash)
      when String
        # Try to parse as JSON object
        begin
          parsed = JSON.parse(raw)
          if parsed_hash = parsed.as_h?
            coerce_to_hash(parsed, value_type)
          else
            nil
          end
        rescue
          nil
        end
      else
        nil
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
