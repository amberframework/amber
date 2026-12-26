# Standalone program type-checked by spec/amber/schema/dsl_compile_errors_spec.cr.
# It must not compile: `validate` with a block that takes two arguments.
require "../../../../src/amber"

class ValidateWithTwoArgumentsSchema < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :price, String

  validate do |context, extra|
    nil
  end
end
