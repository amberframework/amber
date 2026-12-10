require "../src/amber"

# Prints what boundary contracts generate, from the contracts alone:
# the contract table of two Amber methods, each parameter's JSON Schema, and
# the OpenAPI document of an endpoint whose request schema states its bounds.
#
#   crystal-alpha run examples/boundary_contracts_example.cr

module BoundaryContractsExample
  class ListPostsSchema < Amber::Schema::Definition
    field :per_page, Int32, min: 1, max: 100, source: Amber::Schema::ParamSource::Query, description: "Posts on one page"
    field :title_search, String, min_length: 1, max_length: 64, source: Amber::Schema::ParamSource::Query, description: "Text the post title contains"
  end

  class PostsController < Amber::Controller::Base
    schema :index, ListPostsSchema

    def index
      ""
    end
  end

  def self.print_contracts : Nil
    list_of_contracts = Amber::Pipe::Compression.list_of_method_contracts +
                        Amber::Controller::Helpers::TextHelpers.list_of_method_contracts
    STDOUT.puts "== Method contracts"
    STDOUT.puts list_of_contracts.to_pretty_json
    STDOUT.puts
    STDOUT.puts "== JSON Schema of each parameter"
    list_of_contracts.each do |contract|
      contract.list_of_parameters.each do |parameter|
        schema = JSON.build { |json| parameter.to_json_schema(json) }
        STDOUT.puts "#{contract.method_label} #{parameter.parameter_name}: #{schema}"
      end
    end
    STDOUT.puts
    STDOUT.puts "== OpenAPI for GET /posts"
    Amber::Schema::RouteRegistry.add_route({controller: "BoundaryContractsExample::PostsController", action: "index", verb: "GET", path: "/posts"})
    STDOUT.puts Amber::Schema::OpenAPI.generate(title: "Posts", version: "1.0.0")
  end
end

BoundaryContractsExample.print_contracts
