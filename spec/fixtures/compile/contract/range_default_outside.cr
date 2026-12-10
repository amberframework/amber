# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a literal default outside its Range.
require "../../../../src/amber/contract"

class RangeDefaultOutside
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8 = 10) : UInt8
    number
  end
end
