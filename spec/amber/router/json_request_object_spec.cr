require "../../spec_helper"

describe Amber::Router::JSONRequestObject do
  describe ".read" do
    it "keeps application-defined fields" do
      Amber::Router::JSONRequestObject.read(%({"a":42})).schema_fields["a"].as_i.should eq 42
    end

    context "at the boundary: an array root is its own first level" do
      it "keeps the 512th container" do
        value = Amber::Router::JSONRequestObject.read("[" * 512 + "0" + "]" * 512).schema_fields["data"]
        512_u16.times { value = value[0] }
        value.as_i.should eq 0
      end
    end

    context "just past the boundary: an array root with 513 levels" do
      it "reports the first container over budget" do
        expect_raises(JSON::ParseException, "Nesting of 513 is too deep") do
          Amber::Router::JSONRequestObject.read("[" * 513 + "0" + "]" * 513)
        end
      end
    end
  end

  describe ".param_value" do
    it "returns text without JSON quotes" do
      Amber::Router::JSONRequestObject.param_value(JSON::Any.new("text")).should eq "text"
    end

    context "at the boundary: 512 levels" do
      it "returns the full nested representation" do
        field = "[" * 512 + "1" + "]" * 512
        value = Amber::Router::JSONRequestObject.read(field).schema_fields["data"]
        Amber::Router::JSONRequestObject.param_value(value).should eq field
      end
    end

    context "just past the boundary: a synthetic value with 513 levels" do
      it "enforces the same output depth even for an internally supplied value" do
        value = JSON::Any.new(nil)
        513_u16.times { value = JSON::Any.new([value]) }
        expect_raises(JSON::Error, "Nesting of 513 is too deep") do
          Amber::Router::JSONRequestObject.param_value(value)
        end
      end
    end
  end
end

describe Amber::Router::JSONRequestObject do
  describe "#to_params" do
    it "keeps the original text alongside the unquoted object fields" do
      body = %({"a":"text","b":2})
      document = Amber::Router::JSONRequestObject.read(body)
      document.to_params.should eq({"_json" => body, "a" => "text", "b" => "2"})
      document.schema_fields["a"].as_s.should eq "text"
    end

    context "at the boundary: one scalar byte" do
      it "keeps schema wrapper keys out of request params" do
        document = Amber::Router::JSONRequestObject.read("0")
        document.to_params.should eq({"_json" => "0"})
        document.schema_fields["value"].as_i.should eq 0
      end
    end

    context "just past the boundary: a second document" do
      it "refuses a trailing document before materializing params" do
        error = expect_raises(JSON::SerializableError, "Unexpected token: { at line 1, column 3") do
          Amber::Router::JSONRequestObject.read("{}{}").to_params
        end
        error.message.should eq "Unexpected token: { at line 1, column 3\n  parsing Amber::Router::JSONRequestObject::Envelope at line 1, column 1"
      end
    end
  end
end
