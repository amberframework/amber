module Amber::Contract
  # States the inclusive range an integer parameter accepts, once, where the
  # parameter is declared. A parameter of another type does not compile.
  #
  # Keys:
  # - `min`, `max` (both required): the smallest and largest accepted value.
  # - `nil_means` (required when the parameter's type includes `Nil`): what
  #   passing `nil` asks for, in plain words.
  #
  # The method refuses a value outside the range with
  # `Amber::Contract::BoundaryError` before its body runs. The generated
  # boundary specs (`Amber::Contract.describe_boundaries`) prove the smallest
  # and largest value are accepted and one step outside each is refused, and
  # require the parameter's integer type to be the smallest type that holds
  # the range.
  #
  # ```
  # def initialize(@[Amber::Contract::Range(min: -1, max: 9)] level : Int8 = -1)
  # end
  # ```
  annotation Range
  end

  # States the inclusive size a `String` or collection parameter accepts.
  #
  # Keys:
  # - `min`, `max` (both required): the smallest and largest accepted size.
  # - `unit` (required): `"bytes"` (`String#bytesize`), `"characters"`
  #   (`String#size`) or `"elements"` (`Array#size`).
  # - `example_element` (required with `"elements"`): one element the
  #   generated specs fill the array with.
  # - `nil_means`: as for `Range`.
  #
  # ```
  # def rename(@[Amber::Contract::Size(min: 1, max: 64, unit: "characters")] first_name : String)
  # end
  # ```
  annotation Size
  end

  # States that a parameter of a contracted method has no bound, why, and a
  # value the generated specs pass for it while they test the other
  # parameters.
  #
  # Keys: `reason` and `example`, both required.
  #
  # ```
  # def word_wrap(@[Amber::Contract::Unbounded(reason: "any text wraps", example: "a b c")] text : String)
  # end
  # ```
  annotation Unbounded
  end
end
