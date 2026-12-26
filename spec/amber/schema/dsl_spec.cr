require "../../spec_helper"

class TopLevelDSLArraySchema1561 < Amber::Schema::Definition
  include Amber::Schema::DSL

  array :items
  array :uuids, of: UUID
end

class TopLevelDSLValidatesSchema < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :price, String
  field :kind, String
  field :note, String

  validates :price do |value|
    !value.to_s.empty?
  end

  validates :note do
    true
  end

  validates do |context|
    if context.field_value("kind").try(&.as_s?) == "forbidden"
      context.add_error(Amber::Schema::CustomValidationError.new("kind", "Kind is forbidden"))
    end
  end

  validates_if context.field_value("kind").try(&.as_s?) == "special" do |context|
    if context.field_value("note").try(&.as_s?).to_s.empty?
      context.add_error(Amber::Schema::CustomValidationError.new("note", "Note is required for special kind"))
    end
  end
end

class TopLevelAddressSchema1551 < Amber::Schema::Definition
  field :city, String, required: true
end

# Declared outside `Amber::Schema`, so `embedded_array`'s expansion must name
# its constants from the root (#1551).
class TopLevelEmbeddedArraySchema1551 < Amber::Schema::Definition
  include Amber::Schema::DSL

  embedded_array :previous_addresses, TopLevelAddressSchema1551
end

# Each block form `validates`, `validates_if` and `validate` accept: no block
# argument, and a block argument under a name of the caller's choosing (#1551).
class TopLevelBlockArgumentsSchema1551 < Amber::Schema::Definition
  include Amber::Schema::DSL

  field :amount, String
  field :kind, String
  field :note, String

  validates :amount do |amount|
    amount.to_s != "0"
  end

  validates do
    if context.field_value("kind").try(&.as_s?) == "blocked"
      context.add_error(Amber::Schema::CustomValidationError.new("kind", "Kind is blocked"))
    end
  end

  validates do |ctx|
    if ctx.field_value("kind").try(&.as_s?) == "hidden"
      ctx.add_error(Amber::Schema::CustomValidationError.new("kind", "Kind is hidden"))
    end
  end

  validates_if context.field_value("kind").try(&.as_s?) == "special" do
    if context.field_value("note").try(&.as_s?).to_s.empty?
      context.add_error(Amber::Schema::CustomValidationError.new("note", "Note is required for special kind"))
    end
  end

  validates_if context.field_value("kind").try(&.as_s?) == "named" do |ctx|
    ctx.add_error(Amber::Schema::CustomValidationError.new("kind", "Kind is named"))
  end

  validate do
    if context.field_value("kind").try(&.as_s?) == "bare"
      context.add_error(Amber::Schema::CustomValidationError.new("kind", "Kind is bare"))
    end
  end

  validate do |ctx|
    if ctx.field_value("kind").try(&.as_s?) == "argument"
      ctx.add_error(Amber::Schema::CustomValidationError.new("kind", "Kind is an argument"))
    end
  end
end

private def block_arguments_errors_1551(data : Hash(String, String)) : Array(Tuple(String, String))
  input = data.transform_values { |text| JSON::Any.new(text) }
  TopLevelBlockArgumentsSchema1551.new(input).validate.errors.map { |error| {error.field, error.message.to_s} }
end

describe "Amber::Schema::DSL declared outside Amber::Schema (#1551)" do
  describe "embedded_array" do
    it "validates each element through the nested schema and names the failing element" do
      result = TopLevelEmbeddedArraySchema1551.new({
        "previous_addresses" => JSON::Any.new([
          JSON::Any.new({"city" => JSON::Any.new("Portsmouth")}),
          JSON::Any.new({} of String => JSON::Any),
        ]),
      }).validate

      result.errors.map(&.field).should eq ["previous_addresses[1].city"]
    end

    it "accepts an array whose every element is valid" do
      TopLevelEmbeddedArraySchema1551.new({
        "previous_addresses" => JSON::Any.new([JSON::Any.new({"city" => JSON::Any.new("Portsmouth")})]),
      }).validate.success?.should be_true
    end
  end

  describe "validates and validates_if block arguments" do
    it "passes valid data through every block form" do
      block_arguments_errors_1551({"amount" => "12", "kind" => "standard"}).should be_empty
    end

    it "gives a field block its value under the caller's name" do
      block_arguments_errors_1551({"amount" => "0", "kind" => "standard"}).should eq [{"amount", "Field 'amount' failed custom validation"}]
    end

    it "gives a schema-level block with no argument the context" do
      block_arguments_errors_1551({"amount" => "12", "kind" => "blocked"}).should eq [{"kind", "Kind is blocked"}]
    end

    it "gives a schema-level block the context under the caller's name" do
      block_arguments_errors_1551({"amount" => "12", "kind" => "hidden"}).should eq [{"kind", "Kind is hidden"}]
    end

    it "gives a validates_if block with no argument the context" do
      block_arguments_errors_1551({"amount" => "12", "kind" => "special"}).should eq [{"note", "Note is required for special kind"}]
      block_arguments_errors_1551({"amount" => "12", "kind" => "special", "note" => "ok"}).should be_empty
    end

    it "gives a validates_if block the context under the caller's name" do
      block_arguments_errors_1551({"amount" => "12", "kind" => "named"}).should eq [{"kind", "Kind is named"}]
    end

    it "gives a validate block with no argument the context" do
      block_arguments_errors_1551({"amount" => "12", "kind" => "bare"}).should eq [{"kind", "Kind is bare"}]
    end

    it "gives a validate block the context under the caller's name" do
      block_arguments_errors_1551({"amount" => "12", "kind" => "argument"}).should eq [{"kind", "Kind is an argument"}]
    end
  end
