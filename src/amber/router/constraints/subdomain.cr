require "../constraint"
require "../../http_authority"

module Amber::Router::Constraints
  # Matches requests whose host (the `Host` field without its port) begins
  # with the given subdomain and a dot, compared case-insensitively.
  class Subdomain
    include Amber::Router::Constraint

    # The configured subdomain in lowercase, followed by a dot.
    @prefix : String

    # Matches hosts that begin with *subdomain* and a dot, in any letter
    # case (RFC 3986 §3.2.2).
    def initialize(subdomain : String)
      @prefix = "#{subdomain.downcase}."
    end

    # Reads `Amber::HTTPAuthority.comparable_hostname`, the one normalized
    # host every constraint reads, so a padded, ported or bracketed field is
    # judged as `Constraints::Host` judges it.
    def matches?(request : HTTP::Request) : Bool
      hostname = Amber::HTTPAuthority.comparable_hostname(request)
      return false unless hostname
      hostname.starts_with?(@prefix)
    end
  end
end
