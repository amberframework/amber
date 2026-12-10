# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a Range takes integer bounds only.
require "../../../../src/amber/contract"

class RangeWithFloatBounds
  include Amber::Contract::Enforced

  def scale(@[Amber::Contract::Range(min: 0.0, max: 1.0)] factor : Float64) : Float64
    factor
  end
end
