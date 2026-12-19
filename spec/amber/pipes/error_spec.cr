require "../../spec_helper"
require "log/spec"

# Runs the rules that *list_of_rules* builds for each request through the
# error pipe, so a failed rule comes back as the rendered HTTP response.
private def validated_response(query : String, accept : String, list_of_rules : Proc(Array(Amber::Validators::BaseRule))) : HTTP::Client::Response
  pipe = Amber::Pipe::Error.new
  pipe.next = ->(context : HTTP::Server::Context) do
    params = Amber::Validators::Params.new(context.params)
    list_of_rules.call.each { |rule| params.add_rule rule }
    params.validate!
    context.response.print "Accepted"
  end
  request = HTTP::Request.new("GET", "/validate-code#{query}", HTTP::Headers{"Accept" => accept})
  create_request_and_return_io(pipe, request)
end

private def list_of_code_rules : Array(Amber::Validators::BaseRule)
  [Amber::Validators::RequiredRule.new("code", "Invalid code", false) { |code| code == "A" }] of Amber::Validators::BaseRule
end

private def list_of_location_rules : Array(Amber::Validators::BaseRule)
  [
    Amber::Validators::RequiredRule.new("zone", "Unknown zone", false) { |zone| zone == "east" },
    Amber::Validators::RequiredRule.new("area", "Unknown area", false) { |area| area == "south" },
  ] of Amber::Validators::BaseRule
end

private def validate_code(query : String, accept : String) : HTTP::Client::Response
  validated_response(query, accept, ->list_of_code_rules)
end

