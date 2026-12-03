module Amber::Router
  class VariableSegment(T) < Segment(T)
    @parameter : String
    # The rule this segment's parameter must pass, or `nil` for any segment.
    # Every route drawn through this segment shares it: the first route to
    # draw a `:name` at this position sets it.
    getter constraint : ParamConstraint?
    # :nodoc:
    # Below a glob, up to any second glob: the constraint's number in that
    # glob set's rule list, which a lookup uses to keep the rule's answers;
    # -1 elsewhere.
    property tail_rule_number : Int32 = -1

    def initialize(segment, @constraint : ParamConstraint? = nil)
      super segment
      @parameter = segment[1..-1]
    end

    @[AlwaysInline]
    def match?(segment : String) : Bool
      if constraint = @constraint
        constraint.matches?(segment)
      else
        true
      end
    end

    @[AlwaysInline]
    def match_span?(path : String, byte_offset : Int32, bytesize : Int32) : Bool
      if constraint = @constraint
        constraint.matches_span?(path, byte_offset, bytesize)
      else
        true
      end
    end

    def parametric? : Bool
      true
    end

    def parameter : String
      @parameter
    end
  end
end
