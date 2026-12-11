# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an override that spells the contracted type through an alias.
require "../../../../src/amber/contract"

alias PageNumber = UInt8

class AliasParentPager
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

class AliasChildPager < AliasParentPager
  def page(number : PageNumber) : UInt8
    number
  end
end
