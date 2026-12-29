require "../../spec_helper"

class OpenAPIAddressSchema < Amber::Schema::Definition
  field :city, String, required: true
end

class OpenAPICreateSchema < Amber::Schema::Definition
  content_type "application/json", "application/cbor", "application/cose"
  additional_properties false
  field :name, String, required: true, min_length: 2, description: "Display name"
  field :age, Int32, min: 18
  field :trace_id, String, required: true, source: Amber::Schema::ParamSource::Header, source_name: "X-Trace-ID"
  field :preview, Bool, default: false, source: Amber::Schema::ParamSource::Query
  field :account_id, Int64, required: true, source: Amber::Schema::ParamSource::Path
  field :latitude, Float64
  field :longitude, Float64
  requires_together :latitude, :longitude
  field :email, String
  field :phone, String
  requires_one_of :email, :phone
  field :kind, String, enum: ["person", "business"]
  when_field :kind, "business" do
    field :company_name, String, required: true
  end
  nested :address, OpenAPIAddressSchema, required: true
end

class OpenAPIInheritingSchema < OpenAPICreateSchema
  field :nickname, String, required: true
end

class OpenAPIInheritingSchemaController < Amber::Controller::Base
  schema :create, OpenAPIInheritingSchema
end

class OpenAPIResponseSchema < Amber::Schema::Definition
  content_type "application/json", "application/cbor", "application/cose"
  field :id, Int64, required: true
  field :name, String, required: true
end

class OpenAPISchemaController < Amber::Controller::Base
  schema :create, OpenAPICreateSchema
  response_schema :create, OpenAPIResponseSchema, status: 201, description: "User created"
end

class OpenAPIDefaultStatusController < Amber::Controller::Base
  response_schema :show, OpenAPIResponseSchema
end

class OpenAPI1564PetsController < Amber::Controller::Base
  def index
    ""
  end

  def index_2
    ""
  end

  def update
    ""
  end
end

class OpenAPI1564SecondPetsController < Amber::Controller::Base
  def index
    ""
  end
end

class OpenAPI1564SourceNameSchema < Amber::Schema::Definition
  field :display_name, String, required: true, source_name: "display-name"
  field :single_char, String, source_name: "x"
  field :lat, Float64, source_name: "lat-deg"
  field :lng, Float64, source_name: "lng-deg"
  field :alt, Float64, source_name: "alt-m"
  requires_together :lat, :lng
  requires_together :lat, :alt
  field :contact_email, String, source_name: "contact-email"
  field :contact_phone, String, source_name: "contact-phone"
  requires_one_of :contact_email, :contact_phone
  field :account_kind, String, enum: ["person", "business"], source_name: "account-kind"
  when_field :account_kind, "business" do
    field :company_name, String, required: true, source_name: "company-name"
  end
end

class OpenAPI1564SourceNameController < Amber::Controller::Base
  schema :create, OpenAPI1564SourceNameSchema

  def create
    ""
  end
end

class OpenAPI1564OverlapGroupsSchema < Amber::Schema::Definition
  field :alpha, String
  field :beta, String
  field :gamma, String
  field :delta, String
  requires_together :alpha, :beta, :gamma
  requires_together :alpha, :beta
  requires_together :alpha, :delta
end

class OpenAPI1564OverlapGroupsController < Amber::Controller::Base
  schema :create, OpenAPI1564OverlapGroupsSchema

  def create
    ""
  end
end

class OpenAPI1564EdgeSchema < Amber::Schema::Definition
  field :fallback_label, String, required: true, source_name: ""
  requires_together :fallback_label
end

class OpenAPI1564EdgeController < Amber::Controller::Base
  schema :create, OpenAPI1564EdgeSchema

  def create
    ""
  end
end

private def responses_by_path(routes : Hash(String, Tuple(String, String))) : Hash(String, JSON::Any)
  Amber::Schema::RouteRegistry.clear
  routes.each do |path, (controller, action)|
    Amber::Schema::RouteRegistry.add_route({controller: controller, action: action, verb: "POST", path: path})
  end
  document = JSON.parse(Amber::Schema::OpenAPI.generate(title: "Amber API", version: "2.0.0"))
  document["paths"].as_h.transform_values(&.["post"]["responses"])
ensure
  Amber::Schema::RouteRegistry.clear
end

