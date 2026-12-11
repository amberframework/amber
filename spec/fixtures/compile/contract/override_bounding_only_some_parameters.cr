# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an override that bounds only some of its parameters.
require "../../../../src/amber/contract"

class PartialParentWindow
  include Amber::Contract::Enforced

  def window(@[Amber::Contract::Range(min: 1, max: 9)] first : UInt8, @[Amber::Contract::Range(min: 1, max: 9)] last : UInt8) : UInt8
    last
  end
end

class PartialChildWindow < PartialParentWindow
  def window(@[Amber::Contract::Range(min: 1, max: 9)] first : UInt8, last : UInt8) : UInt8
    last
  end
end
