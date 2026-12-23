# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: a Size whose unit is not bytes, characters or elements.
require "../../../../src/amber/contract"

class SizeWithUnknownUnit
  include Amber::Contract::Enforced

  def rename(@[Amber::Contract::Size(min: 1, max: 9, unit: "words")] first_name : String) : String
    first_name
  end
end