describe Amber::Schema::OpenAPI do
  it "generates request, response, parameter, binary media, and validation documentation from one contract" do
    Amber::Schema::RouteRegistry.clear
    Amber::Schema::RouteRegistry.add_route({
      controller: "OpenAPISchemaController",
      action:     "create",
      verb:       "POST",
      path:       "/users/:account_id",
    })

    document = JSON.parse(Amber::Schema::OpenAPI.generate(
      title: "Amber API",
      version: "2.0.0",
      server_url: "https://example.test"
    ))

    document["openapi"].as_s.should eq("3.1.0")
    operation = document["paths"]["/users/{account_id}"]["post"]
    operation["requestBody"]["content"]["application/json"]["schema"]["$ref"].as_s.should contain("OpenAPICreateSchemaRequestBody")
    operation["requestBody"]["content"]["application/cbor"]["schema"]["$ref"].as_s.should contain("OpenAPICreateSchemaRequestBody")
    operation["requestBody"]["content"]["application/cose"]["schema"]["format"].as_s.should eq("binary")
    operation["responses"]["201"]["description"].as_s.should eq("User created")
    operation["responses"]["415"]["description"].as_s.should contain("media type")
    operation["responses"]["422"]["description"].as_s.should contain("validation")
    operation["responses"]["500"]["description"].as_s.should contain("response schema")

    parameters = operation["parameters"].as_a
    parameters.any? { |parameter| parameter["name"].as_s == "X-Trace-ID" && parameter["in"].as_s == "header" }.should be_true
    parameters.any? { |parameter| parameter["name"].as_s == "preview" && parameter["in"].as_s == "query" }.should be_true
    parameters.any? { |parameter| parameter["name"].as_s == "account_id" && parameter["in"].as_s == "path" }.should be_true

    component = document["components"]["schemas"]["OpenAPICreateSchemaRequestBody"]
    component["required"].as_a.map(&.as_s).should contain("name")
    component["properties"]["name"]["minLength"].as_i.should eq(2)
    component["properties"]["name"]["description"].as_s.should eq("Display name")
    component["properties"].as_h.has_key?("trace_id").should be_false
    component["properties"].as_h.has_key?("account_id").should be_false
    component["additionalProperties"].as_bool.should be_false
    component["properties"]["address"]["$ref"].as_s.should contain("OpenAPIAddressSchema")
    document["components"]["schemas"]["OpenAPIAddressSchema"]["required"].as_a.map(&.as_s).should contain("city")
    component["dependentRequired"]["latitude"].as_a.map(&.as_s).should contain("longitude")
    relationships = component["allOf"].to_json
    relationships.should contain("oneOf")
    relationships.should contain("if")
    relationships.should contain("then")
    relationships.should contain("company_name")
  ensure
    Amber::Schema::RouteRegistry.clear
  end

  it "describes the inherited declarations of a subclass schema next to its own" do
    Amber::Schema::RouteRegistry.clear
    {"OpenAPISchemaController" => "/users/:account_id", "OpenAPIInheritingSchemaController" => "/friends/:account_id"}.each do |controller, path|
      Amber::Schema::RouteRegistry.add_route({controller: controller, action: "create", verb: "POST", path: path})
    end

    document = JSON.parse(Amber::Schema::OpenAPI.generate(title: "Amber API", version: "2.0.0"))
    parent = document["components"]["schemas"]["OpenAPICreateSchemaRequestBody"].as_h
    subclass = document["components"]["schemas"]["OpenAPIInheritingSchemaRequestBody"].as_h

    subclass["properties"].as_h.keys.should eq(parent["properties"].as_h.keys + ["nickname"])
    subclass["required"].as_a.map(&.as_s).should eq(["name", "address", "nickname"])
    subclass["additionalProperties"].as_bool.should be_false
    subclass["dependentRequired"].should eq(parent["dependentRequired"])
    subclass["allOf"].should eq(parent["allOf"])
    parent["properties"].as_h.has_key?("nickname").should be_false

    operation = document["paths"]["/friends/{account_id}"]["post"]
    operation["requestBody"]["content"].as_h.keys.should eq(["application/json", "application/cbor", "application/cose"])
    operation["parameters"].should eq(document["paths"]["/users/{account_id}"]["post"]["parameters"])
  ensure
    Amber::Schema::RouteRegistry.clear
  end

  describe "#generate" do
    it "emits unique operationIds across GET, auto-registered HEAD, PUT, and PATCH routes" do
      Amber::Schema::RouteRegistry.clear
      router = Amber::Router::Router.new
      router.draw :api do
        namespace "/api/v1" do
          get "/pets", OpenAPI1564PetsController, :index
          put "/pets/:id", OpenAPI1564PetsController, :update
          patch "/pets/:id", OpenAPI1564PetsController, :update
        end
      end

      document = JSON.parse(Amber::Schema::OpenAPI.generate(title: "Pets API", version: "1.0.0"))
      pets_path = document["paths"]["/api/v1/pets"].as_h
      pets_path.has_key?("options").should be_false
      pets_path["get"]["operationId"].as_s.should eq("get_OpenAPI1564PetsController_index")
      pets_path["head"]["operationId"].as_s.should eq("head_OpenAPI1564PetsController_index")

      pet_path = document["paths"]["/api/v1/pets/{id}"].as_h
      pet_path["put"]["operationId"].as_s.should eq("put_OpenAPI1564PetsController_update")
      pet_path["patch"]["operationId"].as_s.should eq("patch_OpenAPI1564PetsController_update")

      list_of_operation_ids = document["paths"].as_h.values.flat_map do |path_item|
        path_item.as_h.values.compact_map(&.["operationId"]?.try(&.as_s))
      end
      list_of_operation_ids.uniq.size.should eq(list_of_operation_ids.size)
    ensure
      Amber::Schema::RouteRegistry.clear
    end

    context "at the boundary: an action with and without a declared response" do
      it "names the declared status, and `default` where none is declared" do
        responses = responses_by_path({
          "/declared"        => {"OpenAPISchemaController", "create"},
          "/declared-as-200" => {"OpenAPIDefaultStatusController", "show"},
          "/undeclared"      => {"OpenAPI1564PetsController", "index"},
        })

        responses["/declared"].as_h.keys.should eq(["201", "400", "415", "422", "500"])
        responses["/declared-as-200"].as_h.keys.should eq(["200", "400", "415", "422", "500"])
        responses["/declared-as-200"]["200"]["description"].as_s.should eq("Successful response")
        responses["/undeclared"].as_h.keys.should eq(["default", "400", "415", "422", "500"])
        responses["/undeclared"]["default"].as_h.should eq({"description" => "The action declares no response"})
      end
    end

    context "just past the boundary: another action of a controller that declares a response" do
      it "takes no status from its neighbor" do
        responses = responses_by_path({"/neighbor" => {"OpenAPISchemaController", "index"}})
        responses["/neighbor"].as_h.keys.should eq(["default", "400", "415", "422", "500"])
        responses["/neighbor"]["default"]["description"].as_s.should eq("The action declares no response")
      end
    end

    context "at the boundary: same verb, controller, and action mounted on multiple paths" do
      it "disambiguates duplicate operationIds without colliding with existing suffixed action names" do
        Amber::Schema::RouteRegistry.clear
        Amber::Schema::RouteRegistry.add_route({controller: "OpenAPI1564PetsController", action: "index", verb: "GET", path: "/v1/pets"})
        Amber::Schema::RouteRegistry.add_route({controller: "OpenAPI1564PetsController", action: "index_2", verb: "GET", path: "/v1/pets-v2"})
        Amber::Schema::RouteRegistry.add_route({controller: "OpenAPI1564PetsController", action: "index", verb: "GET", path: "/v2/pets"})
        Amber::Schema::RouteRegistry.add_route({controller: "OpenAPI1564PetsController", action: "index", verb: "GET", path: "/v3/pets"})

        document = JSON.parse(Amber::Schema::OpenAPI.generate(title: "Pets API", version: "1.0.0"))
        document["paths"]["/v1/pets"]["get"]["operationId"].as_s.should eq("get_OpenAPI1564PetsController_index")
        document["paths"]["/v1/pets-v2"]["get"]["operationId"].as_s.should eq("get_OpenAPI1564PetsController_index_2")
        document["paths"]["/v2/pets"]["get"]["operationId"].as_s.should eq("get_OpenAPI1564PetsController_index_3")
        document["paths"]["/v3/pets"]["get"]["operationId"].as_s.should eq("get_OpenAPI1564PetsController_index_4")
      ensure
        Amber::Schema::RouteRegistry.clear
      end
    end

    context "at the boundary: overwriting the same path and verb releases the prior operationId" do
      it "does not skip suffix numbers when an earlier route at the same slot is replaced" do
        Amber::Schema::RouteRegistry.clear
        Amber::Schema::RouteRegistry.add_route({controller: "OpenAPI1564PetsController", action: "index", verb: "GET", path: "/slot"})
        Amber::Schema::RouteRegistry.add_route({controller: "OpenAPI1564SecondPetsController", action: "index", verb: "GET", path: "/slot"})
        Amber::Schema::RouteRegistry.add_route({controller: "OpenAPI1564PetsController", action: "index", verb: "GET", path: "/other"})

        document = JSON.parse(Amber::Schema::OpenAPI.generate(title: "Pets API", version: "1.0.0"))
        document["paths"]["/slot"]["get"]["operationId"].as_s.should eq("get_OpenAPI1564SecondPetsController_index")
        document["paths"]["/other"]["get"]["operationId"].as_s.should eq("get_OpenAPI1564PetsController_index")
      ensure
        Amber::Schema::RouteRegistry.clear
      end
    end

    context "at the boundary: body fields with source_name across properties, required, dependentRequired, and allOf" do
      it "emits wire names consistently and merges multiple requires_together groups" do
        Amber::Schema::RouteRegistry.clear
        Amber::Schema::RouteRegistry.add_route({controller: "OpenAPI1564SourceNameController", action: "create", verb: "POST", path: "/items"})

        document = JSON.parse(Amber::Schema::OpenAPI.generate(title: "Items API", version: "1.0.0"))
        component = document["components"]["schemas"]["OpenAPI1564SourceNameSchemaRequestBody"]
        properties = component["properties"].as_h
        properties.has_key?("display-name").should be_true
        properties.has_key?("display_name").should be_false
        properties.has_key?("x").should be_true
        properties.has_key?("single_char").should be_false

        required = component["required"].as_a.map(&.as_s)
        required.should contain("display-name")
        required.should_not contain("display_name")

        dependent_required = component["dependentRequired"].as_h
        dependent_required["lat-deg"].as_a.map(&.as_s).should eq(["lng-deg", "alt-m"])
        dependent_required["lng-deg"].as_a.map(&.as_s).should eq(["lat-deg"])
        dependent_required["alt-m"].as_a.map(&.as_s).should eq(["lat-deg"])

        all_of = component["allOf"].as_a
        conditional = all_of.find { |entry| entry.as_h.has_key?("if") } || fail("expected conditional allOf entry")
        conditional["if"]["required"].as_a.map(&.as_s).should eq(["account-kind"])
        conditional["if"]["properties"].as_h.has_key?("account-kind").should be_true
        conditional["then"]["required"].as_a.map(&.as_s).should eq(["company-name"])

        one_of = all_of.find { |entry| entry.as_h.has_key?("oneOf") } || fail("expected oneOf allOf entry")
        one_of_fields = one_of["oneOf"].as_a.flat_map { |alt| alt["required"].as_a.map(&.as_s) }
        one_of_fields.should eq(["contact-email", "contact-phone"])
      ensure
        Amber::Schema::RouteRegistry.clear
      end
    end

    context "at the boundary: overlapping requires_together groups with shared members" do
      it "merges dependencies without duplicating shared fields" do
        Amber::Schema::RouteRegistry.clear
        Amber::Schema::RouteRegistry.add_route({controller: "OpenAPI1564OverlapGroupsController", action: "create", verb: "POST", path: "/overlap"})

        document = JSON.parse(Amber::Schema::OpenAPI.generate(title: "Overlap API", version: "1.0.0"))
        dependent_required = document["components"]["schemas"]["OpenAPI1564OverlapGroupsSchemaRequestBody"]["dependentRequired"].as_h
        dependent_required["alpha"].as_a.map(&.as_s).should eq(["beta", "gamma", "delta"])
        dependent_required["beta"].as_a.map(&.as_s).should eq(["alpha", "gamma"])
        dependent_required["gamma"].as_a.map(&.as_s).should eq(["alpha", "beta"])
        dependent_required["delta"].as_a.map(&.as_s).should eq(["alpha"])
      ensure
        Amber::Schema::RouteRegistry.clear
      end
    end

    context "just past the boundary: empty source_name and single-field requires_together" do
      it "falls back to the field name for empty source_name and omits empty dependentRequired lists" do
        Amber::Schema::RouteRegistry.clear
        Amber::Schema::RouteRegistry.add_route({controller: "OpenAPI1564EdgeController", action: "create", verb: "POST", path: "/edge"})

        document = JSON.parse(Amber::Schema::OpenAPI.generate(title: "Edge API", version: "1.0.0"))
        component = document["components"]["schemas"]["OpenAPI1564EdgeSchemaRequestBody"]
        component["properties"].as_h.has_key?("fallback_label").should be_true
        component["properties"].as_h.has_key?("").should be_false
        component["required"].as_a.map(&.as_s).should eq(["fallback_label"])
        component.as_h.has_key?("dependentRequired").should be_false
      ensure
        Amber::Schema::RouteRegistry.clear
      end
    end
  end
end
