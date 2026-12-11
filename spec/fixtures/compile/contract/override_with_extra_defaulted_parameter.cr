# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an override that adds a defaulted parameter and so takes the guarded call.
require "../../../../src/amber/contract"

class ExtraParameterParentPager
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

class ExtraParameterChildPager < ExtraParameterParentPager
  def page(number : UInt8, extra : Int32 = 0) : UInt8
    number
  end
end
