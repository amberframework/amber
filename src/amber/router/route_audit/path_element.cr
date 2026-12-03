module Amber::Router::RouteAudit
  # One segment of a route's path as the router matches it: a fixed word, a
  # `:parameter` (with the rule the router applies to it, if any), or a
  # `*glob` that takes one or more segments.
  struct PathElement
    enum Kind
      Fixed
      Variable
      Glob
    end

    getter kind : Kind
    # The segment as drawn: `pets`, `:id` or `*path`.
    getter text : String
    getter constraint : ParamConstraint?

    def initialize(@kind : Kind, @text : String, @constraint : ParamConstraint? = nil)
    end

    # Reads one segment of the router's tree.
    def self.from_segment(segment : Segment(Route)) : PathElement
      if segment.is_a?(VariableSegment(Route))
        new(Kind::Variable, segment.segment, segment.constraint)
      elsif segment.is_a?(GlobSegment(Route))
        new(Kind::Glob, segment.segment)
      else
        new(Kind::Fixed, segment.segment)
      end
    end

    # The label of this element's parameter rule, or `nil` when it has none.
    def constraint_label : String?
      if rule = @constraint
        rule.to_s
      end
    end

    # The parameter name this element binds (`id` for `:id`), or `nil` for a
    # fixed element.
    def parameter_name : String?
      @text.lchop if kind.variable? || kind.glob?
    end

    # True when *symbol* stands for segments this element accepts.
    def accepts?(symbol : SegmentSymbol) : Bool
      case kind
      in .fixed?
        symbol.literal == @text
      in .glob?
        true
      in .variable?
        accepted_by_rule?(symbol)
      end
    end

    # The same element with the parameter name dropped, for comparing two
    # paths that differ only in what they call their parameters.
    def shape_key : String
      case kind
      in .fixed?    then "f:#{@text}"
      in .glob?     then "*"
      in .variable? then ":#{constraint_label}"
      end
    end

    private def accepted_by_rule?(symbol : SegmentSymbol) : Bool
      rule = @constraint
      return true unless rule

      if literal = symbol.literal
        rule.matches?(literal)
      else
        # A segment outside the table's words is known to pass this rule only
        # when it was chosen to (a symbol made for the same rule's label).
        symbol.constraint_label == rule.to_s
      end
    end
  end
end
