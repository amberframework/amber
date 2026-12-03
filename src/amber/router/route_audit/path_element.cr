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

    # Whether this element accepts the segments *symbol* stands for. With
    # *certain*, true only when it provably accepts every one of them (as far
    # as a realizable segment goes); without it, true when it may accept some.
    def accepts?(symbol : SegmentSymbol, certain : Bool) : Bool
      case kind
      in .fixed?
        symbol.literal == @text
      in .glob?
        true
      in .variable?
        accepted_by_rule?(symbol, certain)
      end
    end

    # True when both elements have the same kind, word and rule (compared
    # by value), whatever they call their parameters.
    def same_shape?(other : PathElement) : Bool
      return false unless kind == other.kind
      return @text == other.text if kind.fixed?
      return true if kind.glob?
      @constraint == other.constraint
    end

    private def accepted_by_rule?(symbol : SegmentSymbol, certain : Bool) : Bool
      rule = @constraint
      return true unless rule

      if literal = symbol.literal
        rule.matches?(literal)
      elsif sampled_rule = symbol.rule
        certain ? RuleRelation.contained_in?(sampled_rule, rule) : RuleRelation.may_share_a_match?(sampled_rule, rule)
      else
        # Segments this rule accepts are `{rule}` symbols, so `{any}` stands
        # for segments it refuses, unless the rule takes the probe itself.
        !certain && rule.matches?(SegmentSymbol::PROBE)
      end
    end
  end
end
