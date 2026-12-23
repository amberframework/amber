# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a subclass override that drops its parent's contract.
require "../../../../src/amber/contract"

class ParentWithContract
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

class ChildWithoutContract < ParentWithContract
  def page(number : UInt8) : UInt8
    number
  end
end
