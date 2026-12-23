# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an Unbounded without example on a method with no other contract.
require "../../../../src/amber/contract"

class LoneUnboundedWithoutExample
  include Amber::Contract::Enforced

  def label(@[Amber::Contract::Unbounded(reason: "any text")] text : String) : String
    text
  end
end
