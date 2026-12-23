# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a subclass of a generic instance that drops the contract.
require "../../../../src/amber/contract"

class SlotBox(T)
  include Amber::Contract::Enforced

  def put(@[Amber::Contract::Range(min: 1, max: 9)] slot : UInt8, @[Amber::Contract::Unbounded(reason: "any item fits a slot", example: 1)] item : T) : UInt8
    slot
  end
end

class IntegerSlotBox < SlotBox(Int32)
  def put(slot : UInt8, item : Int32) : UInt8
    slot
  end
end
