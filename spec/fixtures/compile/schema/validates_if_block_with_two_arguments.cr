# Standalone program type-checked by spec/amber/schema/dsl_compile_errors_spec.cr.
# It must not compile: `validates_if` with a block that takes two arguments.
require "../../../../src/amber"

class ValidatesIfWithTwoArgumentsSchema < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :price, String

  validates_if true do |context, extra|
    nil
  end
end
