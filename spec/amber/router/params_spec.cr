require "../../spec_helper"
require "uuid/json"

# The shape the `#json` examples parse a parameter into.
private struct ParamsSpecAddress
  include JSON::Serializable

  getter city : String
  getter floor : UInt8
end

# A shape with the two standard conversions that can refuse a JSON string.
private struct ParamsSpecVisit
  include JSON::Serializable

  getter at : Time
  getter id : UUID
end

# The params of a GET request whose query string carries *query*.
private def params_spec_query_params(query : String) : Amber::Router::Params
  HTTP::Request.new("GET", "/?#{query}").params
end

private def params_spec_address_query(json : String) : String
  URI::Params.encode({"address" => json})
end

module Amber::Router
  describe Params do
    params = multipart_form_post

    describe "#[]" do
      it "return query string param" do
        params["test"].should eq "test"
      end

      it "returns form data params" do
        params["title"].should eq "title field"
        params["_csrf"].should eq "PcCFp4oKJ1g-hZ-P7-phg0alC51pz7Pl12r0ZOncgxI"
      end

      it "raises error for non existent param" do
        expect_raises Amber::Exceptions::Validator::InvalidParam, "The invalid param was not found, make sure is typed correctly." do
          params["invalid"]
        end
      end

      it "parses int value" do
        params["status"].to_i32.should eq 1234
        params["status"].to_i32?.should eq 1234
      end
    end

    describe "#json" do
      it "parses a well-formed parameter into the named type" do
        address = params_spec_query_params(params_spec_address_query(%({"city":"New York","floor":3}))).json("address", ParamsSpecAddress)
        address.city.should eq "New York"
        address.floor.should eq 3_u8
      end

      it "reads the parameter named by a Symbol" do
        params_spec_query_params(params_spec_address_query(%({"city":"Concord","floor":0}))).json(:address, ParamsSpecAddress).city.should eq "Concord"
      end

      context "at the boundary: the largest and smallest floor the type holds" do
        it "accepts 255 and 0" do
          params_spec_query_params(params_spec_address_query(%({"city":"Concord","floor":255}))).json("address", ParamsSpecAddress).floor.should eq 255_u8
          params_spec_query_params(params_spec_address_query(%({"city":"Concord","floor":0}))).json("address", ParamsSpecAddress).floor.should eq 0_u8
        end
      end

      context "just past the boundary: a value that does not fit the type" do
        {
          "a floor one past the largest, 256"  => %({"city":"Concord","floor":256}),
          "a floor one below the smallest, -1" => %({"city":"Concord","floor":-1}),
          "a missing required field"           => %({"city":"Concord"}),
          "a wrong-typed field"                => %({"city":1,"floor":3}),
          "an empty object"                    => %({}),
          "text that is not JSON"              => %({"city":),
        }.each do |description, json|
          it "refuses #{description} with a 400 BadRequest" do
            params = params_spec_query_params(params_spec_address_query(json))
            error = expect_raises(Amber::Exceptions::BadRequest, %(Parameter "address" is not JSON of the expected shape)) do
              params.json("address", ParamsSpecAddress)
            end
            error.status_code.should eq 400
          end
        end
      end

      context "at the boundary: a Time and a UUID that convert" do
        it "accepts the last day of February and a 36-character UUID" do
          visit = params_spec_query_params(URI::Params.encode({"visit" => %({"at":"2026-02-28T00:00:00Z","id":"00000000-0000-0000-0000-000000000001"})})).json("visit", ParamsSpecVisit)
          visit.at.should eq Time.utc(2026, 2, 28)
          visit.id.should eq UUID.new("00000000-0000-0000-0000-000000000001")
        end
      end

      context "just past the boundary: a value that is not one JSON document of the type" do
        {
          "an impossible calendar day"        => %({"at":"2026-02-29T00:00:00Z","id":"00000000-0000-0000-0000-000000000001"}),
          "a time that does not parse"        => %({"at":"nope","id":"00000000-0000-0000-0000-000000000001"}),
          "a 35-character UUID"               => %({"at":"2026-02-28T00:00:00Z","id":"00000000-0000-0000-0000-00000000001"}),
          "a second document after the first" => %({"at":"2026-02-28T00:00:00Z","id":"00000000-0000-0000-0000-000000000001"}, {}),
        }.each do |description, json|
          it "refuses #{description} with a 400 BadRequest" do
            params = params_spec_query_params(URI::Params.encode({"visit" => json}))
            error = expect_raises(Amber::Exceptions::BadRequest, %(Parameter "visit" is not JSON of the expected shape)) do
              params.json("visit", ParamsSpecVisit)
            end
            error.status_code.should eq 400
          end
        end
      end

      context "at the boundary: a NamedTuple with every key" do
        it "accepts a value that names each key" do
          params_spec_query_params(params_spec_address_query(%({"city":"Concord","floor":2}))).json("address", NamedTuple(city: String, floor: UInt8)).should eq({city: "Concord", floor: 2_u8})
          params_spec_query_params(params_spec_address_query(%({"city":"x"}))).json("address", NamedTuple(city: String)).should eq({city: "x"})
        end
      end

      context "just past the boundary: a NamedTuple missing a key" do
        {"one key missing" => %({"city":"Concord"}), "every key missing" => %({})}.each do |description, json|
          it "refuses #{description} with a 400 BadRequest" do
            params = params_spec_query_params(params_spec_address_query(json))
            error = expect_raises(Amber::Exceptions::BadRequest, %(Parameter "address" is not JSON of the expected shape)) do
              params.json("address", NamedTuple(city: String, floor: UInt8))
            end
            error.status_code.should eq 400
          end
        end

        it "refuses {} for NamedTuple(city: String) with a 400 BadRequest" do
          params = params_spec_query_params(params_spec_address_query(%({})))
          error = expect_raises(Amber::Exceptions::BadRequest, %(Parameter "address" is not JSON of the expected shape)) do
            params.json("address", NamedTuple(city: String))
          end
          error.status_code.should eq 400
        end
      end

      context "just past the boundary: no value" do
        {"an empty value" => "address=", "a missing parameter" => "other=1"}.each do |description, query|
          it "refuses #{description} with a 400 BadRequest" do
            params = params_spec_query_params(query)
            error = expect_raises(Amber::Exceptions::BadRequest, %(Parameter "address" has no JSON value)) do
              params.json("address", ParamsSpecAddress)
            end
            error.status_code.should eq 400
          end
        end
      end
    end

    describe ".parse_json_value" do
      it "parses the text of a parameter into the named type" do
        Params.parse_json_value("address", %({"city":"Keene","floor":2}), ParamsSpecAddress).city.should eq "Keene"
      end

      context "at the boundary: the shortest JSON text the type accepts" do
        it "parses a one-character number into UInt8" do
          Params.parse_json_value("floor", "0", UInt8).should eq 0_u8
        end
      end

      context "just past the boundary: no text, or text one step outside the type" do
        it "refuses nil and an empty value, naming the parameter" do
          [nil, ""].each do |value|
            expect_raises(Amber::Exceptions::BadRequest, %(Parameter "floor" has no JSON value)) do
              Params.parse_json_value(:floor, value, UInt8)
            end
          end
        end

        it "refuses a second value after the first and a string that is not UTF-8" do
          expect_raises(Amber::Exceptions::BadRequest, %(Parameter "floor" is not JSON of the expected shape)) do
            Params.parse_json_value("floor", "1, 2", UInt8)
          end
          invalid_utf8 = String.new(Bytes[0x22, 0xFF, 0x22])
          expect_raises(Amber::Exceptions::BadRequest, %(Parameter "city" is not JSON of the expected shape)) do
            Params.parse_json_value("city", invalid_utf8, String)
          end
        end

        it "refuses 256 and -1 for a UInt8" do
          {"256", "-1"}.each do |value|
            expect_raises(Amber::Exceptions::BadRequest, %(Parameter "floor" is not JSON of the expected shape)) do
              Params.parse_json_value("floor", value, UInt8)
            end
          end
        end
      end
    end

    describe "the multipart views after a caller changes one (#2015)" do
      it "keeps #[] and #fetch_all on the sent value when #multipart_params is changed" do
        params = multipart_form_post
        params.multipart_params["title"] = "changed"
        params.multipart_params["title"].should eq "title field"
        params["title"].should eq "title field"
        params.fetch_all("title").should eq ["title field"]
      end

      it "keeps #[] and #fetch_all on the sent value when #multipart_form_params is changed" do
        params = multipart_form_post
        params.multipart_form_params.add("title", "added")
        params.multipart_form_params["title"] = "replaced"
        params.multipart_form_params.fetch_all("title").should eq ["title field"]
        params["title"].should eq "title field"
        params.fetch_all("title").should eq ["title field"]
      end

      it "keeps a field the caller deleted from a copy" do
        params = multipart_form_post
        params.multipart_params.delete("title")
        params.multipart_form_params.delete("title")
        params["title"].should eq "title field"
        params.fetch_all("title").should eq ["title field"]
      end
    end

    describe "#fetch_all for a route parameter (#2160)" do
      context "at the boundary: the route alone sends the key" do
        it "answers the route parameter as one value" do
          Amber::Server.router.draw :web do
            get "/params-spec-items/:id", HelloController, :show
          end
          route_params = HTTP::Request.new("GET", "/params-spec-items/7").params
          route_params["id"].should eq "7"
          route_params.fetch_all("id").should eq ["7"]
        end
      end

      context "just past the boundary: the query also sends the route's key" do
        it "answers the route parameter alone, like #[], and no query value" do
          Amber::Server.router.draw :web do
            get "/params-spec-items/:id", HelloController, :show
          end
          route_params = HTTP::Request.new("GET", "/params-spec-items/7?id=9&id=10").params
          route_params["id"].should eq "7"
          route_params.fetch_all("id").should eq ["7"]
          route_params.fetch_all("id").should_not contain "9"
        end
      end

      context "when the route does not name the key" do
        it "keeps every query value, and answers [] for a key nobody sent" do
          Amber::Server.router.draw :web do
            get "/params-spec-items/:id", HelloController, :show
          end
          route_params = HTTP::Request.new("GET", "/params-spec-items/7?tag=a&tag=b").params
          route_params.fetch_all("tag").should eq ["a", "b"]
          route_params.fetch_all("missing").should eq [] of String
        end
      end
    end

    describe "#form_params after a caller changes it (#2161)" do
      it "returns the fields the client sent" do
        url_encoded_form_post.form_params["test_form"].should eq "test1"
      end

      context "at the boundary: an unchanged copy" do
        it "holds every value the client sent" do
          url_encoded_form_post.form_params.fetch_all("test_form").should eq ["test1", "test2"]
        end
      end

      context "just past the boundary: one write into the copy" do
        it "keeps #[] and #fetch_all on the sent values" do
          form_post_params = url_encoded_form_post
          form_post_params.form_params["test_form"] = "changed"
          form_post_params.form_params.fetch_all("test_form").should eq ["test1", "test2"]
          form_post_params["test_form"].should eq "test1"
          form_post_params.fetch_all("test_form").should eq ["test1", "test2"]
        end

        it "keeps a field the caller added to or deleted from a copy out of the sent values" do
          form_post_params = url_encoded_form_post
          form_post_params.form_params.add("added", "x")
          form_post_params.form_params.delete("test_form")
          form_post_params["added"]?.should be_nil
          form_post_params.fetch_all("added").should be_empty
          form_post_params.fetch_all("test_form").should eq ["test1", "test2"]
        end

        it "keeps the action's params on the sent value when a middleware changes request.form_params?" do
          headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}
          request = HTTP::Request.new("POST", "/", headers, "title=sent")
          form = request.form_params?.should be_a(HTTP::Params)
          form["title"] = "changed"
          request.params["title"].should eq "sent"
          cached = request.form_params?.should be_a(HTTP::Params)
          cached["title"].should eq "changed"
        end
      end
    end

    describe "#[]?" do
      it "returns nil for non-existent key" do
        params["invalid"]?.should be_nil
      end

      it "returns value for key" do
        params["test"]?.should eq "test"
      end
    end

    describe "#fetch_all" do
      fetch_all_params = url_encoded_form_post

      it "returns an array of params" do
        fetch_all_params.fetch_all("test").should eq %w(test test2)
      end

      it "works for form params" do
        fetch_all_params.fetch_all("test_form").should eq %w(test1 test2)
      end

      it "prefers query params" do
        fetch_all_params.fetch_all("test_both").should eq %w(query query1)
      end
    end

    describe "#files" do
      it "returns parsed multipart files" do
        params.files["picture"].filename.should eq "index.html"
      end
    end

    describe "#[]?" do
      it "returns nil for non-existent key" do
        params["invalid"]?.should be_nil
      end

      it "retuns value for existing key" do
        params["test"]?.should eq "test"
      end
    end

    describe "#override_method?" do
      it "returns override method value" do
        params.override_method?(HTTP::Request::METHOD).should eq "put"
      end

      it "returns nil for nonexistent override method" do
        params.override_method?("non-existent").should be_nil
      end
    end

    describe "#to_h" do
      it "returns a hash with all params" do
        params = multipart_form_post
        params.to_h.keys.should eq %w(test _method status _csrf title content)
        params.to_h["test"].should eq "test"
      end

      it "returns the first value for key" do
        url_encoded_form_post.to_h["cat"].should eq "1"
      end
    end
  end
end
