# Standalone program type-checked by spec/amber/schema/dsl_spec.cr.
# It must not compile: `validates :price` with no block.
require "../../../../src/amber"

class FieldValidatesWithoutBlockSchema < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :price, String

  validates :price
end
