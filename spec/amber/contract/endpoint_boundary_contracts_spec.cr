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

private VALID_LIST_POSTS_REQUEST = {
  "per_page"     => JSON::Any.new(20_i64),
  "title_search" => JSON::Any.new("amber"),
}

Amber::Contract.describe_schema_boundaries(BoundaryContractListPostsSchema, VALID_LIST_POSTS_REQUEST)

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
end
