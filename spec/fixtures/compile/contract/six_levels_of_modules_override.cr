# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a class that includes a contracted module through six levels of modules and drops the contract.
require "../../../../src/amber/contract"

module LevelOneModule
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

module LevelTwoModule
  include LevelOneModule
end

module LevelThreeModule
  include LevelTwoModule
end

module LevelFourModule
  include LevelThreeModule
end

module LevelFiveModule
  include LevelFourModule
end

module LevelSixModule
  include LevelFiveModule
end

class SixLevelPager
  include LevelSixModule

  def page(number : UInt8) : UInt8
    number
  end
end
