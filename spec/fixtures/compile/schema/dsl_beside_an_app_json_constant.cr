# Standalone program type-checked by spec/amber/schema/dsl_compile_errors_spec.cr.
# It must compile: inside an app namespace with its own `JSON`, `String`, `Amber`
# and so on, the schema macros still name the standard library's and Amber's
# types from the root (#2254).
require "../../../../src/amber"

module AppWithItsOwnJSON
  module Amber
  end

  module Array
  end

  module Bool
  end

  module Bytes
  end

  module Float64
  end

  module Hash
  end

  module Int32
  end

  module IO
  end

  module JSON
  end

  module Set
  end

  module StaticArray
  end

  module String
  end

  module Time
  end

  module UInt8
  end

  class AddressSchema < ::Amber::Schema::Definition
    field :city, ::String
  end

  class OrderSchema < ::Amber::Schema::Definition
    include ::Amber::Schema::DSL

    string :code
    integer :quantity
    float :weight
    boolean :paid
    datetime :placed_at
    array :tags
    array :sizes, of: ::Int32
    hash :metadata
    hash :preferences, default: {"theme" => "dark"}
    hash :limits, default: {largest: 1}
    nested :billing, AddressSchema
    embedded :shipping, AddressSchema
    embedded_array :addresses, AddressSchema

    validates_length :code, min: 1, max: 8
    validates_range :quantity, min: 1, max: 9
    validates_format :code, :hostname
    validates_pattern :code, "^[a-z]+$"
    validates_enum :code, ["ab", "cd"]
  end

  class OrdersController
    include ::Amber::Schema::ControllerIntegration

    def action_of_the_last_schema_run : ::String?
      @schema_action
    end
  end

  class Reading
    include ::Amber::Schema::CBOR::Serializable

    getter value : ::Int64
  end

  class LaterReading < Reading
  end
end

# A method's body is type-checked only when something calls it.
schema = AppWithItsOwnJSON::OrderSchema.new({} of ::String => ::JSON::Any)
schema.validate
schema.code
schema.quantity
schema.weight
schema.paid
schema.placed_at
schema.tags
schema.sizes
schema.metadata
schema.preferences
schema.limits
schema.billing
schema.billing_schema
schema.shipping
schema.shipping_schema
schema.addresses

controller = AppWithItsOwnJSON::OrdersController.new
controller.request_data = controller.request_data
controller.validation_result = controller.validation_result
controller.validated_schema = controller.validated_schema
controller.action_of_the_last_schema_run

AppWithItsOwnJSON::Reading.from_cbor(::Bytes.empty)
AppWithItsOwnJSON::Reading.from_cbor(::IO::Memory.new)
AppWithItsOwnJSON::LaterReading.from_cbor(::Bytes.empty)
