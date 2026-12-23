# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an overload with other parameter types that states no contract.
require "../../../../src/amber/contract"

class TextOverloadParentPager
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

class TextOverloadChildPager < TextOverloadParentPager
  def page(number : String) : UInt8
    number.to_u8
  end
end
