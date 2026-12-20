require "socket"

module Amber::Configuration
  # Compares configured origins and request authorities as RFC 6454 tuples.
  # A browser sends the ASCII host and omits the scheme's default port.
  struct CSRFOrigin
    private def initialize(@scheme : String, @host : String, @port : UInt16)
    end

    # Parses one HTTP or HTTPS origin. Returns nil for an invalid origin.
    def self.parse(value : String) : self?
      scheme, separator, authority = value.partition("://")
      return if separator.empty?
      from_authority(scheme, authority)
    end

    # Resolves the default port and normalizes the scheme and host. Returns
    # nil for other schemes, invalid hosts or ports outside 0 through 65535.
    def self.from_authority(scheme : String, authority : String) : self?
      scheme = scheme.downcase(:ascii) unless scheme.in?("http", "https")
      port = case scheme
             when "http"  then 80_u16
             when "https" then 443_u16
             else              return
             end
      host = authority
      if authority.includes?(':') && !authority.ends_with?(']')
        host, _, digits = authority.rpartition(':')
        return if digits.empty? || !digits.each_char.all?(&.ascii_number?)
        port = digits.to_u16?
        return unless port
      end
      canonical = canonical_host(host) || return
      new(scheme, canonical, port)
    end

    private def self.canonical_host(host : String) : String?
      return if host.empty?
      if host.starts_with?('[') && host.ends_with?(']')
        # The socket parser allows zone IDs, but browser origins omit them.
        return if host.includes?('%')
        fields = ::Socket::IPAddress.parse_v6_fields?(host.byte_slice(1, host.bytesize - 2)) || return
        return "[#{::Socket::IPAddress.v6(fields, 0_u16).address}]"
      end
      return if host.starts_with?('.') || host.includes?("..")
      return unless host.each_char.all? { |char| char.ascii_alphanumeric? || char.in?('.', '-', '_') }
      host.downcase(:ascii)
    end
  end
end
