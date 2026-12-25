require "../../../spec_helper"

module Amber::Schema::Parser
  # Test schema for field aliasing
  class TestAliasedSchema < Amber::Schema::Definition
    field :username, String, as: "user_name"
    field :email_address, String, as: "email"
    field :is_active, Bool, as: "status"
    field :user_id, Int32, as: "id"
  end

  describe JSONParser do
    # WHATWG URL §5.1 hands the decoded value to Amber. The JSON reader
    # supplies the depth limit and Amber retains text on a parse error.
    context "at the boundary: embedded JSON depth" do
      it "parses an empty object and 512 arrays and retains the full 513-level string" do
        edge = "[" * 512 + "]" * 512
        outside = "[#{edge}]"
        # The JSON writer has a separate depth limit. Compare the parsed
        # structure itself so this exercises all 512 levels of the reader.
        expected = JSON::Any.new([] of JSON::Any)
        511_u16.times { expected = JSON::Any.new([expected]) }
        body = "empty={}&a=#{edge}&too_deep=#{outside}&broken=[&tail=ok"
        [JSONParser.parse_params(HTTP::Params.parse(body)), QueryParser.parse_query_string(body)].each do |fields|
          fields["empty"].to_json.should eq "{}"
          fields["a"].should eq expected
          fields["too_deep"].should eq JSON::Any.new(outside)
          fields["broken"].should eq JSON::Any.new("[")
          fields["tail"].should eq JSON::Any.new("ok")
        end
      end
    end

    describe ".parse_string" do
      it "parses empty string to empty hash" do
        result = JSONParser.parse_string("")
        result.should eq({} of String => JSON::Any)
      end

      it "parses simple JSON object" do
        json = %({"name": "John", "age": 30})
        result = JSONParser.parse_string(json)

        result["name"].as_s.should eq("John")
        result["age"].as_i.should eq(30)
      end

      it "parses nested JSON objects" do
        json = %({"user": {"name": "John", "address": {"city": "NYC", "zip": "10001"}}})
        result = JSONParser.parse_string(json)

        result["user"].as_h["name"].as_s.should eq("John")
        result["user"].as_h["address"].as_h["city"].as_s.should eq("NYC")
      end

      it "parses JSON arrays" do
        json = %({"tags": ["ruby", "crystal", "amber"]})
        result = JSONParser.parse_string(json)

        tags = result["tags"].as_a
        tags.size.should eq(3)
        tags[0].as_s.should eq("ruby")
      end

      it "wraps root array in data key" do
        json = %([{"id": 1}, {"id": 2}])
        result = JSONParser.parse_string(json)

        result.has_key?("data").should be_true
        result["data"].as_a.size.should eq(2)
      end

      it "wraps primitive value in value key" do
        json = %("hello")
        result = JSONParser.parse_string(json)

        result.has_key?("value").should be_true
        result["value"].as_s.should eq("hello")
      end

      it "raises MalformedBodyError with the reason, the place and the cause for text that is not JSON" do
        {"{invalid json}", "{", " ", "1 2", "{}\0", %({"a":"\0"}), "\0"}.each do |text|
          error = expect_raises(MalformedBodyError, /\AInvalid JSON: .+ at line 1, column \d+/) { JSONParser.parse_string(text) }
          error.cause.should be_a(JSON::ParseException)
        end
      end

      it "runs the examples of the README" do
        readme = File.read(File.join(__DIR__, "../../../../src/amber/schema/parsers/README.md"))
        readme.should contain(<<-CRYSTAL)
          json_string = %({"name": "John", "age": 30})
          data = Amber::Schema::Parser::JSONParser.parse_string(json_string)
          # => {"name" => JSON::Any("John"), "age" => JSON::Any(30)}
          CRYSTAL
        json_string = %({"name": "John", "age": 30})
        data = Amber::Schema::Parser::JSONParser.parse_string(json_string)
        data.inspect.should eq %({"name" => JSON::Any("John"), "age" => JSON::Any(30)})

        readme.should contain("**Invalid JSON**: `parse_string` raises `Amber::Schema::MalformedBodyError` with the line and the column")
        error = expect_raises(MalformedBodyError) { Amber::Schema::Parser::JSONParser.parse_string(json_string.rchop) }
        error.message.should eq "Invalid JSON: Unexpected token: <EOF> at line 1, column 27"
      end

      it "raises MalformedBodyError for text that is not UTF-8" do
        expect_raises(MalformedBodyError, "Invalid JSON: the text is not valid UTF-8") { JSONParser.parse_string(%({"a":"\xE9"})) }
        JSONParser.parse_string(%({"a":"\u00E9"}))["a"].as_s.should eq "\u00E9"
      end

      it "reads 512 containers inside a member and refuses 513, as the request reader does" do
        JSONParser.parse_string(%({"a":#{"[" * 512}#{"]" * 512}})).has_key?("a").should be_true
        expect_raises(MalformedBodyError, "is too deep") { JSONParser.parse_string(%({"a":#{"[" * 513}#{"]" * 513}})) }
      end
    end

    describe ".parse_params" do
      it "retains the submitted price and reference in both direct form helpers" do
        params = HTTP::Params.parse("price=12.30&reference=00123")
        values = {"price" => "12.30", "reference" => "00123"}
        [JSONParser.parse_params(params), JSONParser.parse_multipart(values)].each do |record|
          record["price"].raw.should eq "12.30"
          record["reference"].raw.should eq "00123"
        end
      end

      it "parses simple parameters" do
        params = HTTP::Params.parse("name=John&age=30")
        result = JSONParser.parse_params(params)

        result["name"].as_s.should eq("John")
        result["age"].as_s.should eq("30")
      end

      it "parses array parameters with []" do
        params = HTTP::Params.parse("tags[]=ruby&tags[]=crystal")
        result = JSONParser.parse_params(params)

        result["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      end

      it "parses nested parameters with bracket notation" do
        params = HTTP::Params.parse("user[name]=John&user[age]=30")
        result = JSONParser.parse_params(params)

        result["user"].as_h["name"].as_s.should eq("John")
        result["user"].as_h["age"].as_s.should eq("30")
      end

      it "parses deeply nested parameters" do
        params = HTTP::Params.parse("user[address][city]=NYC&user[address][zip]=10001")
        result = JSONParser.parse_params(params)

        result["user"].as_h["address"].as_h["city"].as_s.should eq("NYC")
        result["user"].as_h["address"].as_h["zip"].as_s.should eq("10001")
      end

      it "parses boolean values" do
        params = HTTP::Params.parse("active=true&admin=false")
        result = JSONParser.parse_params(params)

        result["active"].as_bool.should be_true
        result["admin"].as_bool.should be_false
      end

      it "keeps numbers as text for the declared field" do
        params = HTTP::Params.parse("int=42&float=3.14&negative=-10")
        result = JSONParser.parse_params(params)

        result["int"].as_s.should eq("42")
        result["float"].as_s.should eq("3.14")
        result["negative"].as_s.should eq("-10")
      end

      it "parses null values" do
        params = HTTP::Params.parse("value=null")
        result = JSONParser.parse_params(params)

        result["value"].as_nil.should be_nil
      end

      it "handles empty values as nil" do
        params = HTTP::Params.parse("value=")
        result = JSONParser.parse_params(params)

        result["value"].as_nil.should be_nil
      end

      it "parses nested bracketed arrays without flattening the key" do
        params = HTTP::Params.parse("user[tags][]=ruby&user[tags][]=crystal&items[0][tags][]=alpha&items[0][tags][]=beta")
        result = JSONParser.parse_params(params)

        result.has_key?("user[tags]").should be_false
        result["user"].as_h["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
        result["items"].as_a[0].as_h["tags"].as_a.map(&.as_s).should eq(["alpha", "beta"])
      end

      context "at the boundary: nested bracketed array at max_nesting_depth" do
        it "accepts a key whose trailing array level equals max_nesting_depth" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_nesting_depth = 4
          result = JSONParser.parse_params(HTTP::Params.parse("a[b][c][]=x"), limits)

          result["a"].as_h["b"].as_h["c"].as_a.map(&.as_s).should eq(["x"])
        end
      end

      context "just past the boundary: nested bracketed array past max_nesting_depth" do
        it "raises ParameterLimitExceeded for max_nesting_depth" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_nesting_depth = 4

          error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_nesting_depth limit of 4.") do
            JSONParser.parse_params(HTTP::Params.parse("a[b][c][d][]=x"), limits)
          end
          error.limit_name.should eq("max_nesting_depth")
        end
      end
    end

    describe ".parse_multipart" do
      it "parses string values" do
        params = {"name" => "John", "age" => "30"}
        result = JSONParser.parse_multipart(params)

        result["name"].as_s.should eq("John")
        result["age"].as_s.should eq("30")
      end

      it "parses array values" do
        params = {"tags" => ["ruby", "crystal"]}
        result = JSONParser.parse_multipart(params)

        result["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      end

      it "handles array notation in keys" do
        params = {"tags[]" => ["ruby", "crystal"]}
        result = JSONParser.parse_multipart(params)

        result["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      end

      it "nests bracketed array keys such as user[tags][]" do
        params = {"user[tags][]" => ["ruby", "crystal"]} of String => String | Array(String)
        result = JSONParser.parse_multipart(params)

        result.has_key?("user[tags]").should be_false
        result["user"].as_h["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      end

      it "parses HTTP::FormData::Part uploads and HTTP::Request multipart bodies" do
        boundary = "B1563Part"
        body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"avatar\"; filename=\"pic.png\"\r\nContent-Type: image/png\r\n\r\nhello\r\n--#{boundary}--\r\n"
        part_result = nil
        HTTP::FormData.parse(IO::Memory.new(body), boundary) do |part|
          params = {"avatar" => part} of String => String | Array(String) | HTTP::FormData::Part
          part_result = JSONParser.parse_multipart(params)
        end
        parsed_part = part_result || fail("expected multipart part to be parsed")
        parsed_part["avatar"].as_h["filename"].as_s.should eq("pic.png")
        parsed_part["avatar"].as_h["content_type"].as_s.should eq("image/png")
        parsed_part["avatar"].as_h["size"].as_i64.should eq(5_i64)

        req_body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\n1\r\n" \
                   "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\nruby\r\n" \
                   "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\ncrystal\r\n" \
                   "--#{boundary}--\r\n"
        req = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, req_body)
        req_result = JSONParser.parse_multipart(req)
        req_result["a"].as_s.should eq("1")
        req_result["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      end

      context "at the boundary: empty array value, bracket-only keys, and zero-byte file part" do
        it "stores an empty array, preserves existing values on empty append, keeps bracket-only keys consistent, and reports size 0 for an empty upload part" do
          empty_params = {"user[tags][]" => [] of String} of String => String | Array(String)
          empty_result = JSONParser.parse_multipart(empty_params)
          empty_result["user"].as_h["tags"].as_a.should be_empty

          preserved_scalar = {"user[tags]" => "scalar", "user[tags][]" => [] of String} of String => String | Array(String)
          JSONParser.parse_multipart(preserved_scalar)["user"].as_h["tags"].as_s.should eq("scalar")

          preserved_array = {"user[tags][0]" => "a", "user[tags][]" => [] of String} of String => String | Array(String)
          JSONParser.parse_multipart(preserved_array)["user"].as_h["tags"].as_a.map(&.as_s).should eq(["a"])

          JSONParser.parse_multipart({"[]" => ["a", "b"]} of String => String | Array(String))["[]"].as_a.map(&.as_s).should eq(["a", "b"])
          JSONParser.parse_multipart({"[]" => [] of String} of String => String | Array(String))["[]"].as_a.should be_empty
          JSONParser.parse_multipart({"[][]" => ["a", "b"]} of String => String | Array(String))["[][]"].as_a.map(&.as_s).should eq(["a", "b"])
          JSONParser.parse_multipart({"[][]" => [] of String} of String => String | Array(String))["[][]"].as_a.should be_empty

          boundary = "B1563Zero"
          body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"empty.txt\"\r\n\r\n\r\n--#{boundary}--\r\n"
          zero_result = nil
          HTTP::FormData.parse(IO::Memory.new(body), boundary) do |part|
            params = {"doc" => part} of String => String | Array(String) | HTTP::FormData::Part
            zero_result = JSONParser.parse_multipart(params)
          end
          parsed_zero = zero_result || fail("expected zero-byte part to be parsed")
          parsed_zero["doc"].as_h["size"].as_i64.should eq(0_i64)
          parsed_zero["doc"].as_h["content_type"].as_s.should eq("application/octet-stream")
        end
      end

      context "just past the boundary: file part, array depth, and malformed multipart request" do
        it "raises ParameterLimitExceeded when the part body exceeds max_file_bytes" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_file_bytes = 4_i64
          boundary = "B1563Big"
          body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"big.txt\"\r\n\r\n12345\r\n--#{boundary}--\r\n"

          error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_file_bytes limit of 4.") do
            HTTP::FormData.parse(IO::Memory.new(body), boundary) do |part|
              params = {"doc" => part} of String => String | Array(String) | HTTP::FormData::Part
              JSONParser.parse_multipart(params, limits)
            end
          end
          error.limit_name.should eq("max_file_bytes")
        end

        it "enforces max_nesting_depth for empty append arrays, non-append arrays, and request limits" do
          limits = Amber::Configuration::ParamsConfig.new
          limits.max_nesting_depth = 4

          [
            {"a[b][c][d][]" => [] of String} of String => String | Array(String),
            {"a[b][c][d]" => ["x"]} of String => String | Array(String),
            {"a.b.c.d" => ["x"]} of String => String | Array(String),
          ].each do |params|
            error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_nesting_depth limit of 4.") do
              JSONParser.parse_multipart(params, limits)
            end
            error.limit_name.should eq("max_nesting_depth")
          end

          boundary = "B1563ReqLimit"
          deep_body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"a[b][c][d][]\"\r\n\r\nx\r\n--#{boundary}--\r\n"
          deep_req = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, deep_body)
          req_error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_nesting_depth limit of 4.") do
            JSONParser.parse_multipart(deep_req, limits)
          end
          req_error.limit_name.should eq("max_nesting_depth")

          malformed_req = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, "not valid multipart")
          expect_raises(Amber::Exceptions::BadRequest, /The multipart body is malformed/) do
            JSONParser.parse_multipart(malformed_req)
          end
        end
      end
    end

    describe "dot notation support" do
      it "parses dot notation keys" do
        params = HTTP::Params.parse("user.name=John&user.address.city=NYC")
        result = JSONParser.parse_params(params)

        result["user"].as_h["name"].as_s.should eq("John")
        result["user"].as_h["address"].as_h["city"].as_s.should eq("NYC")
      end
    end

    describe "JSON in query strings" do
      it "parses embedded JSON objects" do
        params = HTTP::Params.parse("data=%7B%22name%22%3A%22John%22%7D") # URL encoded {"name":"John"}
        result = JSONParser.parse_params(params)

        result["data"].as_h["name"].as_s.should eq("John")
      end

      it "parses embedded JSON arrays" do
        params = HTTP::Params.parse("data=%5B1%2C2%2C3%5D") # URL encoded [1,2,3]
        result = JSONParser.parse_params(params)

        result["data"].as_a.map(&.as_i).should eq([1, 2, 3])
      end
    end

    describe "field aliasing" do
      it "extracts fields with aliasing when schema provided" do
        json_string = <<-JSON
        {
          "user_name": "alice123",
          "email": "alice@example.com",
          "status": true,
          "id": 456,
          "extra_field": "should_be_ignored"
        }
        JSON

        schema = TestAliasedSchema.new({} of String => JSON::Any)
        parsed_data = JSONParser.parse_string(json_string)
        result = JSONParser.extract_fields(JSON::Any.new(parsed_data), schema)

        # Fields should be mapped from their 'as' names to schema field names
        result["username"].as_s.should eq("alice123")
        result["email_address"].as_s.should eq("alice@example.com")
        result["is_active"].as_bool.should be_true
        result["user_id"].as_i.should eq(456)

        # Extra field should also be included for flexibility
        result["extra_field"].as_s.should eq("should_be_ignored")
      end
    end

    describe "error handling" do
      it "provides detailed error for JSON parse failures" do
        json = %({
          "name": "John",
          "age": 30,
          "invalid": true,
        })

        expect_raises(MalformedBodyError, "Invalid JSON: Unexpected token: } at line 5, column 9") do
          JSONParser.parse_string(json)
        end
      end

      it "handles array index notation" do
        # Test basic indexed arrays
        params = HTTP::Params.parse("items[0]=first&items[1]=second&items[2]=third")
        result = JSONParser.parse_params(params)

        result["items"].as_a.map(&.as_s).should eq(["first", "second", "third"])

        # Test sparse arrays with gaps
        params_sparse = HTTP::Params.parse("values[0]=a&values[2]=c&values[5]=f")
        result_sparse = JSONParser.parse_params(params_sparse)

        values_array = result_sparse["values"].as_a
        values_array.size.should eq(6)
        values_array[0].as_s.should eq("a")
        values_array[1].as_nil.should be_nil
        values_array[2].as_s.should eq("c")
        values_array[3].as_nil.should be_nil
        values_array[4].as_nil.should be_nil
        values_array[5].as_s.should eq("f")

        # Test mixed indexed and non-indexed in nested structures
        params_mixed = HTTP::Params.parse("user[tags][0]=admin&user[tags][1]=user&user[name]=John")
        result_mixed = JSONParser.parse_params(params_mixed)

        user = result_mixed["user"].as_h
        user["name"].as_s.should eq("John")
        user["tags"].as_a.map(&.as_s).should eq(["admin", "user"])
      end
    end

    describe "type coercion" do
      it "retains the exact submitted numeric notation" do
        params = HTTP::Params.parse("int=42&float=3.14&sci=1.23e-4")
        result = JSONParser.parse_params(params)

        result["int"].as_s.should eq("42")
        result["float"].as_s.should eq("3.14")
        result["sci"].as_s.should eq("1.23e-4")
      end

      it "handles various boolean representations" do
        params = HTTP::Params.parse("t1=true&t2=True&t3=TRUE&f1=false&f2=False&f3=FALSE")
        result = JSONParser.parse_params(params)

        result["t1"].as_bool.should be_true
        result["t2"].as_bool.should be_true
        result["t3"].as_bool.should be_true
        result["f1"].as_bool.should be_false
        result["f2"].as_bool.should be_false
        result["f3"].as_bool.should be_false
      end
    end
  end
end

describe Amber::Schema::Parser::JSONParser do
  describe ".parse_request_body" do
    it "wraps scalar roots as values" do
      Amber::Schema::Parser::JSONParser.parse_request_body("1")["value"].as_i.should eq 1
    end

    context "at the boundary: an object with no fields" do
      it "accepts the empty document object" do
        Amber::Schema::Parser::JSONParser.parse_request_body("{}").should be_empty
      end
    end

    context "just past the boundary: trailing data" do
      it "reports a request error instead of returning partial fields" do
        expect_raises(Amber::Schema::RequestParseError, "Invalid JSON request body") do
          Amber::Schema::Parser::JSONParser.parse_request_body("{}{}")
        end
      end

      it "refuses a second token after a plain-value root with HTTP 400 invalid_request_body" do
        {"0 1", %("a" 1), "true false", "1 [", "1.5 2"}.each do |body|
          error = expect_raises(Amber::Schema::RequestParseError, "Invalid JSON request body") do
            Amber::Schema::Parser::JSONParser.parse_request_body(body)
          end
          error.http_status.should eq 400
          error.code.should eq "invalid_request_body"
        end
      end
    end
  end
end
