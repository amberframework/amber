# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an Unbounded contract with no example.
require "../../../../src/amber/contract"

class UnboundedWithoutExample
  include Amber::Contract::Enforced

  def label(@[Amber::Contract::Unbounded(reason: "any text")] text : String,
            @[Amber::Contract::Range(min: 1, max: 9)] width : UInt8) : String
    text
  end
end
