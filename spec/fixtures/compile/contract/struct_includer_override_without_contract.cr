# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a struct that includes a contracted module and drops the contract.
require "../../../../src/amber/contract"

module PagedModule
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

struct StructPager
  include PagedModule

  def page(number : UInt8) : UInt8
    number
  end
end