module Amber
  module Pipe
    describe Error do
      describe "#call" do
        before_all do
          Amber::Server.router.draw :web do
            get "/validate-code", HelloController, :index
          end
        end

        it "traces the public response across a failed rule and bounds its allocation independently of the input" do
          list_of_responses = [] of String
          list_of_responses << validate_code("?code=A", "application/json").body
          list_of_responses << validate_code("?code=AB", "application/json").body
          list_of_responses << validate_code("?code=A", "application/json").body
          list_of_responses.should eq ["Accepted", %({"error":"Validation failed. code: Invalid code"}), "Accepted"]

          errors = [Amber::Validators::Error.new("code", "x" * 65_536_u32, "Invalid code")]
          failure = Amber::Exceptions::Validator::ValidationFailed.new(errors)
          failure.status_code.should eq 400
          failure.message.should eq "Validation failed. code: Invalid code"
          expect_allocation_under(4_096_u64, "build one validation error with a 64 KiB submitted value") do
            Amber::Exceptions::Validator::ValidationFailed.new(errors)
          end
        end

        it "reports a failed field rule without exposing the submitted value" do
          response = validate_code("?code=private", "application/json")
          response.body.should eq %({"error":"Validation failed. code: Invalid code"})
          response.status_code.should eq 400
        end

        context "at the boundary: the required code matches" do
          it "allows the handler to finish" do
            response = validate_code("?code=A", "application/json")
            response.status_code.should eq 200
            response.body.should eq "Accepted"
          end
        end

        context "just past the boundary: validation fails (RFC 9110 section 15.5.1)" do
          it "raises a 400 with the same public message and keeps the original failure for handlers" do
            request = HTTP::Request.new("GET", "/validate-code?code=AB")
            params = Amber::Validators::Params.new(request.params)
            params.add_rule Amber::Validators::RequiredRule.new("code", "Invalid code", false) { |code| code == "A" }
            failure = expect_raises(Amber::Exceptions::Validator::ValidationFailed, "Validation failed. code: Invalid code") do
              params.validate!
            end
            failure.message.should eq "Validation failed. code: Invalid code"
            failure.status_code.should eq 400
            failure.errors.first.value.should eq "AB"
          end

          it "retains both rule failures and reports them in declaration order" do
            params = location_rules("zone=west&area=north")

            failure = expect_raises(Amber::Exceptions::Validator::ValidationFailed) { params.validate! }
            failure.status_code.should eq 400
            failure.message.should eq "Validation failed. zone: Unknown zone, area: Unknown area"
            failure.errors.size.should eq 2
            failure.errors.first.value.should eq "west"
            failure.errors.last.value.should eq "north"
          end

          it "raises the same validation error for absent and empty required fields" do
            ["", "?code="].each do |query|
              request = HTTP::Request.new("GET", "/validate-code#{query}")
              params = Amber::Validators::Params.new(request.params)
              params.add_rule Amber::Validators::RequiredRule.new("code", "Invalid code", false) { |code| code == "A" }
              failure = expect_raises(Amber::Exceptions::Validator::ValidationFailed) { params.validate! }
              failure.status_code.should eq 400
              failure.message.should eq "Validation failed. code: Invalid code"
            end
          end

          it "returns the rule message as JSON without the submitted value" do
            response = validate_code("?code=AB", "application/json; charset=utf-8")
            response.status_code.should eq 400
            response.headers["Content-Type"].should eq "application/json"
            response.body.should eq %({"error":"Validation failed. code: Invalid code"})
          end

          it "returns a default HTML 400 page for a missing field" do
            response = validate_code("", "text/html")
            response.status_code.should eq 400
            response.headers["Content-Type"].should eq "text/html"
            response.body.should eq "<html><body><pre>Validation failed. code: Invalid code</pre></body></html>"
          end

          it "returns a plain text 400 for an empty required value" do
            response = validate_code("?code=", "*/*")
            response.status_code.should eq 400
            response.headers["Content-Type"].should eq "text/plain"
            response.body.should eq "Validation failed. code: Invalid code"
          end

          it "renders absent code and each location rule failure as a 400 in declaration order for every Accept type" do
            list_of_cases = {
              {"", ->list_of_code_rules, "Validation failed. code: Invalid code"},
              {"?zone=west&area=north", ->list_of_location_rules, "Validation failed. zone: Unknown zone, area: Unknown area"},
              {"?zone=west&area=south", ->list_of_location_rules, "Validation failed. zone: Unknown zone"},
              {"?zone=east&area=north", ->list_of_location_rules, "Validation failed. area: Unknown area"},
            }
            list_of_cases.each do |query, list_of_rules, message|
              {
                {"application/json", "application/json", %({"error":"#{message}"})},
                {"text/html", "text/html", "<html><body><pre>#{message}</pre></body></html>"},
                {"*/*", "text/plain", message},
              }.each do |accept, content_type, body|
                response = validated_response(query, accept, list_of_rules)
                response.status_code.should eq 400
                response.headers["Content-Type"].should eq content_type
                response.body.should eq body
              end
            end
            validated_response("?zone=east&area=south", "application/json", ->list_of_location_rules).body.should eq "Accepted"
          end
        end
      end

      # RFC 9110 sections 5.6.1, 12.4.2 and 12.5.1: the error page's media
      # type follows the Accept weights, not the first range.
      context "at the boundary: the error page's media type from Accept weights" do
        {
          {"application/json;q=0, text/html", "text/html"},
          {"text/html;q=0.5, application/json", "application/json"},
          {", application/json", "application/json"},
          {"application/json, text/html", "application/json"},
          {"text/html, application/json", "text/html"},
          {"Text/HTML;q=0.001", "text/html"},
        }.each do |accept, content_type|
          it "answers #{content_type} for #{accept.inspect}" do
            response = validate_code("?code=AB", accept)
            response.status_code.should eq 400
            response.headers["Vary"]?.should eq "Accept"
            response.headers["Content-Type"].should eq content_type
          end
        end
      end

      context "just past the boundary: Accept weights JSON and HTML at 0 or names neither" do
        {"application/json;q=0", "application/json;q=0, text/html;q=0", ",", "*/*", "text/csv"}.each do |accept|
          it "answers text/plain for #{accept.inspect}" do
            response = validate_code("?code=AB", accept)
            response.status_code.should eq 400
            response.headers["Vary"]?.should eq "Accept"
            response.headers["Content-Type"].should eq "text/plain"
            response.body.should eq "Validation failed. code: Invalid code"
          end
        end
      end

      it "returns status code 404 when route not found" do
        router = Error.new
        request = HTTP::Request.new("GET", "/missing-error-representation")

        response = create_request_and_return_io(router, request)

        response.status_code.should eq 404
        response.headers["Vary"]?.should eq "Accept"
      end

      it "returns status code 500 for all other exceptions" do
        error = Error.new
        error.next = ->(_context : HTTP::Server::Context) { raise "Oops!" }
        request = HTTP::Request.new("GET", "/")

        Amber::Server.router.draw :web do
          get "/", HelloController, :index
        end

        response = create_request_and_return_io(error, request)

        response.status_code.should eq 500
      end

      it "raises a client error again, with no error page and no error logged" do
        error = Error.new
        error.next = ->(_context : HTTP::Server::Context) { raise HTTP::Server::ClientError.new("Request body cut short") }
        request = HTTP::Request.new("GET", "/")

        Amber::Server.router.draw :web do
          get "/", HelloController, :index
        end

        ::Log.capture("*", :error) do |logs|
          expect_raises(HTTP::Server::ClientError, "Request body cut short") do
            create_request_and_return_io(error, request)
          end
          logs.empty
        end
      end
    end
  end
