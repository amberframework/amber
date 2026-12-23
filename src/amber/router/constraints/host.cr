require "../constraint"
require "../../http_authority"

module Amber::Router::Constraints
  # Matches requests whose host (the `Host` field without its port) equals
  # the given hostname, compared case-insensitively.
  class Host
    include Amber::Router::Constraint

    # The configured hostname in lowercase, IPv6 in unbracketed form.
    @host : String

    # Matches *host*, given without a port and with IPv6 unbracketed, in any
    # ASCII letter case (RFC 3986 §3.2.2).
    def initialize(host : String)
      @host = host.downcase(Unicode::CaseOptions::ASCII)
    end

    # Compares `Amber::HTTPAuthority.comparable_hostname`, the one
    # normalized host every constraint reads.
    def matches?(request : HTTP::Request) : Bool
      Amber::HTTPAuthority.comparable_hostname(request) == @host
    end
  end
end
