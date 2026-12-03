module Amber::Router::RouteAudit
  # One problem the audit found with one drawn route, and the other route
  # behind it when there is one.
  struct Finding
    include JSON::Serializable

    # What kind of problem this is.
    enum Category
      # Same verb and path as an earlier route (parameter names aside) and the
      # same parameter rules: the earlier route answers every request.
      Duplicate
      # Earlier routes, alone or together, answer every request this path
      # matches.
      Shadowed
      # The router never matches this path: it has two globs, or a later
      # route drew a glob with another name at the same position and
      # replaced the branch that held it.
      NeverMatches
      # The audit could not prove this path reachable or unreachable: an
      # earlier route's parameter rule may accept the same segments in a way
      # it cannot compare (a custom rule, say).
      MayBeShadowed
      # Some requests match both this route and an earlier one that is not
      # simply a narrower case of it; the earlier route answers them.
      AmbiguousOverlap
      # A HEAD or OPTIONS route that a `get`, `post` (and so on) line already
      # draws.
      RedundantVerb
      # A parameter rule this route declares that the router does not apply,
      # because an earlier route set the rule for the same segment.
      IgnoredConstraint
      # A parameter rule this route does not declare but the router applies,
      # because an earlier route set it for the same segment.
      InheritedConstraint

      # The name `--json` output and the terminal report use: `shadowed`,
      # `ambiguous_overlap`.
      def label : String
        to_s.underscore
      end
    end

    # Errors make `amber routes --check` fail: they are given to a route that
    # can never be reached at all.
    enum Severity
      Error
      Warning
    end

    getter category : Category
    getter severity : Severity
    getter verb : String
    getter path : String
    getter declared_in_file : String
    getter declared_on_line : Int32
    getter controller_action : String
    getter other_path : String?
    getter other_declared_in_file : String?
    getter other_declared_on_line : Int32?
    getter other_controller_action : String?
    # How the other route relates to this one: `earlier` (drawn first, it
    # wins) or `replaced by` (drawn later, it removed this one).
    getter relation_to_other : String
    # A request that shows the problem, such as one both routes match.
    getter sample_request : String?
    getter explanation : String

    def initialize(@category : Category, @severity : Severity, route : Route, @path : String, @explanation : String,
                   other : Route? = nil, @other_path : String? = nil, @sample_request : String? = nil,
                   @relation_to_other : String = "earlier")
      @verb = route.verb.upcase
      @declared_in_file = route.declared_in_file
      @declared_on_line = route.declared_on_line
      @controller_action = "#{route.controller}##{route.action}"
      if other
        @other_declared_in_file = other.declared_in_file
        @other_declared_on_line = other.declared_on_line
        @other_controller_action = "#{other.controller}##{other.action}"
      end
    end

    def error? : Bool
      @severity.error?
    end

    # Writes the finding as two or three lines for a terminal.
    def to_s(io : IO) : Nil
      io << severity.to_s.upcase.ljust(8) << category.label.ljust(21) << verb.ljust(8) << path
      io << "  " << controller_action << "  " << location(declared_in_file, declared_on_line) << '\n'
      if other_route_path = other_path
        io << " " * 29 << relation_to_other << ": " << verb.ljust(8) << other_route_path
        io << "  " << other_controller_action << "  " << location(other_declared_in_file || "", other_declared_on_line || 0) << '\n'
      end
      io << " " * 29 << explanation
      if sample = sample_request
        io << " Example: " << verb << ' ' << sample
      end
      io << '\n'
    end

    private def location(file : String, line : Int32) : String
      return "(drawn outside the routing DSL)" if file.empty?
      relative = file.starts_with?(Dir.current) ? file.lchop(Dir.current).lchop('/') : file
      "#{relative}:#{line}"
    end
  end
end