end

describe Amber::Exceptions::Validator::ValidationFailed do
  describe ".new" do
    context "at the boundary: an empty collection of rule failures" do
      it "retains the original empty collection and reports a complete HTTP 400 message" do
        list_of_errors = [] of Amber::Validators::Error
        failure = Amber::Exceptions::Validator::ValidationFailed.new(list_of_errors)
        failure.status_code.should eq 400
        failure.message.should eq "Validation failed."
        failure.errors.should be list_of_errors
        failure.errors.should be_empty
      end
    end

    context "just past the boundary: one rule failure" do
      it "retains the rule while omitting its submitted value from the message" do
        list_of_errors = [Amber::Validators::Error.new("code", "AB", "Invalid code")]
        failure = Amber::Exceptions::Validator::ValidationFailed.new(list_of_errors)
        failure.message.should eq "Validation failed. code: Invalid code"
        failure.status_code.should eq 400
        failure.errors.should be list_of_errors
      end
    end
  end
end

private def location_rules(query : String) : Amber::Validators::Params
  request = HTTP::Request.new("GET", "/validate-code?#{query}")
  params = Amber::Validators::Params.new(request.params)
  list_of_location_rules.each { |rule| params.add_rule rule }
  params
end

describe Amber::Validators::Params do
  describe "#validate! with independent location rules" do
    it "accepts a corrected pair after an earlier request failed" do
      rejected = location_rules("zone=west&area=south")
      failure = expect_raises(Amber::Exceptions::Validator::ValidationFailed) { rejected.validate! }
      failure.status_code.should eq 400
      failure.message.should eq "Validation failed. zone: Unknown zone"

      corrected = location_rules("zone=east&area=south")
      corrected.validate!.should eq({"zone" => "east", "area" => "south"})
      corrected.errors.should be_empty
      failure.errors.should eq [Amber::Validators::Error.new("zone", "west", "Unknown zone")]
    end

    context "at the boundary: both fields accepted" do
      it "returns both values with an empty error list" do
        params = location_rules("zone=east&area=south")
        params.validate!.should eq({"zone" => "east", "area" => "south"})
        params.errors.should be_empty
      end
    end

    context "just past the boundary: one field fails" do
      it "retains only the invalid zone when the area is valid" do
        params = location_rules("zone=west&area=south")
        failure = expect_raises(Amber::Exceptions::Validator::ValidationFailed) { params.validate! }
        failure.status_code.should eq 400
        failure.message.should eq "Validation failed. zone: Unknown zone"
        failure.errors.should eq [Amber::Validators::Error.new("zone", "west", "Unknown zone")]
      end

      it "retains only the invalid area when the zone is valid" do
        params = location_rules("zone=east&area=north")
        failure = expect_raises(Amber::Exceptions::Validator::ValidationFailed) { params.validate! }
        failure.status_code.should eq 400
        failure.message.should eq "Validation failed. area: Unknown area"
        failure.errors.should eq [Amber::Validators::Error.new("area", "north", "Unknown area")]
      end
    end
  end
end
