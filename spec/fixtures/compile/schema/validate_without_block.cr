# Standalone program type-checked by spec/amber/schema/dsl_compile_errors_spec.cr.
# It must not compile: `validate` with no method name and no block.
require "../../../../src/amber"

class ValidateWithoutBlockSchema < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :price, String

  validate
end
