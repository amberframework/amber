require "../../spec_helper"
require "../../../src/amber/contract/spec"

# An endpoint's contract is its request schema: each field's bound is
# declared once, and from that one declaration come the request's
# validation, its OpenAPI schema and the boundary specs below.
class BoundaryContractListPostsSchema < Amber::Schema::Definition
  field :per_page, Int32, min: 1, max: 100, source: Amber::Schema::ParamSource::Query, description: "Posts on one page"
  field :title_search, String, min_length: 1, max_length: 64, source: Amber::Schema::ParamSource::Query, description: "Text the post title contains"
end

class BoundaryContractPostsController < Amber::Controller::Base
  schema :index, BoundaryContractListPostsSchema

  def index
    ""
  end
end

# The valid request the boundary cases start from, typed as the endpoint's
# callers send it.
private struct BoundaryContractListPostsRequest
  include JSON::Serializable

  getter per_page : Int32
  getter title_search : String

  def initialize(@per_page : Int32, @title_search : String)
  end
end

# Leaves out the title search, so only the page size is sent.
private struct BoundaryContractPageOnlyRequest
  include JSON::Serializable

  getter per_page : Int32

  def initialize(@per_page : Int32)
  end
end

# Sends the page size as text, the wrong type for an Int32 field.
private struct BoundaryContractTextPageRequest
  include JSON::Serializable

  getter per_page : Bool

  def initialize(@per_page : Bool)
  end
end

# Serializes to a JSON array, which names no schema field.
private struct BoundaryContractArrayRequest
  include JSON::Serializable

  def initialize
  end

  def to_json(json : JSON::Builder) : Nil
    json.array { json.number(20) }
  end
end

# Serializes to `{}`.
private struct BoundaryContractEmptyRequest
  include JSON::Serializable

  def initialize
  end
end

class BoundaryContractRequiredTitleSchema < Amber::Schema::Definition
  field :per_page, Int32, min: 1, max: 100
  field :title_search, String, required: true
end

Amber::Contract.describe_schema_boundaries(BoundaryContractListPostsSchema, BoundaryContractListPostsRequest.new(per_page: 20, title_search: "amber"))

describe Amber::Contract do
  describe ".describe_schema_boundaries" do
    it "turns a typed payload into the field map the schema validates" do
      fields = Amber::Contract.schema_fields_of(BoundaryContractListPostsRequest.new(per_page: 20, title_search: "amber"))
      fields.should eq({"per_page" => JSON::Any.new(20_i64), "title_search" => JSON::Any.new("amber")})
      BoundaryContractListPostsSchema.new(fields).validate.success?.should be_true
    end

    it "writes each bounded field's cases from the schema" do
      cases = Amber::Contract.schema_boundary_cases("per_page", BoundaryContractListPostsSchema.fields["per_page"])
      cases.map { |boundary_case| {boundary_case.value, boundary_case.accepted?} }.should eq([{1_i64, true}, {0_i64, false}, {100_i64, true}, {101_i64, false}])
    end

    context "at the boundary: a payload with every field the schema requires" do
      it "is accepted" do
        BoundaryContractRequiredTitleSchema.new(Amber::Contract.schema_fields_of(BoundaryContractListPostsRequest.new(per_page: 1, title_search: "a"))).validate.success?.should be_true
      end
    end

    context "just past the boundary: a payload the schema refuses" do
      it "keeps an empty payload as an empty map, which the schema refuses for its required field" do
        fields = Amber::Contract.schema_fields_of(BoundaryContractEmptyRequest.new)
        fields.should be_empty
        result = BoundaryContractRequiredTitleSchema.new(fields).validate
        result.errors.map { |error| {error.field, error.code, error.message} }.should eq([{"title_search", "required_field_missing", "Field 'title_search' is required"}])
      end

      it "keeps a payload missing a required field, which the schema refuses with that field alone" do
        result = BoundaryContractRequiredTitleSchema.new(Amber::Contract.schema_fields_of(BoundaryContractPageOnlyRequest.new(per_page: 20))).validate
        result.errors.map { |error| {error.field, error.code, error.message} }.should eq([{"title_search", "required_field_missing", "Field 'title_search' is required"}])
      end

      it "keeps a wrong-typed field, which the schema refuses with type_mismatch" do
        result = BoundaryContractRequiredTitleSchema.new(Amber::Contract.schema_fields_of(BoundaryContractTextPageRequest.new(per_page: true))).validate
        result.errors.map { |error| {error.field, error.code} }.should contain({"per_page", "type_mismatch"})
      end

      it "refuses a payload whose JSON is not an object with ArgumentError" do
        expect_raises(ArgumentError, "describe_schema_boundaries needs a payload whose JSON is an object, got [20]") do
          Amber::Contract.schema_fields_of(BoundaryContractArrayRequest.new)
        end
      end
    end
  end
end

describe "an endpoint's OpenAPI schema, from the same declaration" do
  it "states each query parameter's bounds" do
    Amber::Schema::RouteRegistry.clear
    Amber::Schema::RouteRegistry.add_route({
      controller: "BoundaryContractPostsController",
      action:     "index",
      verb:       "GET",
      path:       "/posts",
    })

    document = JSON.parse(Amber::Schema::OpenAPI.generate(title: "Posts", version: "1.0.0"))
    list_of_parameters = document["paths"]["/posts"]["get"]["parameters"].as_a
    per_page = list_of_parameters.find! { |parameter| parameter["name"] == "per_page" }
    per_page["in"].as_s.should eq("query")
    per_page["schema"]["minimum"].as_i.should eq(1)
    per_page["schema"]["maximum"].as_i.should eq(100)
    title_search = list_of_parameters.find! { |parameter| parameter["name"] == "title_search" }
    title_search["schema"]["minLength"].as_i.should eq(1)
    title_search["schema"]["maxLength"].as_i.should eq(64)
  end

  it "lists the answer of an action without a declared response under `default`" do
    Amber::Schema::RouteRegistry.clear
    Amber::Schema::RouteRegistry.add_route({
      controller: "BoundaryContractPostsController",
      action:     "index",
      verb:       "GET",
      path:       "/posts",
    })

    document = JSON.parse(Amber::Schema::OpenAPI.generate(title: "Posts", version: "1.0.0"))
    document["paths"]["/posts"]["get"]["responses"].as_h.keys.should eq(["default", "400", "415", "422", "500"])
  end
end
