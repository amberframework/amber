require "../constraint"
require "../../http_authority"

module Amber::Router::Constraints
  # Matches requests against an exact host value from the Host header.
  class Host
    include Amber::Router::Constraint

    # Matches the configured hostname exactly, with IPv6 in unbracketed form.
    def initialize(@host : String)
    end

    # Compares the hostname without the port or IPv6 brackets.
    def matches?(request : HTTP::Request) : Bool
      fields = request.headers.get?("Host")
      return false unless fields && fields.size == 1
      Amber::HTTPAuthority.hostname(fields.first.strip(" \t")) == @host
    end
  end
end
