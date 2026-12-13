require "../constraint"

module Amber::Router::Constraints
  # Matches requests against an exact host value from the Host header.
  class Host
    include Amber::Router::Constraint

    def initialize(@host : String)
    end

    # Compares the hostname without the port or IPv6 brackets.
    def matches?(request : HTTP::Request) : Bool
      request.hostname == @host
    end
  end
end
