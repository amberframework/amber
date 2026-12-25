require "../../spec_helper"
require "log/spec"

private class ServerFaultPetSchema < Amber::Schema::Definition
  field :pet_name, String, required: true
end

private class ServerFaultRequestSchema < Amber::Schema::Definition
  content_type "application/json", "application/vnd.amber.server-fault"
  field :pet_name, String, required: true
end

class SchemaServerFaultController < Amber::Controller::Base
  schema :create, ServerFaultRequestSchema
  response_schema :show, ServerFaultPetSchema
end

private def controller_answering(body : String = "{}", content_type : String = "application/json") : {SchemaServerFaultController, IO::Memory}
  headers = HTTP::Headers{"Content-Type" => content_type}
  output = IO::Memory.new
  context = HTTP::Server::Context.new(HTTP::Request.new("POST", "/pets", headers, body), HTTP::Server::Response.new(output))
  {SchemaServerFaultController.new(context), output}
end

private def received(controller : SchemaServerFaultController, output : IO::Memory) : HTTP::Client::Response
  controller.response.close
  HTTP::Client::Response.from_io(output.rewind)
end

private def request_id_of(response : HTTP::Client::Response) : String
  JSON.parse(response.body)["meta"]["request_id"].as_s
end

private def refuse_body_with(status_code : Int32) : HTTP::Client::Response
  Amber::Schema::Parser::ParserRegistry.register_body_parser("application/vnd.amber.server-fault") do |_body|
    raise Amber::Schema::RequestParseError.new("key store 10.0.0.7 is down\n", "key_store", status_code)
  end
  controller, output = controller_answering("x", "application/vnd.amber.server-fault")
  controller.run_schema_validation(:create)
  received(controller, output)
end

# In the test environment, which counts as outside development. The production
# fixture of this suite holds settings that a body parser cannot load.
describe "a server fault in a schema answer" do
  it "gives a response outside its contract a request id and logs the broken rules with it" do
    ::Log.capture("*", :error) do |logs|
      controller, output = controller_answering
      controller.respond_with({} of String => JSON::Any, schema_name: "show")
      response = received(controller, output)
      response.status_code.should eq 500
      response.body.should contain("response_schema_mismatch")
      id = request_id_of(response)
      id.should match(/\A[0-9a-f]{32}\z/)
      logs.check(:error, "Error 500 - POST /pets - Request ID: #{id} - Response did not satisfy its declared schema (pet_name: Field 'pet_name' is required)")
    end
  end

  it "gives an answer without a COSE key provider a request id and logs it" do
    ::Log.capture("*", :error) do |logs|
      controller, output = controller_answering
      controller.respond_with({} of String => JSON::Any, schema_name: "unbound", format: :cose, key_provider: nil)
      response = received(controller, output)
      response.status_code.should eq 500
      response.body.should contain("cose_not_configured")
      logs.check(:error, "Error 500 - POST /pets - Request ID: #{request_id_of(response)} - COSE response handling is not configured (no COSE key provider is set)")
    end
  end

  it "raises a broken schema definition as it is, which the Error pipe answers with 500" do
    exception = Amber::Schema::InvalidSchemaError.new("rules table on db.internal:5432 is missing")
    Amber::Schema::Parser::ParserRegistry.register_body_parser("application/vnd.amber.server-fault") { |_body| raise exception }
    controller, _output = controller_answering("x", "application/vnd.amber.server-fault")
    expect_raises(Amber::Schema::InvalidSchemaError, "rules table on db.internal:5432 is missing") { controller.run_schema_validation(:create) }.should be exception
  end

  context "at the boundary: a registered parser refuses the body with 499" do
    it "keeps the parser's message and adds no request id" do
      response = refuse_body_with(499)
      response.status_code.should eq 499
      response.body.should contain("10.0.0.7")
      response.body.should_not contain("request_id")
    end
  end

  context "just past the boundary: a registered parser answers 500 or 503" do
    {500, 503}.each do |status_code|
      it "answers #{status_code} with the fixed text and logs the parser's message, escaped" do
        ::Log.capture("*", :error) do |logs|
          response = refuse_body_with(status_code)
          response.status_code.should eq status_code
          response.body.should_not contain("10.0.0.7")
          JSON.parse(response.body)["errors"][0]["field"].as_s.should eq "body"
          response.body.should contain("The server could not answer this request.")
          logs.check(:error, "Error #{status_code} - POST /pets - Request ID: #{request_id_of(response)} - The server could not answer this request. (key store 10.0.0.7 is down\\n)")
          logged = logs.entry.exception.as(Amber::Support::LoggedException)
          logged.original.should be_a(Amber::Schema::RequestParseError)
          logged.message.should eq "key store 10.0.0.7 is down\\n"
        end
      end
    end

    it "shows the parser's message in development" do
      Amber.env = :development
      response = refuse_body_with(503)
      response.status_code.should eq 503
      response.body.should contain("10.0.0.7")
    ensure
      Amber.env = :test
    end
  end
end
