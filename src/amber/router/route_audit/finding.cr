module Amber::Router::RouteAudit
  # One problem the audit found with one drawn route, and the earlier route
  # behind it when there is one.
  struct Finding
    include JSON::Serializable

    # What kind of problem this is. Errors make `amber routes --check` fail.
    enum Category
      # Same verb and path as an earlier route (parameter names aside) and the
      # same parameter rules: the earlier route answers every request.
      Duplicate
      # Earlier routes answer every request this route matches.
      Shadowed
      # The router dropped this route from its tree: a later route drew a
      # glob with another name at the same position.
      NeverMatches
      # Some requests match both this route and an earlier one that is not
      # simply a narrower case of it; the earlier route answers them.
      AmbiguousOverlap
      # A HEAD or OPTIONS route that a `get`, `post` (and so on) line already
      # answers.
      RedundantVerb
      # A parameter rule this route declares that the router does not apply,
      # because an earlier route set the rule for the same segment.
      IgnoredConstraint

      def error? : Bool
        duplicate? || shadowed? || never_matches?
      end

      # The name `--json` output and the terminal report use: `shadowed`,
      # `ambiguous_overlap`.
      def label : String
        to_s.underscore
      end
    end

    getter category : Category
    getter severity : String
    getter verb : String
    getter path : String
    getter declared_in_file : String
    getter declared_on_line : Int32
    getter controller_action : String
    getter earlier_path : String?
    getter earlier_declared_in_file : String?
    getter earlier_declared_on_line : Int32?
    getter earlier_controller_action : String?
    # How the other route relates to this one: `earlier` (it was drawn first
    # and wins) or `replaced by` (drawn later, it removed this one).
    getter relation_to_other : String
    # A request that shows the problem, such as one both routes match.
    getter sample_request : String?
    getter explanation : String

    def initialize(@category : Category, route : Route, @path : String, @explanation : String, earlier : Route? = nil, @earlier_path : String? = nil, @sample_request : String? = nil, @relation_to_other : String = "earlier")
      @severity = @category.error? ? "error" : "warning"
      @verb = route.verb.upcase
      @declared_in_file = route.declared_in_file
      @declared_on_line = route.declared_on_line
      @controller_action = "#{route.controller}##{route.action}"
      if earlier
        @earlier_declared_in_file = earlier.declared_in_file
        @earlier_declared_on_line = earlier.declared_on_line
        @earlier_controller_action = "#{earlier.controller}##{earlier.action}"
      end
    end

    def error? : Bool
      @category.error?
    end

    # Writes the finding as two or three lines for a terminal.
    def to_s(io : IO) : Nil
      io << severity.upcase.ljust(8) << category.label.ljust(18) << verb.ljust(8) << path
      io << "  " << controller_action << "  " << location(declared_in_file, declared_on_line) << '\n'
      if earlier_route_path = earlier_path
        io << " " * 26 << relation_to_other << ": " << verb.ljust(8) << earlier_route_path
        io << "  " << earlier_controller_action << "  " << location(earlier_declared_in_file || "", earlier_declared_on_line || 0) << '\n'
      end
      io << " " * 26 << explanation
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
