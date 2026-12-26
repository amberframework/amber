# Standalone program type-checked by spec/amber/schema/dsl_compile_errors_spec.cr.
# It must compile: a schema inside an app namespace that has its own `JSON` uses
# every DSL macro that names `::JSON::Any` (#2254).
require "../../../../src/amber"

module AppWithItsOwnJSON
  module JSON
  end

  class AddressSchema < ::Amber::Schema::Definition
    field :city, String
  end

  class OrderSchema < ::Amber::Schema::Definition
    include ::Amber::Schema::DSL

    hash :metadata
    embedded_array :addresses, AddressSchema
    string :code
    integer :quantity

    validates_length :code, min: 1, max: 8
    validates_range :quantity, min: 1, max: 9
    validates_format :code, :hostname
    validates_pattern :code, "^[a-z]+$"
    validates_enum :code, ["ab", "cd"]
  end
end

# A getter's body is type-checked only when something calls it.
schema = AppWithItsOwnJSON::OrderSchema.new({} of String => ::JSON::Any)
schema.validate
schema.metadata
schema.addresses
