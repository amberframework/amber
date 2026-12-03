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

    # Whether this element accepts the segments *symbol* stands for, read
    # as *reading* says.
    def accepts?(symbol : SegmentSymbol, reading : Reading) : Bool
      case kind
      in .fixed?
        symbol.literal == @text && !symbol.sample?
      in .glob?
        true
      in .variable?
        accepted_by_rule?(symbol, reading)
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

    private def accepted_by_rule?(symbol : SegmentSymbol, reading : Reading) : Bool
      rule = @constraint
      return true unless rule

      if literal = symbol.literal
        return rule.matches?(literal) unless symbol.sample?
        return rule.matches?(literal) if RuleRelation.judges_samples_exactly?(rule) || reading.witness? || reading.witness_rival?
        reading.optimistic?
      elsif sampled_rule = symbol.rule
        case reading
        in .witness?
          RuleRelation.has_members_beyond_any_word_list?(sampled_rule) && RuleRelation.contained_in?(sampled_rule, rule)
        in .pessimistic?
          RuleRelation.contained_in?(sampled_rule, rule)
        in .witness_rival?, .optimistic?
          RuleRelation.may_share_a_match?(sampled_rule, rule)
        end
      else
        # `{any}` stands for segments outside every rule the search holds; a
        # rule that takes the probe anyway is given the benefit of the doubt
        # only where that is the cautious answer.
        (reading.witness_rival? || reading.optimistic?) && rule.matches?(SegmentSymbol::PROBE)
      end
    end
  end
end
