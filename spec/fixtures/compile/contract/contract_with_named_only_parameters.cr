# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a contract on a method with named-only parameters.
require "../../../../src/amber/contract"

class ContractWithNamedOnlyParameters
  include Amber::Contract::Enforced

  def page(*, @[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end
