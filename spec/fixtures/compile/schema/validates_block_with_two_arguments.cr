# Standalone program type-checked by spec/amber/schema/dsl_compile_errors_spec.cr.
# It must not compile: schema-level `validates` with a block that takes two arguments.
require "../../../../src/amber"

class ValidatesWithTwoArgumentsSchema < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :price, String

  validates do |context, extra|
    nil
  end
end
