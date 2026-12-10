# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a Range whose min is above its max.
require "../../../../src/amber/contract"

class RangeMinAboveMax
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 10, max: 1)] number : UInt8) : UInt8
    number
  end
end
