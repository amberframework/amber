require "../../../spec_helper"

module Amber::Router::Parsers
  describe JSON do
    describe ".parse" do
      context "at the boundary: an empty JSON object" do
        it "returns an empty field set" do
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, "{}")
          JSON.parse(request).should be_empty
        end
      end

      context "just past the boundary: an unfinished object" do
        it "reports a lone opening brace as HTTP 400" do
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, "{")
          failure = expect_raises(Amber::Exceptions::BadRequest) { JSON.parse(request) }
          failure.status_code.should eq 400
          failure.message.should eq "Invalid JSON request document."
        end
      end

      it "should allow a nil body" do
        request = HTTP::Request.new("PUT", "/")
        request.body.should be_nil
        params = JSON.parse(request)
        params.keys.empty?.should be_true
      end

      it "should parse a json body" do
        body = {test: "123"}.to_json
        request = HTTP::Request.new("PUT", "/", nil, body)
        params = JSON.parse(request)
        params["test"].should eq "123"
      end

      it "should contain the whole unparsed body" do
        body = {test: "123"}.to_json
        request = HTTP::Request.new("PUT", "/", nil, body)
        params = JSON.parse(request)
        params["_json"].should eq body
      end
    end
  end
end

# RFC 8259 section 9 and #1749. The object envelope names fields. Each field
# can contain 512 nested containers, counting every array and object inside it.
# Nesting depth has no lower bound: a scalar field sits at depth zero.
describe Amber::Router::Parsers::JSON do
  describe ".parse" do
    it "parses the smallest valid document {\"a\":1} on both paths" do
      body = %({"a":1})
      params = Amber::Router::Parsers::JSON.parse(HTTP::Request.new("POST", "/", nil, body))
      params.should eq({"_json" => body, "a" => "1"})
      Amber::Schema::Parser::JSONParser.parse_request_body(body)["a"].as_i.should eq 1

      string_request = HTTP::Request.new("POST", "/", nil, %({"city":"Albany"}))
      Amber::Router::Parsers::JSON.parse(string_request)["city"].should eq "Albany"
    end

    it "keeps the established shapes for absent, scalar, object and array documents" do
      Amber::Router::Parsers::JSON.parse(HTTP::Request.new("POST", "/")).should be_empty
      Amber::Router::Parsers::JSON.parse(HTTP::Request.new("POST", "/", nil, "{}")).should be_empty
      {"0", "[]"}.each do |body|
        Amber::Router::Parsers::JSON.parse(HTTP::Request.new("POST", "/", nil, body)).should eq({"_json" => body})
      end
      parser = Amber::Schema::Parser::JSONParser
      parser.parse_request_body("").should be_empty
      parser.parse_request_body("[1]")["data"][0].as_i.should eq 1
      parser.parse_request_body("0")["value"].as_i.should eq 0
    end

    it "writes number and container fields as JSON::Any writes them and keeps a repeated nested key as sent" do
      body = %({"price":1.50,"hundred":1e2,"zero":-0,"list":[1.50,{"n":1e2}],"text":"\\u0041","nested":{"x":1,"x":2}})
      params = Amber::Router::Parsers::JSON.parse(HTTP::Request.new("POST", "/", nil, body))
      params.should eq({
        "_json"   => body,
        "price"   => "1.5",
        "hundred" => "100.0",
        "zero"    => "0",
        "list"    => %([1.5,{"n":100.0}]),
        "text"    => "A",
        "nested"  => %({"x":1,"x":2}),
      })

      {"123", "[1.50]", %("abc")}.each do |root|
        Amber::Router::Parsers::JSON.parse(HTTP::Request.new("POST", "/", nil, root)).should eq({"_json" => root})
      end
    end

    context "at the boundary: 512 nested arrays inside an object" do
      it "parses the field on both paths" do
        field = "[" * 512 + "1" + "]" * 512
        body = %({"a":#{field}})
        params = Amber::Router::Parsers::JSON.parse(HTTP::Request.new("POST", "/", nil, body))
        params.should eq({"_json" => body, "a" => field})

        value = Amber::Schema::Parser::JSONParser.parse_request_body(body)["a"]
        512_u16.times { value = value[0] }
        value.as_i.should eq 1
      end
    end

    context "just past the boundary: 513 nested arrays inside an object" do
      it "answers HTTP 400 on both paths" do
        body = %({"a":#{"[" * 513}1#{"]" * 513}})
        request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, body)
        error = expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["a"]? }
        error.status_code.should eq 400
        error.message.should eq "Invalid JSON request document."
        expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") { request.params["a"]? }.should be(error)

        invalid = expect_raises(Amber::Schema::RequestParseError, "Invalid JSON request body") do
          Amber::Schema::Parser::JSONParser.parse_request_body(body)
        end
        invalid.http_status.should eq 400
        invalid.code.should eq "invalid_request_body"
        invalid.message.should eq "Invalid JSON request body"
      end
    end

    context "just past the boundary: incomplete input" do
      it "answers HTTP 400 on both paths for a missing value and a second document" do
        missing_value = %({"a":})
        {missing_value, "{}{}"}.each do |body|
          request = HTTP::Request.new("POST", "/", nil, body)
          error = expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request document.") do
            Amber::Router::Parsers::JSON.parse(request)
          end
          error.status_code.should eq 400
          error.message.should eq "Invalid JSON request document."

          invalid = expect_raises(Amber::Schema::RequestParseError, "Invalid JSON request body") do
            Amber::Schema::Parser::JSONParser.parse_request_body(body)
          end
          invalid.http_status.should eq 400
          invalid.code.should eq "invalid_request_body"
          invalid.message.should eq "Invalid JSON request body"
        end
      end
    end
  end
end
