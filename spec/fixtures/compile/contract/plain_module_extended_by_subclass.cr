# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a plain module, extended by a subclass, whose method takes a contracted class method's call.
require "../../../../src/amber/contract"

class ExtendParentBuilder
  include Amber::Contract::Enforced

  def self.build(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

module UnguardedBuildExtension
  def build(number : UInt8) : UInt8
    number
  end
end

class ExtendChildBuilder < ExtendParentBuilder
  extend UnguardedBuildExtension
end
