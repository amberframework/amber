# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a class that includes a contracted module through another module and drops the contract.
require "../../../../src/amber/contract"

module InnerPagedModule
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

module OuterPagedModule
  include InnerPagedModule
end

class IndirectPager
  include OuterPagedModule

  def page(number : UInt8) : UInt8
    number
  end
end
