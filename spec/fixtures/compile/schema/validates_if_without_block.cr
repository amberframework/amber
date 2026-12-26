# Standalone program type-checked by spec/amber/schema/dsl_compile_errors_spec.cr.
# It must not compile: `validates_if` with a condition and no block.
require "../../../../src/amber"

class ValidatesIfWithoutBlockSchema < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :price, String

  validates_if true
end