end

module Amber::Schema::DSLSpec
  class ShorthandSchema < Definition
    include DSL

    string :name, required: true, min_length: 2
    integer :age, min: 0
    float :score, max: 1.0
    boolean :active, default: true
    array :tags, of: String
    hash :metadata
    datetime :published_at

    validates_length :name, min: 3, max: 20
    validates_range :age, min: 1, max: 120
    validates_range :score, min: 0.0, max: 1.0
    validates_pattern :name, "^[A-Za-z]+$"
    validates_enum :age, [2, 3, 4]
  end

  class AddressSchema < Definition
    field :city, String, required: true
  end

  class EmbeddedSchema < Definition
    include DSL

    embedded :address, AddressSchema, required: true
    embedded_array :previous_addresses, AddressSchema
  end

  class RootedTypesSchema < Definition
    field :at, ::Time
    field :wait, ::Time::Span
    field :list, Array(::Time)
    field :upload, ::Hash(::String, ::JSON::Any)
  end

  class ElementSpellingsSchema < Definition
    include DSL

    array :words, of: (String)
    array :pairs, of: {String, Int32}
    array :named, of: {a: Int32}
    array :triples, of: Int32[3]
    array :pairs_or_nils, of: {String, Int32} | Nil
  end

  class AnyArraySchema < Definition
    include DSL

    array :anything
  end

  describe DSL do
    it "delegates shorthand fields to the authoritative field contract" do
      schema = ShorthandSchema.new({
        "name"         => JSON::Any.new("Amber"),
        "age"          => JSON::Any.new("2"),
        "score"        => JSON::Any.new("0.8"),
        "tags"         => JSON::Any.new("crystal,web"),
        "metadata"     => JSON::Any.new({"kind" => JSON::Any.new("guide")}),
        "published_at" => JSON::Any.new("2026-08-13T10:00:00Z"),
      })

      schema.validate.success?.should be_true
      schema.name.should eq("Amber")
      schema.age.should eq(2)
      schema.score.should eq(0.8)
      schema.active.should be_true
      schema.tags.should eq(["crystal", "web"])
    end

    it "applies shorthand validators through normal field options" do
      result = ShorthandSchema.new({
        "name"  => JSON::Any.new("A1"),
        "age"   => JSON::Any.new(9_i64),
        "score" => JSON::Any.new(1.5),
      }).validate

      result.failure?.should be_true
      result.errors.map(&.code).should contain("invalid_length")
      result.errors.map(&.code).should contain("invalid_format")
      result.errors.map(&.code).should contain("invalid_enum_value")
      result.errors.map(&.code).should contain("out_of_range")
    end

    it "validates embedded objects and arrays" do
      result = EmbeddedSchema.new({
        "address"            => JSON::Any.new({"city" => JSON::Any.new("Boston")}),
        "previous_addresses" => JSON::Any.new([
          JSON::Any.new({"city" => JSON::Any.new("Portsmouth")}),
          JSON::Any.new({} of String => JSON::Any),
        ]),
      }).validate

      result.failure?.should be_true
      result.errors.map(&.field).should contain("previous_addresses[1].city")
    end

    it "supports validates with a field and block argument, without block arguments, and with validates_if" do
      valid = TopLevelDSLValidatesSchema.new({
        "price" => JSON::Any.new("12.30"),
        "kind"  => JSON::Any.new("standard"),
        "note"  => JSON::Any.new("ok"),
      }).validate
      valid.success?.should be_true

      empty_price = TopLevelDSLValidatesSchema.new({
        "price" => JSON::Any.new(""),
        "kind"  => JSON::Any.new("standard"),
      }).validate
      empty_price.failure?.should be_true
      empty_price.errors.map(&.field).should contain("price")

      forbidden_kind = TopLevelDSLValidatesSchema.new({
        "price" => JSON::Any.new("12.30"),
        "kind"  => JSON::Any.new("forbidden"),
      }).validate
      forbidden_kind.failure?.should be_true
      forbidden_kind.errors.map(&.field).should contain("kind")

      missing_special_note = TopLevelDSLValidatesSchema.new({
        "price" => JSON::Any.new("12.30"),
        "kind"  => JSON::Any.new("special"),
      }).validate
      missing_special_note.failure?.should be_true
      missing_special_note.errors.map(&.field).should contain("note")
    end

    it "compiles and validates DSL array fields with default JSON::Any and UUID elements" do
      uuid = UUID.random
      schema = TopLevelDSLArraySchema1561.new({
        "items" => JSON::Any.new([JSON::Any.new("one"), JSON::Any.new(2_i64), JSON::Any.new(nil)]),
        "uuids" => JSON::Any.new([JSON::Any.new(uuid.to_s)]),
      })

      schema.validate.success?.should be_true
      schema.items.try(&.size).should eq(3)
      schema.uuids.should eq([uuid])
    end
  end
