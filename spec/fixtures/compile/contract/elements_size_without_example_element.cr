# Standalone program compiled by spec/amber/contract/contract_checks_spec.cr.
# It must not compile: an elements Size with no example_element.
require "../../../../src/amber/contract"

class ElementsSizeWithoutExampleElement
  include Amber::Contract::Enforced

  def tag(@[Amber::Contract::Size(min: 1, max: 3, unit: "elements")] list_of_tags : Array(String)) : Int32
    list_of_tags.size
  end
end
