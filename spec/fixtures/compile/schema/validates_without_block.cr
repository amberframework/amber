# Standalone program type-checked by spec/amber/schema/dsl_compile_errors_spec.cr.
# It must not compile: schema-level `validates` with no block.
require "../../../../src/amber"

class ValidatesWithoutBlockSchema < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :price, String

  validates
end
