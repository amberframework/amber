# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an override that spells the contracted type from the root (::UInt8).
require "../../../../src/amber/contract"

class RootedParentPager
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

class RootedChildPager < RootedParentPager
  def page(number : ::UInt8) : UInt8
    number
  end
end
