require "../../spec_helper"
require "../../../src/amber/contract/spec"

# A contracted method of each shape the wrapper covers: a String size in
# characters and in bytes, a class method, a subclass that restates and
# narrows its parent's contract, and a generic type.
class ContractShapesNames
  include Amber::Contract::Enforced

  def rename(@[Amber::Contract::Size(min: 1, max: 4, unit: "characters")] first_name : String) : String
    first_name
  end

  def store(@[Amber::Contract::Size(min: 0, max: 4, unit: "bytes")] short_code : String) : String
    short_code
  end

  def tag(@[Amber::Contract::Size(min: 1, max: 3, unit: "elements", example_element: "red")] list_of_tags : Array(String)) : Int32
    list_of_tags.size
  end

  def self.page_offset(@[Amber::Contract::Range(min: 1, max: 200)] page_number : UInt8,
                       @[Amber::Contract::Range(min: 1, max: 100)] per_page : UInt8) : UInt16
    (page_number.to_u16 - 1) * per_page
  end
end

# A hand-written `self.new` whose parameters differ from `initialize`'s.
class ContractShapesCounter
  include Amber::Contract::Enforced

  getter count : UInt8

  def initialize(@count : UInt8)
  end

  def self.new(@[Amber::Contract::Range(min: 1, max: 5)] count : UInt8,
               @[Amber::Contract::Unbounded(reason: "any label", example: "visits")] label : String) : ContractShapesCounter
    new(count)
  end
end

# A hand-written `self.new` with the same parameter names as `initialize`.
class ContractShapesSameNameCounter
  include Amber::Contract::Enforced

  getter count : UInt8

  def initialize(@count : UInt8)
  end

  def self.new(@[Amber::Contract::Range(min: 1, max: 5)] count : UInt8) : ContractShapesSameNameCounter
    instance = allocate
    instance.initialize(count)
    instance
  end
end

class ContractShapesPager
  include Amber::Contract::Enforced

  def page(@[Amber::Contract::Range(min: 1, max: 200)] number : UInt8) : UInt8
    number
  end
end

class ContractShapesShortPager < ContractShapesPager
  def page(@[Amber::Contract::Range(min: 1, max: 9)] number : UInt8) : UInt8
    number
  end
end

# A subclass overload with other parameter types states its own bound.
class ContractShapesTextPager < ContractShapesPager
  def page(@[Amber::Contract::Size(min: 1, max: 3, unit: "characters")] number : String) : UInt8
    number.to_u8
  end
end

# An interface module mixed in ahead of the contract declares the method
# abstract; no call reaches it, so it needs no contract of its own.
module ContractShapesPageable
  abstract def page(number : UInt8) : UInt8
end

class ContractShapesInterfacePager < ContractShapesPager
  include ContractShapesPageable
end

class ContractShapesBox(T)
  include Amber::Contract::Enforced

  def resize(@[Amber::Contract::Range(min: 1, max: 16)] slot_count : UInt8) : UInt8
    slot_count
  end
end

Amber::Contract.describe_boundaries(ContractShapesNames) { ContractShapesNames.new }
Amber::Contract.describe_boundaries(ContractShapesCounter)
Amber::Contract.describe_boundaries(ContractShapesSameNameCounter)
Amber::Contract.describe_boundaries(ContractShapesPager) { ContractShapesPager.new }
Amber::Contract.describe_boundaries(ContractShapesShortPager) { ContractShapesShortPager.new }
Amber::Contract.describe_boundaries(ContractShapesBox) { ContractShapesBox(String).new }

describe "a byte-sized contract" do
  it "counts bytes, so four characters of two bytes each are refused" do
    error = expect_raises(Amber::Contract::BoundaryError) { ContractShapesNames.new.store("éééé") }
    error.message.should eq("ContractShapesNames#store: short_code must be 0 to 4 bytes, got 8 bytes")
  end

  it "writes the character bounds it implies and the exact byte bounds into its JSON Schema" do
    short_code = ContractShapesNames.list_of_method_contracts.find! { |entry| entry.method_label.ends_with?("#store") }.list_of_parameters.first
    schema = JSON.parse(JSON.build { |json| short_code.to_json_schema(json) })
    schema.should eq(JSON.parse(%({"type":"string","minLength":0,"maxLength":4,"x-minBytes":0,"x-maxBytes":4})))
  end
end

describe "an elements contract" do
  it "writes the array's item count into its JSON Schema" do
    list_of_tags = ContractShapesNames.list_of_method_contracts.find! { |entry| entry.method_label.ends_with?("#tag") }.list_of_parameters.first
    JSON.parse(JSON.build { |json| list_of_tags.to_json_schema(json) }).should eq(JSON.parse(%({"type":"array","minItems":1,"maxItems":3})))
  end
end

describe "a subclass overload with other parameter types" do
  it "runs under its own contract" do
    ContractShapesTextPager.new.page("12").should eq(12_u8)
    expect_raises(Amber::Contract::BoundaryError, "ContractShapesTextPager#page: number must be 1 to 3 characters, got 4 characters") do
      ContractShapesTextPager.new.page("1234")
    end
  end
end

describe "an abstract method mixed in ahead of a contract" do
  it "compiles, and the contract still guards the call" do
    expect_raises(Amber::Contract::BoundaryError, "ContractShapesPager#page") do
      ContractShapesInterfacePager.new.page(201_u8)
    end
  end
end

describe "a class method's contract" do
  it "is labeled Type.method in its data" do
    ContractShapesNames.list_of_method_contracts.map(&.method_label).should contain("ContractShapesNames.page_offset")
  end
end
