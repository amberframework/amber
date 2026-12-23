require "http/request"
require "socket"
require "uri"

# Validates the original authority before extracting either the normalized
# Host field or the exact hostname. See RFC 3986 §§3.2.2–3.2.3.
module Amber::HTTPAuthority
  # Returns the validated field with an empty port omitted, or nil when invalid.
  def self.normalized(field : String) : String?
    field.rchop(':') if validated_host_end(field, destination: false)
  end

  # Extracts the exact hostname without brackets or a port. Direct router
  # calls and older HTTP processors supply the raw field to the constraint.
  def self.hostname(field : String) : String?
    stop = validated_host_end(field, destination: false) || return
    if field.starts_with?('[')
      field.byte_slice(1_u32, stop - 2_u32)
    else
      field.byte_slice(0_u32, stop)
    end
  end

  # The request's host as route constraints compare it: its single `Host`
  # field without outer SP and HTAB (RFC 9112 §5.1), validated, without the
  # port or IPv6 brackets, with ASCII letters lowercased (a host is
  # case-insensitive in A-Z only, RFC 3986 §3.2.2). Nil when the request has
  # no `Host` field, more than one, or an invalid one. `Amber::Router::
  # Constraints::Host` reads this value and `Subdomain` reads
  # `comparable_registered_name`; both come from the one private
  # `comparable_host`, so they give one request one answer.
  def self.comparable_hostname(request : HTTP::Request) : String?
    field = single_host_field(request) || return
    comparable_host(field)
  end

  # As `comparable_hostname`, but nil for an IP literal (`[::1]`,
  # `[v1.api]`) or an IPv4 address (`127.0.0.1`): only a registered name has
  # subdomains (RFC 3986 §3.2.2).
  def self.comparable_registered_name(request : HTTP::Request) : String?
    field = single_host_field(request) || return
    return if field.starts_with?('[')
    host = comparable_host(field) || return
    host unless Socket::IPAddress.valid_v4?(host)
  end

  # The one normalization both public readers share: *field* validated,
  # without its port or IPv6 brackets, ASCII letters lowercased.
  private def self.comparable_host(field : String) : String?
    hostname(field).try &.downcase(Unicode::CaseOptions::ASCII)
  end

  # The request's one `Host` field without outer SP and HTAB, or nil when it
  # has none or more than one.
  private def self.single_host_field(request : HTTP::Request) : String?
    fields = request.headers.get?("Host")
    return unless fields && fields.size == 1
    fields.first.strip(" \t")
  end

  # Requires an explicit destination port for CONNECT (RFC 9110 §9.3.6).
  def self.valid_connect_target?(target : String) : Bool
    !!validated_host_end(target, destination: true)
  end

  # The offset includes both brackets of a validated IP literal.
  private def self.validated_host_end(field : String, *, destination : Bool) : UInt32?
    bytes = field.to_slice
    if field.starts_with?('[')
      last = (bytes.index(']'.ord.to_u8) || return).to_u32
      literal = field.byte_slice(1, last - 1_u32)
      # Socket addresses allow a local zone identifier. URI literals do not.
      return if literal.includes?('%')
      return unless Socket::IPAddress.valid_v6?(literal) || ipv_future?(literal.to_slice)
      port_start = last + 1_u32
    else
      port_start = (bytes.index(':'.ord.to_u8) || bytes.size).to_u32
      return unless registered_name?(bytes[0, port_start])
    end
    if port_start == bytes.size
      return if destination
    else
      return unless bytes[port_start] == ':'.ord
      return unless valid_port?(bytes[(port_start + 1_u32)..], destination: destination)
    end
    port_start
  end

  private def self.valid_port?(port : Bytes, *, destination : Bool) : Bool
    # Host permits an empty port or zero. CONNECT needs a TCP service port.
    # The final multiply and add can reach 655359 before rejection.
    number = 0_u32
    port.each do |digit|
      return false unless digit.unsafe_chr.ascii_number?
      number = number * 10_u32 + (digit - '0'.ord.to_u8).to_u32
      return false if number > UInt16::MAX
    end
    !destination || number > 0_u32
  end

  # RFC 3986 §3.2.2. Check percent triplets without decoding the
  # authority or allocating a normalized copy of the name.
  private def self.registered_name?(bytes : Bytes) : Bool
    return false if bytes.empty?
    index = 0_u32
    while index < bytes.size
      byte = bytes[index]
      if byte == '%'.ord
        return false if index + 2_u32 >= bytes.size
        return false unless bytes[index + 1_u32].unsafe_chr.ascii_number?(16) && bytes[index + 2_u32].unsafe_chr.ascii_number?(16)
        index += 3_u32
      else
        return false unless URI.unreserved?(byte) || URI.sub_delim?(byte)
        index += 1_u32
      end
    end
    true
  end

  # An IPvFuture literal has a hexadecimal version and a nonempty
  # address. Percent encoding is confined to registered names.
  private def self.ipv_future?(bytes : Bytes) : Bool
    return false if bytes.size < 4
    return false unless bytes[0] == 'v'.ord || bytes[0] == 'V'.ord
    dot = (bytes.index('.'.ord.to_u8) || return false).to_u32
    return false if dot < 2 || dot == bytes.size - 1
    bytes[1_u32...dot].each do |byte|
      return false unless byte.unsafe_chr.ascii_number?(16)
    end
    bytes[(dot + 1_u32)..].each do |byte|
      return false unless URI.unreserved?(byte) || URI.sub_delim?(byte) || byte == ':'.ord
    end
    true
  end
end
