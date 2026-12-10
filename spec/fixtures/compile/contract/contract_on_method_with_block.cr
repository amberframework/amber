# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a contract on a method that yields.
require "../../../../src/amber/contract"

class ContractOnMethodWithBlock
  include Amber::Contract::Enforced

  def each_page(@[Amber::Contract::Range(min: 1, max: 9)] count : UInt8, &)
    count.times { |index| yield index }
  end
end
