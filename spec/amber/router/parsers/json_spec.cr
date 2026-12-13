require "../../../spec_helper"

module Amber::Router::Parsers
  describe JSON do
    describe "self.parse" do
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

# RFC 8259 section 9. The object names fields. Each field can contain
# 512 nested containers, including every array and object in that field.
describe Amber::Router::Parsers::JSON do
  it "reads a simple value and a field at the 512-container boundary" do
    {"1", "[" * 512 + "1" + "]" * 512}.each do |field|
      body = %({"a":#{field}})
      request = HTTP::Request.new("POST", "/", nil, body)
      params = Amber::Router::Parsers::JSON.parse(request)
      params["a"].should eq field
      params["_json"].should eq body
    end
  end

  it "keeps all 512 arrays under the schema field" do
    parser = Amber::Schema::Parser::JSONParser
    parser.parse_request_body(%({"a":1}))["a"].as_i.should eq 1
    body = %({"a":#{"[" * 512}1#{"]" * 512}})
    value = parser.parse_request_body(body)["a"]
    512_u16.times { value = value[0] }
    value.as_i.should eq 1
  end

  it "reports 400 for 513 arrays, truncated JSON and a second document on both paths" do
    too_deep = %({"a":#{"[" * 513}1#{"]" * 513}})
    {too_deep, "{", %({"a":}), "{}{}"}.each do |body|
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, body)
      error = expect_raises(Amber::Exceptions::BadRequest) { request.params["a"]? }
      error.status_code.should eq 400
      error.message.should eq "Invalid JSON request body"
      expect_raises(Amber::Exceptions::BadRequest) { request.params["a"]? }.should be(error)
      invalid = expect_raises(Amber::Schema::RequestParseError) do
        Amber::Schema::Parser::JSONParser.parse_request_body(body)
      end
      invalid.http_status.should eq 400
      invalid.code.should eq "invalid_request_body"
      invalid.message.should eq "Invalid JSON request body"
    end
  end

  it "leaves missing bodies empty and keeps non-object schema roots" do
    Amber::Router::Parsers::JSON.parse(HTTP::Request.new("POST", "/")).should be_empty
    parser = Amber::Schema::Parser::JSONParser
    parser.parse_request_body("").should be_empty
    parser.parse_request_body("[1]")["data"][0].as_i.should eq 1
    parser.parse_request_body("0")["value"].as_i.should eq 0
  end
end

describe Amber::Router::Parsers::JSON do
  describe ".parse" do
    it "preserves the text of a string field" do
      request = HTTP::Request.new("POST", "/", nil, %({"city":"Albany"}))
      Amber::Router::Parsers::JSON.parse(request)["city"].should eq "Albany"
    end

    context "at the boundary: a field deeper than the default JSON builder" do
      it "serializes 100 nested containers" do
        field = "[" * 100 + "0" + "]" * 100
        request = HTTP::Request.new("POST", "/", nil, %({"a":#{field}}))
        Amber::Router::Parsers::JSON.parse(request)["a"].should eq field
      end
    end

    context "just past the boundary: an incomplete field" do
      it "reports malformed input even for a one-byte body" do
        request = HTTP::Request.new("POST", "/", nil, "{")
        expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request body") do
          Amber::Router::Parsers::JSON.parse(request)
        end
      end
    end
  end
end

describe Amber::Router::Parsers::JSON do
  # RFC 8259 sections 2 and 9. All scalar roots preserve their spelling.
  it "keeps the original spelling of short scalar documents in _json only" do
    {"0", "42", %(""), "true", "null"}.each do |body|
      request = HTTP::Request.new("POST", "/", nil, body)
      params = Amber::Router::Parsers::JSON.parse(request)
      params.should eq({"_json" => body})
    end
  end

  context "at the boundary: empty containers" do
    it "keeps the empty params convention" do
      {"{}", "[]", ""}.each do |body|
        request = HTTP::Request.new("POST", "/", nil, body)
        Amber::Router::Parsers::JSON.parse(request).should be_empty
      end
    end
  end

  context "just past the boundary: incomplete short documents" do
    it "answers 400 for malformed one- and two-byte roots" do
      {"[", "0.", "tr", %("a)}.each do |body|
        request = HTTP::Request.new("POST", "/", nil, body)
        error = expect_raises(Amber::Exceptions::BadRequest, "Invalid JSON request body") do
          Amber::Router::Parsers::JSON.parse(request)
        end
        error.status_code.should eq 400
      end
    end
  end

  it "keeps request fields separate from the schema wrapper for non-object roots" do
    body = %({"value":1,"data":[2]})
    request = HTTP::Request.new("POST", "/", nil, body)
    before = GC.stats.total_bytes
    params = Amber::Router::Parsers::JSON.parse(request)
    (GC.stats.total_bytes - before).should be < 262_144_u32
    params.should eq({"_json" => body, "value" => "1", "data" => "[2]"})
    Amber::Schema::Parser::JSONParser.parse_request_body("[]")["data"].as_a.should be_empty
    Amber::Schema::Parser::JSONParser.parse_request_body("null")["value"].raw.should be_nil
  end
end
