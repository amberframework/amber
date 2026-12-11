# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a subclass override that renames the parameter and drops the contract.
require "../../../../src/amber/contract"

class ParentPager
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

class ChildPagerWithRenamedParameter < ParentPager
  def page(count : UInt8) : UInt8
    count
  end
end
