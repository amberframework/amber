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
