module Amber::Router::RouteAudit
  # A class of path segments the audit treats as one:
  #
  # - a word the route table spells (`pets`);
  # - a segment that passes one parameter rule and is not one of the table's
  #   words (`{numeric}`);
  # - any other segment (`{any}`), which the audit stands in for with
  #   `PROBE`, a segment no route spells.
  struct SegmentSymbol
    # The concrete segment `{any}` stands for when a rule is asked about it.
    PROBE = "amber-route-audit~probe"

    # The word this symbol stands for, or `nil`.
    getter literal : String?
    # For a `{rule}` symbol, the rule its segments pass.
    getter rule : ParamConstraint?

    def initialize(@literal : String? = nil, @rule : ParamConstraint? = nil)
    end

    # Writes the symbol as it reads in a sample request path: the word,
    # `{numeric}` for a segment that passes the `numeric` rule, or `{any}`.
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
end
