# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an override that leaves out a parameter its parent defaults.
require "../../../../src/amber/contract"

class FewerParameterParentPager
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8, @[Amber::Contract::Range(min: 1, max: 3)] step : UInt8 = 1) : UInt8
    number
  end
end

class FewerParameterChildPager < FewerParameterParentPager
  def page(number : UInt8) : UInt8
    number
  end
end
