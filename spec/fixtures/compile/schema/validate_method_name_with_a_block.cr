# Standalone program type-checked by spec/amber/schema/dsl_compile_errors_spec.cr.
# It must not compile: `validate` with a method name and a block.
require "../../../../src/amber"

class ValidateMethodNameWithABlockSchema < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :price, String

  validate :check_price do |context|
    nil
  end

  def check_price
  end
end
