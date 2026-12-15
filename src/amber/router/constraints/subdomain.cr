require "../constraint"
require "../../http_authority"

module Amber::Router::Constraints
  # Matches requests whose host (the `Host` field without its port) begins
  # with the given subdomain and a dot, compared case-insensitively.
  class Subdomain
    include Amber::Router::Constraint

    # The configured subdomain in lowercase, followed by a dot.
    @prefix : String

    # Matches hosts that begin with *subdomain* and a dot, in any ASCII
    # letter case (RFC 3986 §3.2.2).
    def initialize(subdomain : String)
      @prefix = "#{subdomain.downcase(Unicode::CaseOptions::ASCII)}."
    end

    # Reads `Amber::HTTPAuthority.comparable_registered_name`, the host
    # `Constraints::Host` compares with IP literals and IPv4 addresses left
    # out, so a padded or ported field is judged as `Constraints::Host`
    # judges it, `[v1.api]` is never the subdomain `v1` and `127.0.0.1` is
    # never the subdomain `127`.
    def matches?(request : HTTP::Request) : Bool
      hostname = Amber::HTTPAuthority.comparable_registered_name(request)
      return false unless hostname
      hostname.starts_with?(@prefix)
    end
  end
end
