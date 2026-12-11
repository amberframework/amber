# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a contract on a method that uses forall.
require "../../../../src/amber/contract"

class ContractWithForall
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : T) : T forall T
    number
  end
end
