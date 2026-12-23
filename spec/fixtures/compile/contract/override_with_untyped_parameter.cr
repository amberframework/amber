# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an override with an untyped parameter, which takes every call the contract guards.
require "../../../../src/amber/contract"

class UntypedParentPager
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

class UntypedChildPager < UntypedParentPager
  def page(number) : UInt8
    number.to_u8
  end
end
