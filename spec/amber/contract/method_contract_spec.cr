require "../../spec_helper"

private def json_schema_of(parameter : Amber::Contract::ParameterContract) : JSON::Any
  JSON.parse(JSON.build { |json| parameter.to_json_schema(json) })
end

describe Amber::Contract::MethodContract do
  describe ".list_of_method_contracts" do
    it "reads Compression's constructor contract from its annotations" do
      list_of_contracts = Amber::Pipe::Compression.list_of_method_contracts
      list_of_contracts.map(&.method_label).should eq(["Amber::Pipe::Compression.new"])
      level, brotli_quality = list_of_contracts.first.list_of_parameters
      {level.parameter_name, level.type_name, level.minimum, level.maximum}.should eq({"level", "Int8", -1, 9})
      {brotli_quality.parameter_name, brotli_quality.minimum, brotli_quality.maximum}.should eq({"brotli_quality", 0, 11})
      brotli_quality.nil_means.should eq("offer gzip and deflate only")
      brotli_quality.nilable?.should be_true
    end

    it "reads an unbounded parameter's reason beside a bounded one" do
      contract = Amber::Controller::Helpers::TextHelpers.list_of_method_contracts.find! { |entry| entry.method_label.ends_with?("#word_wrap") }
      text, line_width = contract.list_of_parameters
      text.boundary_kind.unbounded?.should be_true
      text.bound_text.should eq("any value (any text wraps, and a word longer than the line stays whole)")
      line_width.bound_text.should eq("in 1..65535")
    end
  end
end

describe Amber::Contract::ParameterContract do
  describe "#to_json_schema" do
    it "writes a nilable range as an integer or null with both bounds" do
      brotli_quality = Amber::Pipe::Compression.list_of_method_contracts.first.list_of_parameters.last
      json_schema_of(brotli_quality).should eq(JSON.parse(%({"type":["integer","null"],"minimum":0,"maximum":11,"description":"nil: offer gzip and deflate only"})))
    end

    it "writes an unbounded parameter's reason as its description" do
      text = Amber::Controller::Helpers::TextHelpers.list_of_method_contracts.first.list_of_parameters.first
      json_schema_of(text).should eq(JSON.parse(%({"type":"string","description":"No bound: any text wraps, and a word longer than the line stays whole"})))
    end

    it "writes a character size as a string length" do
      first_name = Amber::Contract::ParameterContract.new("first_name", "String", :size, minimum: 1, maximum: 64, unit: "characters")
      json_schema_of(first_name).should eq(JSON.parse(%({"type":"string","minLength":1,"maxLength":64})))
    end

    it "writes an element size as an array's item count" do
      list_of_tags = Amber::Contract::ParameterContract.new("list_of_tags", "Array(String)", :size, minimum: 0, maximum: 8, unit: "elements")
      json_schema_of(list_of_tags).should eq(JSON.parse(%({"type":"array","minItems":0,"maxItems":8})))
    end
  end
end

describe Amber::Contract::BoundaryError do
  it "is an ArgumentError whose message names the method, the parameter, the bound and the value" do
    error = expect_raises(Amber::Contract::BoundaryError) { Amber::Pipe::Compression.new(level: 10) }
    error.should be_a(ArgumentError)
    error.message.should eq("Amber::Pipe::Compression.new: level must be in -1..9, got 10")
    {error.method_label, error.parameter_name}.should eq({"Amber::Pipe::Compression.new", "level"})
  end

  # The generated cases move with the annotation. Pin the public lower bound independently.
  it "refuses the compression level one step below -1 with the exact range" do
    error = expect_raises(Amber::Contract::BoundaryError) { Amber::Pipe::Compression.new(level: -2_i8) }
    error.message.should eq("Amber::Pipe::Compression.new: level must be in -1..9, got -2")
  end
end
