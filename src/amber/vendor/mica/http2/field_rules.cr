module Amber::Mica::HTTP2
  # The field rules of RFC 9113 sections 8.2 and 8.3, which make a request
  # or response malformed (a stream error of type PROTOCOL_ERROR). The
  # connection core applies them to every header block it receives; they
  # are public so an HTTP/1.1-to-HTTP/2 bridge can check fields the same
  # way.
  #
  # ```
  # list = [Amber::Mica::HPACK::Header.new(":method", "GET"), Amber::Mica::HPACK::Header.new(":path", "/")]
  # Amber::Mica::HTTP2::FieldRules.check_request(list).violation # => "Request has no :scheme"
  # ```
  module FieldRules
    # Fields that only mean something to one HTTP/1.1 connection (section
    # 8.2.2).
    CONNECTION_SPECIFIC_NAMES = {"connection", "keep-alive", "proxy-connection", "transfer-encoding", "upgrade"}

    # The request pseudo-header fields (section 8.3.1).
    REQUEST_PSEUDO_NAMES = {":method", ":scheme", ":authority", ":path"}

    # What checking one header block found: the first rule it breaks, or
    # nil, and the `content-length` it declares, or nil.
    record Result, violation : String?, content_length : Int64? = nil do
      # Returns true when the block breaks no rule.
      def valid? : Bool
        @violation.nil?
      end
    end

    # Checks a request's header block (section 8.3.1).
    def self.check_request(list_of_headers : Array(HPACK::Header)) : Result
      method = scheme = authority = path = host = nil
      content_length = nil
      regular_seen = false
      list_of_headers.each do |header|
        name = header.name
        if violation = field_violation(header)
          return Result.new(violation)
        end
        if name.starts_with?(':')
          return Result.new("Pseudo-header field #{name} after a regular field") if regular_seen
          case name
          when ":method"
            return Result.new("Duplicate :method") if method
            method = header.value
          when ":scheme"
            return Result.new("Duplicate :scheme") if scheme
            scheme = header.value
          when ":authority"
            return Result.new("Duplicate :authority") if authority
            authority = header.value
          when ":path"
            return Result.new("Duplicate :path") if path
            path = header.value
          else
            return Result.new("Pseudo-header field #{name} is not a request field")
          end
          next
        end
        regular_seen = true
        if violation = regular_field_violation(header)
          return Result.new(violation)
        end
        case name
        when "host"
          return Result.new("Duplicate host") if host
          host = header.value
        when "content-length"
          parsed = merge_content_length(content_length, header.value)
          return Result.new("Invalid content-length #{header.value.inspect}") unless parsed
          content_length = parsed
        end
      end
      return Result.new("Request has no :method") unless method
      if method == "CONNECT"
        # Section 8.5: CONNECT carries only :method and :authority.
        return Result.new("CONNECT request has no :authority") unless authority
        return Result.new("CONNECT request carries :scheme or :path") if scheme || path
      else
        return Result.new("Request has no :scheme") unless scheme
        return Result.new("Request has no :path") unless path
        if scheme == "http" || scheme == "https"
          return Result.new("Empty :path") if path.empty?
          unless path.starts_with?('/') || (path == "*" && method == "OPTIONS")
            return Result.new(":path #{path.inspect} is neither origin-form nor * for OPTIONS")
          end
        end
      end
      if authority
        return Result.new(":authority carries userinfo") if authority.includes?('@')
        if host && !host.compare(authority, case_insensitive: true).zero?
          return Result.new("host #{host.inspect} differs from :authority #{authority.inspect}")
        end
      end
      Result.new(nil, content_length)
    end

    # Checks a response's header block (section 8.3.2).
    def self.check_response(list_of_headers : Array(HPACK::Header)) : Result
      status = nil
      content_length = nil
      regular_seen = false
      list_of_headers.each do |header|
        name = header.name
        if violation = field_violation(header)
          return Result.new(violation)
        end
        if name.starts_with?(':')
          return Result.new("Pseudo-header field #{name} after a regular field") if regular_seen
          return Result.new("Pseudo-header field #{name} is not a response field") unless name == ":status"
          return Result.new("Duplicate :status") if status
          status = header.value
          next
        end
        regular_seen = true
        if violation = regular_field_violation(header)
          return Result.new(violation)
        end
        if name == "content-length"
          parsed = merge_content_length(content_length, header.value)
          return Result.new("Invalid content-length #{header.value.inspect}") unless parsed
          content_length = parsed
        end
      end
      return Result.new("Response has no :status") unless status
      unless status.size == 3 && status.each_char.all?(&.ascii_number?) && status[0] != '0'
        return Result.new(":status #{status.inspect} is not a three-digit code")
      end
      Result.new(nil, content_length)
    end

    # Checks a trailer block: regular fields only (section 8.1).
    def self.check_trailers(list_of_headers : Array(HPACK::Header)) : Result
      list_of_headers.each do |header|
        if violation = field_violation(header)
          return Result.new(violation)
        end
        return Result.new("Pseudo-header field #{header.name} in trailers") if header.name.starts_with?(':')
        if violation = regular_field_violation(header)
          return Result.new(violation)
        end
      end
      Result.new(nil)
    end

    # Returns the rule of section 8.2.1 that *header*'s name or value
    # breaks, or nil. A name is not empty, holds no byte in 0x00 to 0x20,
    # 'A' to 'Z' or 0x7f to 0xff, and holds a colon only as the first byte
    # of a pseudo-header field. A value holds no NUL, CR or LF and neither
    # starts nor ends with a space or tab.
    def self.field_violation(header : HPACK::Header) : String?
      name = header.name
      return "Empty field name" if name.empty?
      name.to_slice.each_with_index do |byte, index|
        if byte <= 0x20 || (0x41 <= byte <= 0x5a) || byte >= 0x7f || (byte == 0x3a && index > 0)
          return "Field name #{name.inspect} holds byte 0x#{byte.to_s(16).rjust(2, '0')}"
        end
      end
      value = header.value.to_slice
      value.each do |byte|
        return "Field #{name} has a NUL, CR or LF in its value" if byte == 0 || byte == 0x0a || byte == 0x0d
      end
      unless value.empty?
        first = value[0]
        last = value[value.size - 1]
        if first == 0x20 || first == 0x09 || last == 0x20 || last == 0x09
          return "Field #{name} value starts or ends with whitespace"
        end
      end
      nil
    end

    # Returns the rule of section 8.2.2 a regular field breaks, or nil:
    # connection-specific fields are forbidden and TE may only be
    # "trailers".
    def self.regular_field_violation(header : HPACK::Header) : String?
      name = header.name
      return "Connection-specific field #{name}" if CONNECTION_SPECIFIC_NAMES.includes?(name)
      return "TE field with a value other than trailers" if name == "te" && header.value != "trailers"
      nil
    end

    # Parses a `content-length` value, which may repeat one length in a
    # comma-separated list (RFC 9110, section 8.6), and merges it with an
    # earlier one. Returns nil when it is not a length or disagrees.
    def self.merge_content_length(earlier : Int64?, value : String) : Int64?
      length = earlier
      value.split(',') do |part|
        digits = part.strip(' ')
        return nil if digits.empty? || digits.size > 18 || !digits.each_char.all?(&.ascii_number?)
        parsed = digits.to_i64
        return nil if length && length != parsed
        length = parsed
      end
      length
    end

    # Parses an RFC 9218 `priority` field value: returns the urgency (0 to
    # 7, default 3) and the incremental flag (default false). Members it
    # does not know, and values out of range, are ignored, as RFC 9218
    # section 4 requires.
    def self.parse_priority(value : String) : {Int32, Bool}
      urgency = 3
      incremental = false
      value.split(',') do |member|
        key, _, item = member.strip(" \t").partition('=')
        case key
        when "u"
          if item.size == 1 && '0' <= item[0] <= '7'
            urgency = item.to_i
          end
        when "i"
          case item
          when "", "?1" then incremental = true
          when "?0"     then incremental = false
          end
        end
      end
      {urgency, incremental}
    end
  end
end
