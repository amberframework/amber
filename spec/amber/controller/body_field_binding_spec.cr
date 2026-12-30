require "../../spec_helper"

private class BodyFieldSchema < Amber::Schema::Definition
  field :first, String
  field :second, String
  field :third, String
  field :fourth, String
  field :fifth, String
  field :sixth, String
  field :seventh, String
  field :eighth, String
end

private class PlainFieldSchema < Amber::Schema::Definition
  field :first, String
  field :second, String
end

private class AliasedFieldSchema < Amber::Schema::Definition
  field :first, String, source_name: "primary"
  field :second, String
end

private class HeaderFieldSchema < Amber::Schema::Definition
  field :first, String, source: Amber::Schema::ParamSource::Header
  field :second, String
end

private class BodyFieldReader < Amber::Controller::Base
  # Reports keys that a closed schema would reject.
  def shadowing_keys : Array(String)
    read_request_data_by_declared_source(BodyFieldSchema).list_of_shadowing_keys
  end

  # Observes binding before validation can reorder or discard a field.
  def bound_keys : Array(String)
    read_request_data_by_declared_source(BodyFieldSchema).data.keys
  end

  # Reports the bound fields in order, with the keys a closed schema rejects.
  def bound_fields(schema : Amber::Schema::Definition.class) : {Array({String, JSON::Any}), Array(String)}
    bound = read_request_data_by_declared_source(schema)
    {bound.data.to_a, bound.list_of_shadowing_keys}
  end
end

private def body_field_reader(body : String, target : String = "/") : BodyFieldReader
  headers = HTTP::Headers{"Content-Type" => "application/json", "first" => "from the header"}
  BodyFieldReader.new(create_context(HTTP::Request.new("POST", target, headers, body)))
end

describe Amber::Schema::ControllerIntegration do
  describe "body field order" do
    it "keeps declared fields in order before extra keys for every subset and permutation" do
      fields = [%("first":"one"), %("second":"two"), %("extra":"other")]
      0_u8.upto(3_u8) do |size|
        fields.each_permutation(size.to_i) do |members|
          body = "{#{members.join(',')}}"
          # A non-shadowing query forces ordinary source binding.
          reference = body_field_reader(body, "/?other=1").bound_keys
          body_field_reader(body).bound_keys.should eq(reference)
        end
      end
    end

    it "binds plain, aliased and header fields the same with and without an unrelated query key" do
      members = [%("first":"a"), %("primary":"b"), %("second":"c"), %("extra":"d")]
      checked = 0_u8
      {PlainFieldSchema, AliasedFieldSchema, HeaderFieldSchema}.each do |schema|
        0_u8.upto(4_u8) do |size|
          members.each_permutation(size.to_i) do |chosen|
            body = "{#{chosen.join(',')}}"
            # The query key sends every schema through general source binding.
            reference = body_field_reader(body, "/?other=1").bound_fields(schema)
            body_field_reader(body).bound_fields(schema).should eq(reference)
            checked += 1
          end
        end
      end
      checked.should eq(195)
    end

    it "reads an aliased field from its source name and reports its own name as a shadowing key" do
      reader = body_field_reader(%({"first":"a","primary":"b"}))
      reader.bound_fields(AliasedFieldSchema).should eq({[{"first", JSON::Any.new("b")}], ["first"]})
    end

    context "at the boundary: no other source" do
      it "keeps the binding cost below the two consumed-key sets" do
        reader = body_field_reader(%({"first":"a","second":"b","third":"c","fourth":"d","fifth":"e","sixth":"f","seventh":"g","eighth":"h"}))
        reader.bound_keys.size.should eq(8)
        bytes_allocated_per_call(2_048) { reader.bound_keys }.should be < 1_344_u64
      end
    end

    context "just past the boundary: a query key names a body field" do
      it "keeps a missing body field missing" do
        reader = body_field_reader("{}", "/?first=other")
        reader.bound_keys.should be_empty
        reader.shadowing_keys.should eq(["first"])
        body_field_reader(%({"extra":"x","second":"b","first":"a"})).bound_keys.should eq(["first", "second", "extra"])
      end
    end
  end
end
