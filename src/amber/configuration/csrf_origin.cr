require "socket"

module Amber::Configuration
  # Compares configured origins and request authorities as RFC 6454 tuples.
  # A browser sends the ASCII host and omits the scheme's default port.
  struct CSRFOrigin
    private def initialize(@scheme : String, @host : String, @port : UInt16)
    end

    # Parses one serialized HTTP or HTTPS origin.
    def self.parse(value : String) : self?
      scheme, separator, authority = value.partition("://")
      return if separator.empty?
      from_authority(scheme.downcase(:ascii), authority)
    end

    # Resolves the effective port while preserving bracketed IPv6 hosts.
    def self.from_authority(scheme : String, authority : String) : self?
      return unless scheme == "http" || scheme == "https"
      port = scheme == "https" ? 443_u16 : 80_u16
      host = authority
      if authority.includes?(':') && !authority.ends_with?(']')
        host, _, digits = authority.rpartition(':')
        return if digits.empty? || !digits.each_char.all?(&.ascii_number?)
        port = digits.to_u16?
        return unless port
      end
      return unless valid_host?(host)
      new(scheme, host.downcase(:ascii), port)
    end

    private def self.valid_host?(host : String) : Bool
      return false if host.empty?
      if host.starts_with?('[') && host.ends_with?(']')
        # The socket parser allows zone IDs, but browser origins omit them.
        return false if host.includes?('%')
        return ::Socket::IPAddress.valid_v6?(host.byte_slice(1, host.bytesize - 2))
      end
      return false if host.starts_with?('.') || host.includes?("..")
      host.each_char.all? { |char| char.ascii_alphanumeric? || char.in?('.', '-', '_') }
    end
  end
end
