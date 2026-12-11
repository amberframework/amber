# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must compile and run: a contracted module included through exactly 32 levels of modules.
require "../../../../src/amber/contract"

module ModuleLevel0
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

module ModuleLevel1
  include ModuleLevel0
end

module ModuleLevel2
  include ModuleLevel1
end

module ModuleLevel3
  include ModuleLevel2
end

module ModuleLevel4
  include ModuleLevel3
end

module ModuleLevel5
  include ModuleLevel4
end

module ModuleLevel6
  include ModuleLevel5
end

module ModuleLevel7
  include ModuleLevel6
end

module ModuleLevel8
  include ModuleLevel7
end

module ModuleLevel9
  include ModuleLevel8
end

module ModuleLevel10
  include ModuleLevel9
end

module ModuleLevel11
  include ModuleLevel10
end

module ModuleLevel12
  include ModuleLevel11
end

module ModuleLevel13
  include ModuleLevel12
end

module ModuleLevel14
  include ModuleLevel13
end

module ModuleLevel15
  include ModuleLevel14
end

module ModuleLevel16
  include ModuleLevel15
end

module ModuleLevel17
  include ModuleLevel16
end

module ModuleLevel18
  include ModuleLevel17
end

module ModuleLevel19
  include ModuleLevel18
end

module ModuleLevel20
  include ModuleLevel19
end

module ModuleLevel21
  include ModuleLevel20
end

module ModuleLevel22
  include ModuleLevel21
end

module ModuleLevel23
  include ModuleLevel22
end

module ModuleLevel24
  include ModuleLevel23
end

module ModuleLevel25
  include ModuleLevel24
end

module ModuleLevel26
  include ModuleLevel25
end

module ModuleLevel27
  include ModuleLevel26
end

module ModuleLevel28
  include ModuleLevel27
end

module ModuleLevel29
  include ModuleLevel28
end

module ModuleLevel30
  include ModuleLevel29
end

module ModuleLevel31
  include ModuleLevel30
end

module ModuleLevel32
  include ModuleLevel31
end

class ChainedPager
  include ModuleLevel32
end

begin
  ChainedPager.new.page(10_u8)
  raise "page(10) was accepted"
rescue error : Amber::Contract::BoundaryError
  puts "ChainedPager#page(10) refused: #{error.message}"
end
