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

class ClosedFieldSourceController < Amber::Controller::Base
  schema :create, ClosedFieldSourceSchema

  def create
  end
end

class OpenFieldSourceController < Amber::Controller::Base
  schema :create, OpenFieldSourceSchema

  def create
  end
end

private def field_source_context(body : String, headers = HTTP::Headers.new, path = "/pets") : HTTP::Server::Context
  request_headers = HTTP::Headers{"Content-Type" => "application/json", "Accept" => "application/json"}
  request_headers.merge!(headers)
  request = HTTP::Request.new("POST", path, request_headers, IO::Memory.new(body))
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
end
