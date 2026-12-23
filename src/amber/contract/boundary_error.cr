module Amber::Contract
  # Raised when an argument falls outside the boundary its parameter's
  # contract states. It is an `ArgumentError`, so code that rescued the
  # hand-written guards a contract replaces keeps working.
  #
  # The message names the method, the parameter, the bound and the value:
  # `Amber::Pipe::Compression.new: level must be in -1..9, got 10`.
  class BoundaryError < ArgumentError
    # The method as callers write it: `Type.new`, `Type#method` or `Type.method`.
    getter method_label : String
    # The parameter whose bound was crossed.
    getter parameter_name : String

    def initialize(@method_label : String, @parameter_name : String, bound_text : String, value_text : String)
      super("#{@method_label}: #{@parameter_name} must be #{bound_text}, got #{value_text}")
    end
  end
end
