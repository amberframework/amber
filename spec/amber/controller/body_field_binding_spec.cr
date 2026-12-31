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

private class RequiredFieldSchema < Amber::Schema::Definition
  field :second, String, required: true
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
      keys = %w(first primary second extra)
      checked = 0_u16
      {PlainFieldSchema, AliasedFieldSchema, HeaderFieldSchema}.each do |schema|
        0_u8.upto(4_u8) do |size|
          keys.each_permutation(size.to_i) do |chosen|
            # Each bit says whether the key at that place carries an explicit null.
            (0_u8...(1_u8 << size)).each do |nulls|
              members = chosen.map_with_index { |key, place| nulls.bit(place) == 1 ? %("#{key}":null) : %("#{key}":"from #{key}") }
              body = "{#{members.join(',')}}"
              # The query key sends every schema through general source binding.
              reference = body_field_reader(body, "/?other=1").bound_fields(schema)
              body_field_reader(body).bound_fields(schema).should eq(reference)
              checked += 1
            end
          end
        end
      end
      checked.should eq(1_899)
    end

    it "keeps an explicit null apart from a missing field" do
      missing = body_field_reader("{}").bound_fields(RequiredFieldSchema)
      missing.should eq({[] of {String, JSON::Any}, [] of String})
      RequiredFieldSchema.new(missing.first.to_h).validate.errors.map(&.code).should eq(["required_field_missing"])

      null = body_field_reader(%({"second":null})).bound_fields(RequiredFieldSchema)
      null.should eq({[{"second", JSON::Any.new(nil)}], [] of String})
      RequiredFieldSchema.new(null.first.to_h).validate.errors.map(&.code).should eq(["type_mismatch"])
    end

    it "binds empty, false, zero and nested null values unchanged" do
      {"false", "0", %(""), "[]", "{}", "[null]", %({"inner":null}), %([{"inner":[null]}])}.each do |value|
        reader = body_field_reader(%({"second":#{value},"extra":#{value}}))
        reader.bound_fields(PlainFieldSchema).should eq({[{"second", JSON.parse(value)}, {"extra", JSON.parse(value)}], [] of String})
      end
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

    context "just past the boundary: the matched route has a parameter" do
      it "binds the value from the address to a field and to an additional property" do
        {
          {"first", %({"second":"b"}), %({"first":"address","second":"b"})},
          {"first", %({"first":"a","second":"b"}), %({"first":"address","second":"b"})},
          {"record", %({"second":"b"}), %({"second":"b"})},
          {"record", %({"second":"b","record":"c"}), %({"second":"b","record":"address"})},
        }.each do |route_parameter, body, expected|
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, body)
          request.matched_route[route_parameter] = "address"
          reader = BodyFieldReader.new(create_context(request))
          reader.bound_fields(PlainFieldSchema).should eq({JSON.parse(expected).as_h.to_a, [] of String})
        end
      end
    end
  end
end
