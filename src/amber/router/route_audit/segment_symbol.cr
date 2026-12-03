module Amber::Router::RouteAudit
  # A class of path segments the audit treats as one:
  #
  # - a word the route table spells (`pets`), or a value a `OneOf` rule
  #   lists;
  # - a sample: a concrete segment, not one of the table's words, standing
  #   for every segment made of the same character classes at the same
  #   length, which all character-run rules treat alike;
  # - a `{rule}` symbol: a segment that passes a rule the audit cannot sample
  #   (slug, UUID, custom), not one of the table's words;
  # - `{any}`: any other segment. Rules are asked about `PROBE` for it.
  struct SegmentSymbol
    # The concrete segment `{any}` stands for when a rule is asked about it.
    PROBE = "amber-route-audit~probe"

    # The word or sample this symbol stands for, or `nil`.
    getter literal : String?
    # For a `{rule}` symbol, the rule its segments pass.
    getter rule : ParamConstraint?
    # True when *literal* is a sample, not one of the table's words.
    getter? sample : Bool

    def initialize(@literal : String? = nil, @rule : ParamConstraint? = nil, @sample : Bool = false)
    end

    def self.sample(segment : String) : SegmentSymbol
      new(segment, sample: true)
    end

    # Writes the symbol as it reads in a sample request path: the word or
    # sample, `{uuid}` for a segment that passes the `uuid` rule, or `{any}`.
    def to_s(io : IO) : Nil
      if word = @literal
        io << word
      elsif sampled_rule = @rule
        io << '{' << sampled_rule << '}'
      else
        io << "{any}"
      end
    end
  end

  # How one side of a search reads a symbol.
  enum Reading
    # As one concrete segment that must exist: words and samples are judged
    # by the rule itself; a `{rule}` symbol counts only when its rule has
    # segments beyond any word list and they all pass; `{any}` only for no
    # rule. Used for the path a proof of reachability must match.
    Witness
    # Words and samples judged by the rule itself; other symbols counted
    # when they may pass. Used for the paths that must all miss a witness.
    WitnessRival
    # Counted whenever some segment the symbol stands for may pass. Used for
    # the path whose requests a proof of coverage must account for.
    Optimistic
    # Counted only when every segment the symbol stands for passes. Used for
    # the paths that must cover them.
    Pessimistic
  end
end
