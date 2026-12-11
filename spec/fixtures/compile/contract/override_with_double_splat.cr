# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an override that takes a double splat, so a named call skips the contract.
require "../../../../src/amber/contract"

class DoubleSplatParentPager
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

class DoubleSplatChildPager < DoubleSplatParentPager
  def page(**options) : UInt8
    1_u8
  end
end
