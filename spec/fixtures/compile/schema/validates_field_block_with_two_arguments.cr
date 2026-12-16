# Standalone program type-checked by spec/amber/schema/dsl_compile_errors_spec.cr.
# It must not compile: `validates :price` with a block that takes two arguments.
require "../../../../src/amber"

class FieldValidatesWithTwoArgumentsSchema < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :price, String

  validates :price do |value, extra|
    !value.to_s.empty?
  end
end