end

# The macros write `::String` and so on into the class; the recorded type name,
# which a type error shows and `OpenAPI` reads, stays as it was (#2254).
describe "Amber::Schema field type names that the macros record (#2254)" do
  it "names each shorthand field's type without the root `::`" do
    list_of_type_names = Amber::Schema::DSLSpec::ShorthandSchema.fields.transform_values(&.type)

    list_of_type_names.should eq({
      "name"         => "String",
      "age"          => "Int32",
      "score"        => "Float64",
      "active"       => "Bool",
      "tags"         => "Array(String)",
      "metadata"     => "Hash(String, JSON::Any)",
      "published_at" => "Time",
    })
  end

  it "names an array of any value as before, with its `::`" do
    Amber::Schema::DSLSpec::AnyArraySchema.fields["anything"].type.should eq("Array(::JSON::Any)")
  end

  it "names an array by its element type as the compiler reads it, however `of:` spells it" do
    Amber::Schema::DSLSpec::ElementSpellingsSchema.fields.transform_values(&.type).should eq({
      "words"         => "Array(String)",
      "pairs"         => "Array(::Tuple(String, Int32))",
      "named"         => "Array(::NamedTuple(a: Int32))",
      "triples"       => "Array(::StaticArray(Int32, 3))",
      "pairs_or_nils" => "Array(::Tuple(String, Int32) | Nil)",
    })
  end

  it "accepts an array whose element type is written in parentheses" do
    schema = Amber::Schema::DSLSpec::ElementSpellingsSchema.new(Hash(String, JSON::Any).from_json(%({"words":["a","b"]})))

    schema.validate.success?.should be_true
    schema.words.should eq(["a", "b"])
  end

  it "names a nested and an embedded array field's type as before" do
    fields = Amber::Schema::DSLSpec::EmbeddedSchema.fields

    fields["address"].type.should eq("Hash(String, JSON::Any)")
    fields["previous_addresses"].type.should eq("Array(Hash(String, JSON::Any))")
  end

  it "names a type the app wrote with `::` as the app wrote it" do
    Amber::Schema::DSLSpec::RootedTypesSchema.fields.transform_values(&.type).should eq({
      "at"     => "::Time",
      "wait"   => "::Time::Span",
      "list"   => "Array(::Time)",
      "upload" => "::Hash(::String, ::JSON::Any)",
    })
  end

  it "finds a coercion registered under the name the app wrote" do
    list_of_type_names = ["::Time", "::Time::Span", "Array(::Time)"]
    input = {"at" => JSON::Any.new("5s"), "wait" => JSON::Any.new("5s"), "list" => JSON::Any.new("5s")}

    Amber::Schema::DSLSpec::RootedTypesSchema.new(input).validate.errors.map(&.field).should eq ["at", "wait", "list"]
    begin
      list_of_type_names.each { |type_name| Amber::Schema::TypeCoercion.register(type_name) { |_value| JSON::Any.new("custom") } }

      result = Amber::Schema::DSLSpec::RootedTypesSchema.new(input).validate
      result.errors.should be_empty
      result.data.should eq({"at" => "custom", "wait" => "custom", "list" => "custom"})
    ensure
      Amber::Schema::TypeCoercion.clear_custom_coercions
    end
  end
end
