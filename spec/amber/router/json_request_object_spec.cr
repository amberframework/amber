require "../../spec_helper"

describe Amber::Router::JSONRequestObject do
  describe ".read" do
    it "exposes unquoted text and compact serialized fields as params" do
      body = %({"a":"text","b":2,"nested":[ true, null ]})
      params = Amber::Router::JSONRequestObject.read(body).to_params
      params.should eq({"_json" => body, "a" => "text", "b" => "2", "nested" => "[true,null]"})
    end

    context "at the boundary: 512 containers" do
      it "counts an array root but excludes the object envelope" do
        field = "[" * 512 + "1" + "]" * 512
        object = %({"a":#{field}})
        Amber::Router::JSONRequestObject.read(object).to_params["a"].should eq field
        Amber::Router::JSONRequestObject.read(field).to_params.should eq({"_json" => field})
        value = Amber::Schema::Parser::JSONParser.parse_request_body(field)["data"]
        512_u16.times { value = value[0] }
        value.as_i.should eq 1
      end
    end

    context "just past the boundary: an array root with 513 levels" do
      it "refuses the extra container on both request paths" do
        body = "[" * 513 + "0" + "]" * 513
        request = HTTP::Request.new("POST", "/", nil, body)
        error = expect_raises(Amber::Exceptions::BadRequest) { Amber::Router::Parsers::JSON.parse(request) }
        error.status_code.should eq 400
        error.message.should eq "Invalid JSON request document."
        invalid = expect_raises(Amber::Schema::RequestParseError) do
          Amber::Schema::Parser::JSONParser.parse_request_body(body)
        end
        invalid.http_status.should eq 400
        invalid.code.should eq "invalid_request_body"
        invalid.message.should eq "Invalid JSON request body"
      end
    end
  end
end

describe Amber::Router::JSONRequestObject do
  describe "#on_unknown_json_attribute" do
    it "reads application keys through the serializable object" do
      params = Amber::Router::JSONRequestObject.read(%({"custom":"text","count":2})).to_params
      params["custom"].should eq "text"
      params["count"].should eq "2"
    end

    context "at the boundary: an object field with 512 containers" do
      it "keeps the field and reads the next key" do
        field = "[" * 512 + "0" + "]" * 512
        params = Amber::Router::JSONRequestObject.read(%({"custom":#{field},"next":true})).to_params
        params["custom"].should eq field
        params["next"].should eq "true"
      end
    end

    context "just past the boundary: the next field has 513 containers" do
      it "refuses the document after reading a valid first field" do
        field = "[" * 513 + "0" + "]" * 513
        request = HTTP::Request.new("POST", "/", nil, %({"first":1,"custom":#{field}}))
        error = expect_raises(Amber::Exceptions::BadRequest) { Amber::Router::Parsers::JSON.parse(request) }
        error.message.should eq "Invalid JSON request document."
        error.status_code.should eq 400
      end
    end
  end
end

describe Amber::Router::JSONRequestObject do
  describe ".pull_parser" do
    it "opens a reader at the first token of the body" do
      Amber::Router::JSONRequestObject.pull_parser(%({"a":1})).kind.begin_object?.should be_true
    end

    context "at the boundary: 512 containers inside an object member" do
      it "reads the whole document" do
        pull = Amber::Router::JSONRequestObject.pull_parser(%({"a":#{"[" * 512}0#{"]" * 512}}))
        pull.skip
        pull.kind.eof?.should be_true
      end
    end

    context "just past the boundary: 513 containers inside an object member" do
      it "raises at the extra container" do
        pull = Amber::Router::JSONRequestObject.pull_parser(%({"a":#{"[" * 513}0#{"]" * 513}}))
        expect_raises(JSON::ParseException, "Nesting of 514 is too deep") { pull.skip }
      end
    end

    context "a plain-value root" do
      it "opens a reader when the value is the whole body" do
        Amber::Router::JSONRequestObject.pull_parser("0").kind.int?.should be_true
      end

      it "raises when a second token follows the value" do
        {"0 1", %("a" 1), "true false", "1.5 2"}.each do |body|
          expect_raises(JSON::ParseException, "Expected the end of the JSON body") do
            Amber::Router::JSONRequestObject.pull_parser(body)
          end
        end
      end
    end
  end
end
