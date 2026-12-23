# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a plain module, mixed into a subclass, whose method shadows the contract.
require "../../../../src/amber/contract"

class MixinParentPager
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

module UnguardedPageMixin
  def page(number : UInt8) : UInt8
    number
  end
end

class MixinChildPager < MixinParentPager
  include UnguardedPageMixin
end
