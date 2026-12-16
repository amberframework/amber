require "../../spec_helper"

# The shape the `SchemaParamsWrapper#json` examples parse a value into.
private struct SchemaIntegrationSpecAddress
  include JSON::Serializable

  getter city : String
end

# A wrapper over validated *data* and the params of a GET with *query*,
# where "address" is a declared schema field.
private def schema_integration_spec_wrapper(data : Hash(String, JSON::Any), query : String = "") : Amber::Controller::SchemaParamsWrapper
  Amber::Controller::SchemaParamsWrapper.new(data, HTTP::Request.new("GET", "/?#{query}").params, Set{"address"})
end

describe "Amber::Controller Schema Integration" do
  describe "backward compatibility" do
    it "still allows access to original params validation" do
      # Create a test request context
      request = HTTP::Request.new("GET", "/test?name=John&age=30")
      response = HTTP::Server::Response.new(IO::Memory.new)
      context = HTTP::Server::Context.new(request, response)

      # Create a test controller
      controller = TestController.new(context)

      # Should be able to access params through query parameters
      controller.params["name"].should eq "John"
      controller.params["age"].should eq "30"
    end
  end

  describe "Schema API integration" do
    it "provides access to Schema validation methods" do
      request = HTTP::Request.new("POST", "/test")
      response = HTTP::Server::Response.new(IO::Memory.new)
      context = HTTP::Server::Context.new(request, response)

      controller = TestController.new(context)

      # Should have Schema integration methods
      controller.responds_to?(:request_data).should be_true
      controller.responds_to?(:validation_result).should be_true
      controller.responds_to?(:validated_params).should be_true
      controller.responds_to?(:validation_failed?).should be_true
      controller.responds_to?(:respond_with).should be_true
      controller.responds_to?(:respond_with_error).should be_true
    end

    it "can merge request data from multiple sources" do
      request = HTTP::Request.new("POST", "/test?query=value")
      request.headers["Content-Type"] = "application/json"
      request.body = IO::Memory.new("{\"body\":\"data\"}")

      response = HTTP::Server::Response.new(IO::Memory.new)
      context = HTTP::Server::Context.new(request, response)

      controller = TestController.new(context)

      # Test merging data (this should work with query params and body)
      merged_data = controller.merge_request_data

      # Should include query params
      merged_data["query"]?.should_not be_nil
      merged_data["query"].as_s.should eq "value"

      # Should include body data
      merged_data["body"]?.should_not be_nil
      merged_data["body"].as_s.should eq "data"
    end

    it "merges standard browser form data" do
      request = HTTP::Request.new("POST", "/pets?source=guide")
      request.headers["Content-Type"] = "application/x-www-form-urlencoded"
      request.body = IO::Memory.new("name=Ruby&species=Dog&adopted=true")

      # Route matching checks form parameters for `_method` before the
      # controller runs, consuming the raw body and caching the parsed fields.
      request.params.override_method?(HTTP::Request::METHOD)

      response = HTTP::Server::Response.new(IO::Memory.new)
      context = HTTP::Server::Context.new(request, response)
      controller = TestController.new(context)

      merged_data = controller.merge_request_data

      merged_data["source"].as_s.should eq "guide"
      merged_data["name"].as_s.should eq "Ruby"
      merged_data["species"].as_s.should eq "Dog"
      merged_data["adopted"].as_bool.should be_true
    end
  end

  describe "SchemaParamsWrapper#json" do
    it "parses a validated value into the named type" do
      wrapper = schema_integration_spec_wrapper({"address" => JSON::Any.new(%({"city":"Boston"}))})
      wrapper.json("address", SchemaIntegrationSpecAddress).city.should eq "Boston"
    end

    it "parses an undeclared raw parameter into the named type" do
      wrapper = schema_integration_spec_wrapper({} of String => JSON::Any, URI::Params.encode({"shipping" => %({"city":"Nashua"})}))
      wrapper.json(:shipping, SchemaIntegrationSpecAddress).city.should eq "Nashua"
    end

    {"a missing required field" => %({}), "a wrong-typed field" => %({"city":7}), "text that is not JSON" => %({"city")}.each do |description, json|
      it "refuses #{description} with a 400 BadRequest" do
        wrapper = schema_integration_spec_wrapper({"address" => JSON::Any.new(json)})
        error = expect_raises(Amber::Exceptions::BadRequest, %(Parameter "address" is not JSON of the expected shape)) do
          wrapper.json("address", SchemaIntegrationSpecAddress)
        end
        error.status_code.should eq 400
      end
    end

    it "refuses a declared field validation left out, even when the query carries it" do
      wrapper = schema_integration_spec_wrapper({} of String => JSON::Any, URI::Params.encode({"address" => %({"city":"Boston"})}))
      expect_raises(Amber::Exceptions::BadRequest, %(Parameter "address" has no JSON value)) do
        wrapper.json("address", SchemaIntegrationSpecAddress)
      end
    end

    it "refuses an empty validated value" do
      wrapper = schema_integration_spec_wrapper({"address" => JSON::Any.new("")})
      expect_raises(Amber::Exceptions::BadRequest, %(Parameter "address" has no JSON value)) do
        wrapper.json("address", SchemaIntegrationSpecAddress)
      end
    end
  end

  describe "#validation_failed?" do
    it "returns true after request schema validation fails and false after it succeeds" do
      ok_request = HTTP::Request.new(
        "POST",
        "/validation-check",
        HTTP::Headers{"Content-Type" => "application/json"},
        %({"name":"Ada"})
      )
      ok_context = HTTP::Server::Context.new(ok_request, HTTP::Server::Response.new(IO::Memory.new))
      ok_controller = ValidationFailedCheckController1561.new(ok_context)
      ok_controller.run_before_filter(:create)
      ok_controller.validation_failed?.should be_false

      bad_request = HTTP::Request.new(
        "POST",
        "/validation-check",
        HTTP::Headers{"Content-Type" => "application/json"},
        %({})
      )
      bad_context = HTTP::Server::Context.new(bad_request, HTTP::Server::Response.new(IO::Memory.new))
      bad_controller = ValidationFailedCheckController1561.new(bad_context)
      bad_controller.run_before_filter(:create)
      bad_controller.validation_failed?.should be_true
    end

    context "at the boundary: before any validation has run" do
      it "returns false when @validation_result is nil" do
        context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), HTTP::Server::Response.new(IO::Memory.new))
        ValidationFailedCheckController1561.new(context).validation_failed?.should be_false
      end
    end

    context "just past the boundary: malformed JSON request body" do
      it "returns true when request parsing fails before field validation" do
        malformed_request = HTTP::Request.new(
          "POST",
          "/validation-check",
          HTTP::Headers{"Content-Type" => "application/json"},
          "{not-json"
        )
        malformed_context = HTTP::Server::Context.new(malformed_request, HTTP::Server::Response.new(IO::Memory.new))
        malformed_controller = ValidationFailedCheckController1561.new(malformed_context)
        malformed_controller.run_before_filter(:create)
        malformed_controller.validation_failed?.should be_true
        malformed_controller.validated_params.should be_nil
      end
    end
  end
