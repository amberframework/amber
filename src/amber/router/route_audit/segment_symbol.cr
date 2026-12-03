module Amber::Router::RouteAudit
  # A class of path segments the audit treats as one. Each word the route
  # table spells is its own symbol; every other segment is one symbol, or one
  # symbol per parameter rule (a segment that passes that rule and is not one
  # of the table's words).
  struct SegmentSymbol
    # The word this symbol stands for, or `nil` for "any other segment".
    getter literal : String?
    # For an "other segment" symbol made for a parameter rule, that rule's
    # label.
    getter constraint_label : String?

    def initialize(@literal : String? = nil, @constraint_label : String? = nil)
    end

    # Writes the symbol as it reads in a sample request path: the word, or
    # `{any}`, or `{numeric}` for a segment that passes the `numeric` rule.
    def to_s(io : IO) : Nil
      if word = @literal
        io << word
      elsif label = @constraint_label
        io << '{' << label << '}'
      else
        io << "{any}"
      end
    end
  end
end
