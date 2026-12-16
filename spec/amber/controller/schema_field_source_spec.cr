require "../../spec_helper"

class ClosedFieldSourceSchema < Amber::Schema::Definition
  content_type "application/json"
  additional_properties false

  field :name, String, required: true
  field :display_name, String, source_name: "displayName"
  field :request_id, String, required: true, source: Amber::Schema::ParamSource::Header, source_name: "X-Request-ID"
  field :preview, Bool, default: false, source: Amber::Schema::ParamSource::Query
  field :locale, String, default: "en", source: Amber::Schema::ParamSource::Cookie
end

class OpenFieldSourceSchema < Amber::Schema::Definition
  content_type "application/json"

  field :name, String, required: true
  field :display_name, String, source_name: "displayName"
  field :request_id, String, required: true, source: Amber::Schema::ParamSource::Header, source_name: "X-Request-ID"
  field :preview, Bool, default: false, source: Amber::Schema::ParamSource::Query
  field :locale, String, default: "en", source: Amber::Schema::ParamSource::Cookie
end

class OptionalHeaderFieldSourceSchema < Amber::Schema::Definition
  content_type "application/json"

  field :name, String, required: true
  field :request_id, String, source: Amber::Schema::ParamSource::Header, source_name: "X-Request-ID"
end

class ClosedOptionalHeaderFieldSourceSchema < Amber::Schema::Definition
  content_type "application/json"
  additional_properties false

  field :name, String, required: true
  field :request_id, String, source: Amber::Schema::ParamSource::Header, source_name: "X-Request-ID"
end

class ClosedPathFieldSourceSchema < Amber::Schema::Definition
  content_type "application/json"
  additional_properties false

  field :id, Int64, required: true, source: Amber::Schema::ParamSource::Path
  field :name, String, required: true
end

class OpenPathFieldSourceSchema < Amber::Schema::Definition
  content_type "application/json"

  field :id, Int64, required: true, source: Amber::Schema::ParamSource::Path
  field :name, String, required: true
end

# Gives a spec each way a controller can read `params`.
module FieldSourceParamsReader
  def param(name : String) : String
    params[name]
  end

  def param?(name : String) : String?
    params[name]?
  end

  def has_param?(name : String) : Bool
    params.has_key?(name)
  end

  def all_params(name : String) : Array(String)
    params.fetch_all(name).map(&.to_s)
  end

  def params_as_hash : Hash(String, String?)
    hash = {} of String => String?
    params.to_h.each { |key, value| hash[key.to_s] = value.try(&.to_s) }
    hash
  end
end

class ClosedFieldSourceController < Amber::Controller::Base
  include FieldSourceParamsReader
  schema :create, ClosedFieldSourceSchema

  def create
  end
end

class OpenFieldSourceController < Amber::Controller::Base
  include FieldSourceParamsReader
  schema :create, OpenFieldSourceSchema

  def create
  end
end

class OptionalHeaderFieldSourceController < Amber::Controller::Base
  include FieldSourceParamsReader
  schema :create, OptionalHeaderFieldSourceSchema
  schema :update, ClosedOptionalHeaderFieldSourceSchema

  def create
  end

  def update
  end
end

class PathFieldSourceController < Amber::Controller::Base
  include FieldSourceParamsReader
  schema :update, ClosedPathFieldSourceSchema
  schema :replace, OpenPathFieldSourceSchema

  def update
  end

  def replace
  end
end

private def field_source_context(body : String, headers = HTTP::Headers.new, path = "/pets", method = "POST") : HTTP::Server::Context
  request_headers = HTTP::Headers{"Content-Type" => "application/json", "Accept" => "application/json"}
  request_headers.merge!(headers)
  request = HTTP::Request.new(method, path, request_headers, IO::Memory.new(body))
  HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
end

private def error_codes_by_field(controller) : Array({String, String})
  result = controller.validation_result || raise "the controller holds no validation result"
  result.errors.map { |error| {error.field, error.code} }
end

