require "../../spec_helper"
require "../../../src/amber/testing"

class EnforcedCreateSchema < Amber::Schema::Definition
  content_type "application/json", "application/cbor", "application/cose"
  additional_properties false
  field :email, String, required: true, format: "email"
  field :age, Int32, required: true, min: 18
  field :newsletter, Bool, default: false
  field :request_id, String, required: true, source: Amber::Schema::ParamSource::Header, source_name: "X-Request-ID"
  field :preview, Bool, default: false, source: Amber::Schema::ParamSource::Query
  field :locale, String, default: "en", source: Amber::Schema::ParamSource::Cookie
end

class EnforcedResponseSchema < Amber::Schema::Definition
  content_type "application/json", "application/cbor", "application/cose"
  field :email, String, required: true
  field :age, Int32, required: true
end

class JSONOnlyResponseSchema < Amber::Schema::Definition
  field :name, String, required: true
end

class JSONOnlyResponseController < Amber::Controller::Base
  response_schema :show, JSONOnlyResponseSchema

  def show
    respond_with({"name" => JSON::Any.new("Amber")})
  end
end

class EnforcedSchemaController < Amber::Controller::Base
  schema :create, EnforcedCreateSchema
  response_schema :create, EnforcedResponseSchema

  class_property action_calls = 0

  def create
    self.class.action_calls += 1
    input = validated_as(EnforcedCreateSchema)
    respond_with({
      "email" => JSON::Any.new(input.email.not_nil!),
      "age"   => JSON::Any.new(input.age.not_nil!),
    })
  end
end

class XMLDeclaredCreateSchema < Amber::Schema::Definition
  content_type "application/json", "application/xml", "text/xml"
  field :name, String, required: true
end

class XMLDeclaredSchemaController < Amber::Controller::Base
  schema :create, XMLDeclaredCreateSchema

  class_property action_calls = 0

  def create
    self.class.action_calls += 1
    respond_with({"name" => JSON::Any.new(validated_as(XMLDeclaredCreateSchema).name.not_nil!)})
  end
end

class InlineSchemaController < Amber::Controller::Base
  schema :create do
    field :name, String, required: true
  end

  def create
    respond_with({"name" => validated_params.not_nil!["name"]})
  end
end

class HTMLSchemaFailureController < Amber::Controller::Base
  schema :create, EnforcedCreateSchema

  getter handled_action : Symbol?
  getter handled_errors = [] of Amber::Schema::Error

  protected def handle_schema_validation_failure(action : Symbol, result : Amber::Schema::LegacyResult) : Nil
    @handled_action = action
    @handled_errors = result.errors
    response.status_code = 422
    response.content_type = "text/html"
    context.content = "<p>Correct the form</p>"
  end

  def create
    raise "invalid requests must not reach the action"
  end
end

private def schema_context(body : String | Bytes, content_type = "application/json", accept = "application/json", path = "/users")
  request = HTTP::Request.new("POST", path, HTTP::Headers{
    "Content-Type" => content_type,
    "Accept"       => accept,
    "X-Request-ID" => "req-1",
    "Cookie"       => "locale=fr",
  }, body.is_a?(String) ? IO::Memory.new(body) : IO::Memory.new(body))
  output = IO::Memory.new
  response = HTTP::Server::Response.new(output)
  {HTTP::Server::Context.new(request, response), output}
end

private def response_body(output : IO::Memory) : Bytes
  bytes = output.to_slice
  separator_index = nil.as(Int32?)
  (0..bytes.size - 4).each do |index|
    if bytes[index] == 13_u8 && bytes[index + 1] == 10_u8 && bytes[index + 2] == 13_u8 && bytes[index + 3] == 10_u8
      separator_index = index
      break
    end
  end
  index = separator_index || raise "HTTP response did not contain a header separator"
  bytes[index + 4, bytes.size - index - 4]
end

