# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an override whose parameter type (Int) is wider than the contracted one (UInt8).
require "../../../../src/amber/contract"

class WideParentPager
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

class WideChildPager < WideParentPager
  def page(number : Int) : UInt8
    number.to_u8
  end
end