describe "schema fields and their declared sources" do
  describe "a closed schema" do
    it "accepts a request whose fields each arrive from their declared source" do
      context = field_source_context(
        %({"name":"Mochi","displayName":"Mo"}),
        HTTP::Headers{"X-Request-ID" => "gateway-id", "Cookie" => "locale=fr"},
        "/pets?preview=true"
      )
      controller = ClosedFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(200)
      validated = controller.validated_as(ClosedFieldSourceSchema)
      validated.request_id.should eq("gateway-id")
      validated.display_name.should eq("Mo")
      validated.preview.should be_true
      validated.locale.should eq("fr")
    end

    it "rejects a body key that names a header field when the header is absent" do
      context = field_source_context(%({"name":"Mochi","request_id":"spoofed"}))
      controller = ClosedFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(422)
      error_codes_by_field(controller).should contain({"request_id", "required_field_missing"})
      error_codes_by_field(controller).should contain({"request_id", "unexpected_field"})
    end

    it "rejects a body key that names a header field when the header is present" do
      context = field_source_context(
        %({"name":"Mochi","request_id":"attacker-id"}),
        HTTP::Headers{"X-Request-ID" => "gateway-id"}
      )
      controller = ClosedFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(422)
      error_codes_by_field(controller).should eq([{"request_id", "unexpected_field"}])
    end

    it "rejects a body key that names a query field" do
      context = field_source_context(
        %({"name":"Mochi","preview":true}),
        HTTP::Headers{"X-Request-ID" => "gateway-id"}
      )
      controller = ClosedFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(422)
      error_codes_by_field(controller).should eq([{"preview", "unexpected_field"}])
    end

    it "rejects a body key that names a cookie field" do
      context = field_source_context(
        %({"name":"Mochi","locale":"xx"}),
        HTTP::Headers{"X-Request-ID" => "gateway-id", "Cookie" => "locale=fr"}
      )
      controller = ClosedFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(422)
      error_codes_by_field(controller).should eq([{"locale", "unexpected_field"}])
    end

    it "rejects a body key that carries a body field's name in place of its source name" do
      context = field_source_context(
        %({"name":"Mochi","displayName":"Mo","display_name":"Other"}),
        HTTP::Headers{"X-Request-ID" => "gateway-id"}
      )
      controller = ClosedFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(422)
      error_codes_by_field(controller).should eq([{"display_name", "unexpected_field"}])
    end

    it "rejects a body key no field declares" do
      context = field_source_context(
        %({"name":"Mochi","color":"gray"}),
        HTTP::Headers{"X-Request-ID" => "gateway-id"}
      )
      controller = ClosedFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(422)
      error_codes_by_field(controller).should eq([{"color", "unexpected_field"}])
    end
  end

  describe "a schema that allows additional properties" do
    it "keeps the header's value when the body carries the field's name" do
      context = field_source_context(
        %({"name":"Mochi","request_id":"attacker-id","preview":true,"locale":"xx","display_name":"Other","displayName":"Mo"}),
        HTTP::Headers{"X-Request-ID" => "gateway-id", "Cookie" => "locale=fr"}
      )
      controller = OpenFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(200)
      validated = controller.validated_as(OpenFieldSourceSchema)
      validated.request_id.should eq("gateway-id")
      validated.preview.should be_false
      validated.locale.should eq("fr")
      validated.display_name.should eq("Mo")
    end

    it "reports a required header field as missing when only the body carries its name" do
      context = field_source_context(%({"name":"Mochi","request_id":"spoofed"}))
      controller = OpenFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(422)
      error_codes_by_field(controller).should eq([{"request_id", "required_field_missing"}])
    end

    it "passes on a body key no field declares" do
      context = field_source_context(
        %({"name":"Mochi","color":"gray"}),
        HTTP::Headers{"X-Request-ID" => "gateway-id"}
      )
      controller = OpenFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(200)
      validated_params = controller.validated_params || raise "no validated params"
      validated_params["color"].as_s.should eq("gray")
    end
  end

  describe "a query key that names a field declared for another source" do
    it "is rejected by a closed schema" do
      context = field_source_context(
        %({"name":"Mochi"}),
        HTTP::Headers{"X-Request-ID" => "gateway-id"},
        "/pets?request_id=spoofed&locale=xx&display_name=Other"
      )
      controller = ClosedFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(422)
      error_codes_by_field(controller).should eq([
        {"request_id", "unexpected_field"},
        {"locale", "unexpected_field"},
        {"display_name", "unexpected_field"},
      ])
    end

    it "is left out by a schema that allows additional properties" do
      context = field_source_context(
        %({"name":"Mochi"}),
        HTTP::Headers{"X-Request-ID" => "gateway-id"},
        "/pets?request_id=spoofed&locale=xx"
      )
      controller = OpenFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(200)
      validated = controller.validated_as(OpenFieldSourceSchema)
      validated.request_id.should eq("gateway-id")
      validated.locale.should eq("en")
    end
  end

  describe "params after validation" do
    it "answers a declared field from the validated data through every accessor" do
      context = field_source_context(
        %({"name":"Mochi","request_id":"from-body"}),
        HTTP::Headers{"X-Request-ID" => "gateway-id"},
        "/pets?request_id=from-query"
      )
      controller = OpenFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(200)
      controller.param("request_id").should eq("gateway-id")
      controller.param?("request_id").should eq("gateway-id")
      controller.has_param?("request_id").should be_true
      controller.all_params("request_id").should eq(["gateway-id"])
      controller.params_as_hash["request_id"].should eq("gateway-id")
    end

    it "has no value for an optional header field the body names when the header is absent" do
      context = field_source_context(%({"name":"Mochi","request_id":"spoofed"}))
      controller = OptionalHeaderFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(200)
      controller.validated_as(OptionalHeaderFieldSourceSchema).request_id.should be_nil
      controller.param?("request_id").should be_nil
      controller.has_param?("request_id").should be_false
      controller.all_params("request_id").should be_empty
      controller.params_as_hash.has_key?("request_id").should be_false
      expect_raises(KeyError, %(Missing param name: "request_id")) { controller.param("request_id") }
    end

    it "has no value for an optional header field the query string names when the header is absent" do
      context = field_source_context(%({"name":"Mochi"}), path: "/pets?request_id=spoofed&X-Request-ID=spoofed-too")
      controller = OptionalHeaderFieldSourceController.new(context)

      controller.run_before_filter(:create)

      context.response.status_code.should eq(200)
      controller.param?("request_id").should be_nil
      controller.param?("X-Request-ID").should be_nil
      controller.has_param?("request_id").should be_false
      controller.all_params("request_id").should be_empty
      controller.params_as_hash.has_key?("request_id").should be_false
      controller.params_as_hash.has_key?("X-Request-ID").should be_false
    end

    it "rejects the query-string form on a closed schema" do
      context = field_source_context(%({"name":"Mochi"}), path: "/pets?request_id=spoofed")
      controller = OptionalHeaderFieldSourceController.new(context)

      controller.run_before_filter(:update)

      context.response.status_code.should eq(422)
      error_codes_by_field(controller).should eq([{"request_id", "unexpected_field"}])
    end

    it "still answers a key no field declares from the raw params" do
      context = field_source_context(
        %({"name":"Mochi"}),
        HTTP::Headers{"X-Request-ID" => "gateway-id"},
        "/pets?page=2"
      )
      controller = OpenFieldSourceController.new(context)

      controller.run_before_filter(:create)

      controller.param?("page").should eq("2")
      controller.has_param?("page").should be_true
    end
  end

  describe "a path field" do
    # Drawn before each example: the router is shared by every spec file,
    # and a file that runs in between may have drawn it afresh.
    before_each do
      Amber::Server.router.draw :web do
        put "/field-source-pets/:id", PathFieldSourceController, :update
        patch "/field-source-pets/:id", PathFieldSourceController, :replace
      end
    end

    it "is read from the route" do
      context = field_source_context(%({"name":"Mochi"}), path: "/field-source-pets/7", method: "PUT")
      controller = PathFieldSourceController.new(context)

      controller.run_before_filter(:update)

      context.response.status_code.should eq(200)
      controller.validated_as(ClosedPathFieldSourceSchema).id.should eq(7)
      controller.param("id").should eq("7")
    end

    it "is rejected by a closed schema when the body repeats it" do
      context = field_source_context(%({"name":"Mochi","id":9}), path: "/field-source-pets/7", method: "PUT")
      controller = PathFieldSourceController.new(context)

      controller.run_before_filter(:update)

      context.response.status_code.should eq(422)
      error_codes_by_field(controller).should eq([{"id", "unexpected_field"}])
    end

    it "keeps the route's value on a schema that allows additional properties" do
      context = field_source_context(%({"name":"Mochi","id":9}), path: "/field-source-pets/7?id=11", method: "PATCH")
      controller = PathFieldSourceController.new(context)

      controller.run_before_filter(:replace)

      context.response.status_code.should eq(200)
      controller.validated_as(OpenPathFieldSourceSchema).id.should eq(7)
      controller.param("id").should eq("7")
      controller.all_params("id").should eq(["7"])
    end
  end
end
