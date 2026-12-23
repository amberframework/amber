# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a subclass class method that drops its parent's contract.
require "../../../../src/amber/contract"

class ParentBuilder
  include Amber::Contract::Enforced

  def self.build(@[Amber::Contract::Range(min: 1, max: 9)] count : UInt8) : UInt8
    count
  end
end

class ChildBuilder < ParentBuilder
  def self.build(count : UInt8) : UInt8
    count
  end
end
