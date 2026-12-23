# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an integer Range on a Float64 parameter.
require "../../../../src/amber/contract"

class RangeOnFloatParameter
  include Amber::Contract::Enforced

  def scale(@[Amber::Contract::Range(min: 0, max: 1)] factor : Float64) : Float64
    factor
  end
end
