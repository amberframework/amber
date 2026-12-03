module Amber::Router::RouteAudit
  # What the audit can prove about two route parameter rules. Rules are
  # compared by value (`==`), never by label: two `Custom` rules with the same
  # label and different blocks are different rules. Character-run rules (the
  # `numeric`, `alpha`, `alnum` and `hex` presets, and any `CharacterRun`)
  # are compared exactly; for other pairs the audit proves only what follows
  # from equality, and says so when that is not enough.
  module RuleRelation
    extend self

    # True when every segment *inner* accepts is proven to pass *outer*. A
    # missing *outer* rule accepts every segment.
    def contained_in?(inner : ParamConstraint, outer : ParamConstraint?) : Bool
      return true if outer.nil?
      return true if inner == outer
      if inner.is_a?(ParamConstraints::CharacterRun) && outer.is_a?(ParamConstraints::CharacterRun)
        return outer.includes_every_match_of?(inner)
      end
      false
    end

    # True when *rule* treats every sample the same way it treats the
    # segments the sample stands for: character runs (samples are built from
    # their character classes) and `OneOf` (whose values are table words,
    # which a sample never is).
    def judges_samples_exactly?(rule : ParamConstraint) : Bool
      rule.is_a?(ParamConstraints::CharacterRun) || rule.is_a?(ParamConstraints::OneOf)
    end

    # True when *rule* is known to accept segments beyond any finite list of
    # words, so one of them is never a route's fixed word.
    def has_members_beyond_any_word_list?(rule : ParamConstraint) : Bool
      rule.is_a?(ParamConstraints::Slug) || rule.is_a?(ParamConstraints::Uuid) ||
        (rule.is_a?(ParamConstraints::CharacterRun) && rule.max_length.nil?)
    end

    # False when no segment can pass both rules, as far as the audit can
    # prove; true otherwise.
    def may_share_a_match?(first : ParamConstraint, second : ParamConstraint) : Bool
      return true if first == second
      if first.is_a?(ParamConstraints::CharacterRun) && second.is_a?(ParamConstraints::CharacterRun)
        return first.shares_a_match_with?(second)
      end
      # Every UUID holds hyphens, so a character run without them shares none.
      if first.is_a?(ParamConstraints::Uuid) && second.is_a?(ParamConstraints::CharacterRun)
        return second.accepts_character?('-'.ord.to_u8)
      end
      if second.is_a?(ParamConstraints::Uuid) && first.is_a?(ParamConstraints::CharacterRun)
        return first.accepts_character?('-'.ord.to_u8)
      end
      true
    end
  end
end