end

class ValidationFailedCheckSchema1561 < Amber::Schema::Definition
  field :name, String, required: true
end

class ValidationFailedCheckController1561 < Amber::Controller::Base
  schema :create, ValidationFailedCheckSchema1561

  def create
    "ok"
  end
end

# Test controller that includes Schema integration
class TestController < Amber::Controller::Base
  # Make protected methods public for testing
  def params
    super
  end

  def merge_request_data
    super
  end

  def test
    "test action"
  end
end

describe Amber::Controller::SchemaParamsWrapper do
  describe "#[]" do
    it "returns an object value as JSON text that params.json reads back" do
      wrapper = schema_integration_spec_wrapper({"address" => JSON.parse(%({"city":"Boston"}))})
      wrapper["address"].should eq %({"city":"Boston"})
      wrapper.json("address", SchemaIntegrationSpecAddress).city.should eq "Boston"
    end

    it "returns an array value as JSON text" do
      wrapper = schema_integration_spec_wrapper({"address" => JSON.parse("[1,2]")})
      wrapper["address"].should eq "[1,2]"
      wrapper.json("address", Array(Int64)).should eq [1_i64, 2_i64]
    end

    it "keeps the text of strings, numbers and booleans" do
      {JSON::Any.new("x") => "x", JSON::Any.new(7_i64) => "7", JSON::Any.new(1.5) => "1.5", JSON::Any.new(true) => "true"}.each do |value, text|
        schema_integration_spec_wrapper({"address" => value})["address"].should eq text
      end
    end

    context "at the boundary: an empty object, an empty array and a nested null" do
      it "writes {}, [] and null as JSON" do
        schema_integration_spec_wrapper({"address" => JSON.parse("{}")})["address"].should eq "{}"
        schema_integration_spec_wrapper({"address" => JSON.parse("[]")})["address"].should eq "[]"
        schema_integration_spec_wrapper({"address" => JSON.parse(%({"a":[{"b":null}]}))})["address"].should eq %({"a":[{"b":null}]})
      end
    end

    context "just past the boundary: a declared field validation left out" do
      it "raises KeyError instead of reading the query" do
        wrapper = schema_integration_spec_wrapper({} of String => JSON::Any, URI::Params.encode({"address" => %({"city":"Boston"})}))
        expect_raises(KeyError, %(Missing param name: "address")) { wrapper["address"] }
      end
    end
  end

  describe "#to_h" do
    it "holds an object value as JSON text" do
      schema_integration_spec_wrapper({"address" => JSON.parse(%({"city":"Boston"}))}).to_h["address"].should eq %({"city":"Boston"})
    end

    context "at the boundary: an empty object and a null value" do
      it "holds {} as JSON text and null as nil" do
        schema_integration_spec_wrapper({"address" => JSON.parse("{}")}).to_h["address"].should eq "{}"
        schema_integration_spec_wrapper({"address" => JSON::Any.new(nil)}).to_h["address"].should be_nil
      end
    end

    context "just past the boundary: a declared field validation left out" do
      it "leaves the field out even when the query carries it" do
        hash = schema_integration_spec_wrapper({} of String => JSON::Any, URI::Params.encode({"address" => %({"city":"Boston"})})).to_h
        hash.has_key?("address").should be_false
      end
    end
  end
end