describe "enforced controller schemas" do
  before_each do
    EnforcedSchemaController.action_calls = 0
  end

  it "automatically rejects invalid JSON before the action" do
    context, output = schema_context(%({"email":"not-an-email","age":17}))
    controller = EnforcedSchemaController.new(context)

    controller.run_before_filter(:create)

    context.response.status_code.should eq(422)
    context.content.should_not be_nil
    EnforcedSchemaController.action_calls.should eq(0)
    context.response.close
    output.to_s.should contain("invalid_format")
    output.to_s.should contain("out_of_range")
  end

  it "lets an HTML controller render its own schema failure without running the action" do
    context, _output = schema_context(%({"email":"not-an-email","age":17}))
    controller = HTMLSchemaFailureController.new(context)

    controller.run_before_filter(:create)

    controller.handled_action.should eq(:create)
    controller.handled_errors.should_not be_empty
    context.response.status_code.should eq(422)
    context.response.content_type.should eq("text/html")
    context.content.should eq("<p>Correct the form</p>")
  end

  it "coerces once and exposes typed schema getters to a successful action" do
    context, _output = schema_context(%({"email":"amber@example.com","age":"21"}))
    controller = EnforcedSchemaController.new(context)

    controller.run_before_filter(:create)
    context.content.should be_nil
    controller.validated_params.not_nil!["age"].as_i.should eq(21)
    controller.validated_as(EnforcedCreateSchema).newsletter.should be_false
    controller.validated_as(EnforcedCreateSchema).locale.should eq("fr")

    controller.create
    EnforcedSchemaController.action_calls.should eq(1)
    context.response.status_code.should eq(200)
  end

  it "binds query parameters through the same typed contract" do
    context, _output = schema_context(%({"email":"amber@example.com","age":21}), path: "/users?preview=true")
    controller = EnforcedSchemaController.new(context)

    controller.run_before_filter(:create)
    controller.validated_as(EnforcedCreateSchema).preview.should be_true
  end

  it "validates the same contract from CBOR" do
    body = Amber::Schema::CBOR.encode({
      "email" => JSON::Any.new("amber@example.com"),
      "age"   => JSON::Any.new(21_i64),
    })
    context, _output = schema_context(body, "application/cbor")
    controller = EnforcedSchemaController.new(context)

    controller.run_before_filter(:create)
    context.content.should be_nil
    controller.validated_as(EnforcedCreateSchema).age.should eq(21)
  end

  it "decrypts, decodes, and validates inbound COSE" do
    provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "test")
    Amber::Schema::COSE.configure(provider)
    cbor = Amber::Schema::CBOR.encode({
      "email" => JSON::Any.new("amber@example.com"),
      "age"   => JSON::Any.new(21_i64),
    })
    context, _output = schema_context(Amber::Schema::COSE.encrypt0(cbor, provider), "application/cose")
    controller = EnforcedSchemaController.new(context)

    controller.run_before_filter(:create)
    context.content.should be_nil
    controller.validated_as(EnforcedCreateSchema).email.should eq("amber@example.com")
  end

  it "negotiates and validates a CBOR response" do
    context, output = schema_context(%({"email":"amber@example.com","age":21}), accept: "application/cbor")
    controller = EnforcedSchemaController.new(context)
    controller.run_before_filter(:create)
    controller.create

    context.response.content_type.should eq("application/cbor")
    decoded = Amber::Schema::CBOR.decode_object(IO::Memory.new(response_body(output)))
    decoded["email"].as_s.should eq("amber@example.com")
    decoded["age"].as_i.should eq(21)
    context.response.headers["Content-Length"].to_i.should eq(response_body(output).size)
  end

  it "negotiates an authenticated COSE response that opens to the declared CBOR schema" do
    provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 11_u8), "response-key")
    Amber::Schema::COSE.configure(provider)
    context, output = schema_context(%({"email":"amber@example.com","age":21}), accept: "application/cose")
    controller = EnforcedSchemaController.new(context)
    controller.run_before_filter(:create)
    controller.create

    context.response.content_type.should eq("application/cose")
    context.response.headers["X-Amber-Wire-Format"].should contain("chacha20-poly1305")
    context.response.headers["Content-Length"].to_i.should eq(response_body(output).size)
    plaintext = Amber::Schema::COSE.decrypt0(IO::Memory.new(response_body(output)), provider)
    decoded = Amber::Schema::CBOR.decode_object(IO::Memory.new(plaintext))
    decoded["email"].as_s.should eq("amber@example.com")
  end

  it "stops malformed request bodies with HTTP 400" do
    context, output = schema_context(%({"email":), "application/json")
    EnforcedSchemaController.new(context).run_before_filter(:create)

    context.response.status_code.should eq(400)
    context.content.should_not be_nil
    context.response.close
    output.to_s.should contain("invalid_request_body")
  end

  it "rejects undeclared media types with HTTP 415" do
    context, _output = schema_context("name=Amber", "application/x-www-form-urlencoded")
    EnforcedSchemaController.new(context).run_before_filter(:create)

    context.response.status_code.should eq(415)
    context.content.should_not be_nil
  end

  it "answers XML request bodies with HTTP 415 even when a schema declares XML" do
    {"application/xml", "text/xml"}.each do |content_type|
      XMLDeclaredSchemaController.action_calls = 0
      context, output = schema_context(%(<user><name>Amber</name></user>), content_type)
      XMLDeclaredSchemaController.new(context).run_before_filter(:create)

      context.response.status_code.should eq(415)
      XMLDeclaredSchemaController.action_calls.should eq(0)
      context.response.close
      output.to_s.should contain("unsupported_media_type")
    end
  end

  it "runs an XML action once the application registers an XML body parser" do
    Amber::Schema::Parser::ParserRegistry.register_body_parser("application/xml") do |body|
      name = body.gets_to_end[/<name>([^<]*)<\/name>/, 1]? || ""
      {"name" => JSON::Any.new(name)}
    end
    XMLDeclaredSchemaController.action_calls = 0
    context, output = schema_context(%(<user><name>Amber</name></user>), "application/xml")
    controller = XMLDeclaredSchemaController.new(context)
    controller.run_before_filter(:create)
    context.content.should be_nil
    controller.create

    XMLDeclaredSchemaController.action_calls.should eq(1)
    context.response.close
    output.to_s.should contain(%("name":"Amber"))
  ensure
    Amber::Schema::Parser::ParserRegistry.request_body_parsers.delete("application/xml")
  end

  it "rejects undeclared body fields when the contract is closed" do
    context, output = schema_context(%({"email":"amber@example.com","age":21,"admin":true}))
    EnforcedSchemaController.new(context).run_before_filter(:create)

    context.response.status_code.should eq(422)
    context.response.close
    output.to_s.should contain("unexpected_field")
    output.to_s.should contain("admin")
  end

  it "returns HTTP 500 instead of emitting a response outside its contract" do
    context, output = schema_context(%({"email":"amber@example.com","age":21}))
    controller = EnforcedSchemaController.new(context)
    controller.run_before_filter(:create)

    controller.respond_with({"email" => JSON::Any.new("amber@example.com")})
    context.response.status_code.should eq(500)
    context.response.close
    output.to_s.should contain("response_schema_mismatch")
  end

  it "enforces the status code declared by the response contract" do
    context, output = schema_context(%({"email":"amber@example.com","age":21}))
    controller = EnforcedSchemaController.new(context)
    controller.run_before_filter(:create)

    controller.respond_with({
      "email" => JSON::Any.new("amber@example.com"),
      "age"   => JSON::Any.new(21_i64),
    }, status: 201)
    context.response.status_code.should eq(500)
    context.response.close
    output.to_s.should contain("response_schema_mismatch")
  end

  it "returns HTTP 406 instead of emitting a media type outside the response contract" do
    context, output = schema_context(%({}), accept: "application/cbor")
    controller = JSONOnlyResponseController.new(context)
    controller.run_before_filter(:show)
    controller.show

    context.response.status_code.should eq(406)
    context.response.close
    output.to_s.should contain("response_media_type_not_acceptable")
  end

  it "compiles and enforces action-local inline schemas" do
    context, output = schema_context(%({}))
    InlineSchemaController.new(context).run_before_filter(:create)

    context.response.status_code.should eq(422)
    context.response.close
    output.to_s.should contain("required_field_missing")
  end
end

class QueryOnlyGetSchema1562 < Amber::Schema::Definition
  field :include_visits, Bool, default: false, source: Amber::Schema::ParamSource::Query
end

class QueryOnlyGetController1562 < Amber::Controller::Base
  schema :show, QueryOnlyGetSchema1562

  def show
    "ok"
  end
end

describe Amber::Schema::ControllerIntegration do
  describe "#validate_request" do
    it "accepts query-only GET requests from ContextBuilder without returning 415" do
      context = Amber::Testing::ContextBuilder.new.method("GET").path("/pets/42?include_visits=true").build
      controller = QueryOnlyGetController1562.new(context)
      controller.run_before_filter(:show)

      context.response.status_code.should_not eq(415)
      controller.validated_as(QueryOnlyGetSchema1562).include_visits.should be_true
    end

    context "at the boundary: GET request with Content-Length 0 and no Content-Type" do
      it "applies query defaults without rejecting as 415" do
        request = HTTP::Request.new("GET", "/pets/42", HTTP::Headers{"Content-Length" => "0"}, IO::Memory.new(""))
        context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
        controller = QueryOnlyGetController1562.new(context)
        controller.run_before_filter(:show)

        context.response.status_code.should_not eq(415)
        controller.validated_as(QueryOnlyGetSchema1562).include_visits.should be_false
      end
    end

    context "just past the boundary: non-empty body with missing Content-Type" do
      it "still rejects requests that send a non-empty body without Content-Type as 415" do
        request = HTTP::Request.new("POST", "/users", HTTP::Headers.new, %({"email":"a@b.com","age":21}))
        context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
        EnforcedSchemaController.new(context).run_before_filter(:create)

        context.response.status_code.should eq(415)
        context.content.should_not be_nil
      end
    end
  end
end

describe Amber::Schema::Parser::ParserRegistry do
  describe ".parse_request" do
    it "parses a JSON request body and returns an empty hash for a bodyless GET" do
      post_request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, %({"name":"Ada"}))
      Amber::Schema::Parser::ParserRegistry.parse_request(post_request, QueryOnlyGetSchema1562)["name"].as_s.should eq("Ada")

      get_request = HTTP::Request.new("GET", "/")
      Amber::Schema::Parser::ParserRegistry.parse_request(get_request, QueryOnlyGetSchema1562).should be_empty
    end

    context "at the boundary: zero-length GET body with no Content-Type and a bound schema" do
      it "returns an empty hash instead of raising UnsupportedMediaTypeError" do
        empty_get = Amber::Testing::ContextBuilder.new.method("GET").path("/pets").build.request
        Amber::Schema::Parser::ParserRegistry.parse_request(empty_get, QueryOnlyGetSchema1562).should be_empty
      end
    end

    context "just past the boundary: non-empty body with missing Content-Type and a bound schema" do
      it "raises UnsupportedMediaTypeError" do
        missing_ct = HTTP::Request.new("POST", "/", HTTP::Headers.new, %({"name":"Ada"}))
        expect_raises(Amber::Schema::UnsupportedMediaTypeError, /missing/) do
          Amber::Schema::Parser::ParserRegistry.parse_request(missing_ct, QueryOnlyGetSchema1562)
        end
      end
    end
  end

  describe ".request_has_body?" do
    it "returns true for requests with a non-empty body or explicit Content-Type" do
      with_body = HTTP::Request.new("POST", "/", HTTP::Headers.new, "payload")
      Amber::Schema::Parser::ParserRegistry.request_has_body?(with_body).should be_true

      with_header = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, "")
      Amber::Schema::Parser::ParserRegistry.request_has_body?(with_header).should be_true
    end

    context "at the boundary: nil body or zero-length body without Content-Type" do
      it "returns false for bodyless GET and ContextBuilder GET requests" do
        nil_body = HTTP::Request.new("GET", "/")
        Amber::Schema::Parser::ParserRegistry.request_has_body?(nil_body).should be_false

        empty_get = Amber::Testing::ContextBuilder.new.method("GET").path("/pets").build.request
        Amber::Schema::Parser::ParserRegistry.request_has_body?(empty_get).should be_false
      end
    end

    context "just past the boundary: unknown-length streaming body, mismatched Content-Length, or malformed Content-Length" do
      it "fails closed by returning true when body length cannot be trusted as empty" do
        mismatched = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Length" => "0"}, IO::Memory.new("payload"))
        Amber::Schema::Parser::ParserRegistry.request_has_body?(mismatched).should be_true

        malformed = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Length" => "not-a-number"}, IO::Memory.new(""))
        Amber::Schema::Parser::ParserRegistry.request_has_body?(malformed).should be_true

        reader, writer = IO.pipe
        begin
          streaming = HTTP::Request.new("POST", "/", HTTP::Headers.new, reader)
          Amber::Schema::Parser::ParserRegistry.request_has_body?(streaming).should be_true
          Amber::Schema::Parser::ParserRegistry.request_has_body?(streaming).should_not be_false
        ensure
          reader.close
          writer.close
        end
      end
    end
  end
end
