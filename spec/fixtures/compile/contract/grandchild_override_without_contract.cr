# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a grandchild override of a contract its middle class added.
require "../../../../src/amber/contract"

class BaseLimiter
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

class MiddleLimiter < BaseLimiter
  def limit(@[Amber::Contract::Range(min: 1, max: 5)] count : UInt8) : UInt8
    count
  end
end

class LeafLimiter < MiddleLimiter
  def limit(count : UInt8) : UInt8
    count
  end
end
