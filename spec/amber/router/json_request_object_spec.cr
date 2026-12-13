require "../../spec_helper"

describe Amber::Router::JSONRequestObject do
  describe ".read" do
    it "keeps application-defined fields" do
      Amber::Router::JSONRequestObject.read(%({"a":42}))["a"].as_i.should eq 42
    end

    context "at the boundary: an array root is its own first level" do
      it "keeps the 512th container" do
        value = Amber::Router::JSONRequestObject.read("[" * 512 + "0" + "]" * 512)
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
        value = Amber::Router::JSONRequestObject.read(field)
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
