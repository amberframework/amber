module Amber::Controller::Helpers
  # :nodoc:
  #
  # How far from the request's own host a `Location` value takes a browser.
  #
  # Browsers read a location by the WHATWG URL rules, which are looser than
  # RFC 3986: `\` counts as `/`, tabs and line breaks are dropped, spaces and
  # control characters at the start are skipped, and `https:/host` and
  # `https:host` can both name a host. Each of those forms is `Unusable` here,
  # so what remains means the same to a browser and to this check.
  enum RedirectReach : UInt8
    # The browser stays on the request's host and port, over the request's
    # scheme or `https`.
    ThisHost
    # An `http` or `https` URL that leads anywhere else.
    OtherHost
    # Another scheme, a control character, or a form whose host is unclear.
    Unusable

    # Classifies *location* as the answer to *request*. A location without a
    # scheme or a leading `//` is decided without allocating.
    # collar: none, the checker does not index enum methods; redirect_reach_spec.cr ".of" has the golden and both boundary cases
    def self.of(location : String, request : HTTP::Request) : self
      return Unusable if location.empty? || location.starts_with?(' ') || holds_control_character?(location)
      return Unusable if location.starts_with?('\\') || location.starts_with?("/\\")
      return authority_at(location, 2_u32) ? OtherHost : Unusable if location.starts_with?("//")

      scheme_bytesize = scheme_bytesize_of(location)
      return ThisHost unless scheme_bytesize

      scheme = location.byte_slice(0_u32, scheme_bytesize).downcase(:ascii)
      return Unusable unless scheme.in?("http", "https")
      return Unusable unless location.byte_slice?(scheme_bytesize, 3_u32) == "://"

      authority = authority_at(location, scheme_bytesize + 3_u32)
      return Unusable unless authority
      own_origin?(scheme, authority, request) ? ThisHost : OtherHost
    end

    # Whether a redirect may go this far. *allow_other_host* is the option the
    # application passed.
    # collar: none, the checker does not index enum methods; redirect_reach_spec.cr "#accepted?" has the golden and both boundary cases
    def accepted?(allow_other_host : Bool) : Bool
      this_host? || (other_host? && allow_other_host)
    end

    # Returns what a refusal tells the application to do, or nil for a
    # location that is never refused.
    # collar: none, the checker does not index enum methods; redirect_reach_spec.cr "#advice" has the golden and both boundary cases
    def advice : String?
      return if this_host?
      if other_host?
        "It leaves this request's host and port, or steps down from https to http. " \
        "Pass allow_other_host: true when that is intended."
      else
        "Only a path on this host or a well-formed http or https URL is accepted, " \
        "with or without allow_other_host: true."
      end
    end

    # Whether *referer* is one that RFC 9110 section 10.1.3 does not let a
    # client send, so that the client is at fault for a refusal: it is no
    # absolute or relative URI (RFC 3986), or it holds a fragment or user
    # information. An empty value is a relative URI. The characters
    # `\ ^ ` { | } [ ]` are let through after the host: RFC 3986 leaves them
    # out, and browsers send them in a query.
    # collar: none, the checker does not index enum methods; malformed_referer_spec.cr has the golden and both boundary cases
    def self.malformed_referer?(referer : String) : Bool
      return false if referer.empty?
      return true unless referer.each_byte.all? { |byte| referer_byte?(byte) } && whole_percent_escapes?(referer)
      return true if referer.starts_with?('\\') || referer.starts_with?("/\\")
      return !well_formed_authority?(referer, 2_u32, true) if referer.starts_with?("//")

      scheme_bytesize = scheme_bytesize_of(referer)
      return false unless scheme_bytesize
      scheme = referer.byte_slice(0_u32, scheme_bytesize).downcase(:ascii)
      return true unless scheme_name?(scheme)
      needs_a_host = scheme.in?("http", "https")
      return needs_a_host unless referer.byte_slice?(scheme_bytesize, 3_u32) == "://"

      !well_formed_authority?(referer, scheme_bytesize + 3_u32, needs_a_host)
    end

    # Whether the authority of *referer* holds user information, the part
    # before an `@` (RFC 3986 section 3.2.1).
    # collar: none, the checker does not index enum methods; malformed_referer_spec.cr user information rows
    def self.holds_user_information?(referer : String) : Bool
      return !!authority_at(referer, 2_u32).try(&.includes?('@')) if referer.starts_with?("//")

      scheme_bytesize = scheme_bytesize_of(referer)
      return false unless scheme_bytesize && referer.byte_slice?(scheme_bytesize, 3_u32) == "://"
      !!authority_at(referer, scheme_bytesize + 3_u32).try(&.includes?('@'))
    end

    # Whether *byte* is visible ASCII and may stand in a URI without a fragment.
    # collar: none, private; reached through .malformed_referer? (malformed_referer_spec.cr character rows)
    private def self.referer_byte?(byte : UInt8) : Bool
      0x21_u8 <= byte <= 0x7e_u8 && !byte.unsafe_chr.in?('"', '#', '<', '>')
    end

    # Whether two hexadecimal digits follow each `%` (RFC 3986 section 2.1).
    # collar: none, private; reached through .malformed_referer? (malformed_referer_spec.cr percent rows)
    private def self.whole_percent_escapes?(referer : String) : Bool
      index = 0_u32
      while byte = referer.byte_at?(index)
        if byte === '%'
          2_u32.times do |offset|
            digit = referer.byte_at?(index + 1_u32 + offset)
            return false unless digit && digit.unsafe_chr.hex?
          end
        end
        index += 1_u32
      end
      true
    end

    # Whether *scheme*, in lowercase, is a scheme name (RFC 3986 section 3.1).
    # collar: none, private; reached through .malformed_referer? (malformed_referer_spec.cr scheme rows)
    private def self.scheme_name?(scheme : String) : Bool
      first = scheme[0]?
      return false unless first && first.ascii_lowercase?
      scheme.each_char.all? { |char| char.ascii_alphanumeric? || char.in?('+', '-', '.') }
    end

    # Whether the authority at byte *start* is a host and perhaps a port
    # (RFC 3986 section 3.2), without user information. An empty host is
    # refused when *needs_a_host* (RFC 9110 section 4.2.1).
    # collar: none, private; reached through .malformed_referer? (malformed_referer_spec.cr host and port rows)
    private def self.well_formed_authority?(location : String, start : UInt32, needs_a_host : Bool) : Bool
      authority = authority_at(location, start)
      return !needs_a_host && ends_without_authority?(location, start) unless authority

      host, port = split_authority(authority)
      return false unless host && port.each_char.all?(&.ascii_number?)
      return !needs_a_host if host.empty?
      return true if host.starts_with?('[')
      host.each_char.none?(&.in?('@', '[', ']', '^', '`', '{', '|', '}'))
    end

    # An authority is also nil at a `\`; only an empty one is well-formed.
    # collar: none, private; reached through .malformed_referer? (malformed_referer_spec.cr "an address without a host" row)
    private def self.ends_without_authority?(location : String, start : UInt32) : Bool
      byte = location.byte_at?(start)
      byte.nil? || byte.unsafe_chr.in?('/', '?')
    end

    # Splits *authority* into its host and the digits after the `:`. The host
    # is nil when it starts with a `[` that opens neither an IPv6 address nor
    # an address of a later version (RFC 3986 section 3.2.2, `IP-literal`).
    # collar: none, private; reached through .malformed_referer? (malformed_referer_spec.cr IPv6 rows)
    private def self.split_authority(authority : String) : {String?, String}
      unless authority.starts_with?('[')
        host, _, port = authority.partition(':')
        return {host, port}
      end

      address, _, rest = authority.lchop.partition(']')
      closes = authority.includes?(']') && (rest.empty? || rest.starts_with?(':'))
      return {nil, ""} unless closes && (ipv6_address?(address) || later_version_address?(address))
      {"[#{address}]", rest.lchop(':')}
    end

    # collar: none, private; reached through .malformed_referer? (malformed_referer_spec.cr IPv6 rows)
    private def self.ipv6_address?(address : String) : Bool
      !address.includes?('%') && !Socket::IPAddress.parse_v6_fields?(address).nil?
    end

    # Whether *address* is an `IPvFuture`: `v`, hexadecimal digits, a `.` and
    # at least one unreserved character, sub-delimiter or `:`.
    # collar: none, private; reached through .malformed_referer? (malformed_referer_spec.cr IPvFuture rows)
    private def self.later_version_address?(address : String) : Bool
      return false unless address.starts_with?('v') || address.starts_with?('V')

      version, _, rest = address.lchop.partition('.')
      return false if version.empty? || rest.empty? || !version.each_char.all?(&.hex?)
      rest.each_char.all? { |char| char.ascii_alphanumeric? || "-._~!$&'()*+,;=:".includes?(char) }
    end

    # Whether *authority* is the request's own host and port. An `https`
    # location is compared over `https` whatever the request's scheme, so a
    # step up passes on the same `Host`, and an `http` location is compared
    # over the request's scheme, so a step down never matches. The host comes
    # from `Host` and the scheme from `HTTP::Request#scheme`, as in
    # `Amber::Pipe::CSRF` (decision 0074).
    # collar: none, private; reached through .of (redirect_location_spec.cr absolute URL rows)
    private def self.own_origin?(scheme : String, authority : String, request : HTTP::Request) : Bool
      host = request.headers["Host"]?
      return false unless host
      target = Amber::Configuration::CSRFOrigin.from_authority(scheme, authority)
      return false unless target

      own_scheme = scheme == "https" ? scheme : request.scheme
      target == Amber::Configuration::CSRFOrigin.from_authority(own_scheme, host)
    end

    # Returns the size of the text before the first `:` when no path, query or
    # fragment starts before it. RFC 3986 section 4.2 keeps such a `:` out of
    # relative references, so what precedes it is read as a scheme even where
    # a browser would not (`1:a`).
    # collar: none, private; reached through .of (redirect_location_spec.cr scheme and relative reference rows)
    private def self.scheme_bytesize_of(location : String) : UInt32?
      index = 0_u32
      while byte = location.byte_at?(index)
        case byte.unsafe_chr
        when ':'                 then return index
        when '/', '\\', '?', '#' then return
        end
        index += 1_u32
      end
    end

    # Returns the authority that starts at byte *start*, or nil when it is
    # empty or holds a space or a `\`. A browser ends the host at a `\`, while
    # other URL parsers read on to an `@` behind it and see another host.
    # collar: none, private; reached through .of (redirect_location_spec.cr backslash and empty host rows)
    private def self.authority_at(location : String, start : UInt32) : String?
      finish = start
      while byte = location.byte_at?(finish)
        case byte.unsafe_chr
        when '/', '?', '#' then break
        when '\\', ' '     then return
        end
        finish += 1_u32
      end
      location.byte_slice(start, finish - start) if finish > start
    end

    # Whether *location* holds a C0 control character, DEL or a C1 control
    # character.
    # collar: none, private; reached through .of (redirect_location_spec.cr control character rows)
    private def self.holds_control_character?(location : String) : Bool
      location.each_char do |char|
        return true if char.ascii_control? || '\u0080' <= char <= '\u009f'
      end
      false
    end
  end
end
