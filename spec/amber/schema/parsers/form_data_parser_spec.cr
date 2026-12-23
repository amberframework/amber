require "../../../spec_helper"

private class SubmittedAmountSchema < Amber::Schema::Definition
  field :price, String, required: true
  field :reference, String
  field :change, Int32
  field :large_change, Int64
  field :ratio, Float64
  field :small_ratio, Float32
  field :prices, Array(String)
  field :list_of_entries, Array(JSON::Any)
  field :amounts, Array(Int64)
  field :issued, Time
  field :enabled, Bool
end

describe Amber::Schema::Parser::QueryParser do
  describe ".parse_value" do
    it "leaves numeric text intact until a field requests a number" do
      data = Amber::Schema::Parser::QueryParser.parse_query_string("price=12.30&reference=12345678901234567890.12&change=-5&ratio=3.140")
      schema = SubmittedAmountSchema.new(data)
      schema.validate.success?.should be_true
      schema.price.should eq "12.30"
      schema.reference.should eq "12345678901234567890.12"
      schema.change.should eq -5
      schema.ratio.should eq 3.14
    end

    it "converts integral decimal and exponent text only for declared integer fields" do
      ["42.0", "4.2e1", "420e-1", "0042.0000", "42e0"].each do |value|
        data = Amber::Schema::Parser::QueryParser.parse_query_string("price=#{value}&change=#{value}&large_change=#{value}")
        schema = SubmittedAmountSchema.new(data)
        schema.validate.success?.should be_true
        schema.price.should eq value
        schema.change.should eq 42
        schema.large_change.should eq 42_i64
      end
    end

    it "keeps scalar and bracketed prices exact through array conversion" do
      ["prices", "prices[]"].each do |key|
        data = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&#{key}=12.30")
        schema = SubmittedAmountSchema.new(data)
        schema.validate.success?.should be_true
        schema.prices.should eq ["12.30"]
      end
    end

    it "refuses fractional tails for singleton and bracketed integer arrays" do
      {"amounts" => "String", "amounts[]" => "Array"}.each do |key, actual|
        data = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&#{key}=42.00000000000000001")
        result = SubmittedAmountSchema.new(data).validate
        result.success?.should be_false
        result.errors.first.should be_a(Amber::Schema::TypeMismatchError)
        result.errors.first.message.should eq "Field 'amounts' must be of type Array(Int64), got #{actual}"
      end
    end

    it "distinguishes quoted commas from list separators for a singleton price" do
      {"%22alpha%22"             => ["alpha"],
       "%22alpha%2Cbeta%22"      => ["alpha,beta"],
       "alpha%2Cbeta"            => ["alpha", "beta"],
       "%5B%22a%22%2C%22b%22%5D" => ["a", "b"]}.each do |encoded, expected|
        submitted = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&prices=#{encoded}")
        schema = SubmittedAmountSchema.new(submitted)
        schema.validate.success?.should be_true
        schema.prices.should eq expected
      end
    end

    it "retains a quoted singleton and mixed elements for generic array fields" do
      {"%22alpha%2Cbeta%22"       => [JSON::Any.new("alpha,beta")],
       "%5B1%2C%22b%22%2Cnull%5D" => [JSON::Any.new(1_i64), JSON::Any.new("b"), JSON::Any.new(nil)]}.each do |encoded, expected|
        submitted = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&list_of_entries=#{encoded}")
        schema = SubmittedAmountSchema.new(submitted)
        schema.validate.success?.should be_true
        schema.list_of_entries.should eq expected
      end
    end

    it "preserves numeric text in generic singleton and bracketed arrays" do
      {"12.30" => "12.30", "%2B0.00" => "+0.00", "12345678901234567890.12" => "12345678901234567890.12"}.each do |encoded, expected|
        ["list_of_entries", "list_of_entries[]"].each do |key|
          submitted = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&#{key}=#{encoded}")
          schema = SubmittedAmountSchema.new(submitted)
          schema.validate.success?.should be_true
          schema.list_of_entries.should eq [JSON::Any.new(expected)]
        end
      end
    end

    it "refuses malformed JSON in a generic array field" do
      submitted = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&list_of_entries=%22unfinished")
      result = SubmittedAmountSchema.new(submitted).validate
      result.success?.should be_false
      result.errors.first.should be_a(Amber::Schema::TypeMismatchError)
      result.errors.first.message.should eq "Field 'list_of_entries' must be of type Array(JSON::Any), got String"
    end

    it "preserves outer spaces on text and accepts them around an integral decimal" do
      submitted = Amber::Schema::Parser::QueryParser.parse_query_string("price=%2042.0%20&change=%2042.0%20&large_change=%2042.0%20")
      schema = SubmittedAmountSchema.new(submitted)
      schema.validate.success?.should be_true
      schema.price.should eq " 42.0 "
      schema.change.should eq 42
      schema.large_change.should eq 42_i64
    end

    it "accepts outer whitespace around signed decimal Booleans" do
      submitted = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&enabled=%20%2B1.0%20")
      schema = SubmittedAmountSchema.new(submitted)
      schema.validate.success?.should be_true
      schema.enabled.should be_true
    end

    it "accepts outer whitespace around Unix seconds" do
      submitted = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&issued=%201703502600%20")
      schema = SubmittedAmountSchema.new(submitted)
      schema.validate.success?.should be_true
      schema.issued.should eq Time.unix(1_703_502_600_i64)
    end

    it "keeps interior spaces and fractional tails invalid after trimming" do
      [{"change", "Int32", "4%202.0"}, {"enabled", "Bool", "1.%200"}, {"issued", "Time", "170350%202600"},
       {"change", "Int32", "%2042.00000000000000001%20"}, {"enabled", "Bool", "%201.00000000000000001%20"}].each do |key, type, encoded|
        submitted = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&#{key}=#{encoded}")
        result = SubmittedAmountSchema.new(submitted).validate
        result.success?.should be_false
        result.errors.first.should be_a(Amber::Schema::TypeMismatchError)
        result.errors.first.message.should eq "Field '#{key}' must be of type #{type}, got String"
      end
    end

    it "preserves Unix seconds and decimal Boolean representations for typed forms" do
      {"1.0" => true, "0.0" => false}.each do |value, expected|
        headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}
        request = HTTP::Request.new("POST", "/", headers, "price=1&issued=1703502600&enabled=#{value}")
        schema = SubmittedAmountSchema.new(Amber::Schema::Parser::ParserRegistry.parse_request(request))
        schema.validate.success?.should be_true
        schema.issued.should eq Time.unix(1_703_502_600_i64)
        schema.enabled.should eq expected
      end
    end

    it "retains whitespace and repeated spellings in submission order" do
      ["prices", "prices[]"].each do |key|
        {"12.30%20" => "12.30 ", "42e" => "42e", "42e%2B" => "42e+"}.each do |encoded, expected|
          submitted_fields = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&#{key}=#{encoded}")
          schema = SubmittedAmountSchema.new(submitted_fields)
          schema.validate.success?.should be_true
          schema.prices.should eq [expected]
        end
      end
      submitted_fields = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&prices[]=12.30&prices[]=001.00&prices[]=%2B0.00")
      schema = SubmittedAmountSchema.new(submitted_fields)
      schema.validate.success?.should be_true
      schema.prices.should eq ["12.30", "001.00", "+0.00"]
    end

    it "converts one integral amount in either array spelling" do
      ["amounts=7", "amounts[]=7"].each do |query|
        submitted_fields = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&#{query}")
        schema = SubmittedAmountSchema.new(submitted_fields)
        schema.validate.success?.should be_true
        schema.amounts.should eq [7_i64]
      end
    end

    it "converts repeated integral amounts in submission order" do
      submitted_fields = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&amounts[]=1&amounts[]=42.0&amounts[]=-3")
      schema = SubmittedAmountSchema.new(submitted_fields)
      schema.validate.success?.should be_true
      schema.amounts.should eq [1_i64, 42_i64, -3_i64]
    end

    it "rejects fractional tails and incomplete exponents in either array spelling" do
      {"amounts=42.00000000000000001%20" => "String", "amounts[]=42.00000000000000001%20" => "Array",
       "amounts=42e" => "String", "amounts[]=42e" => "Array",
       "amounts=42e%2B" => "String", "amounts[]=42e%2B" => "Array",
       "amounts[]=1&amounts[]=42.00000000000000001&amounts[]=2" => "Array"}.each do |query, actual|
        submitted_fields = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&#{query}")
        result = SubmittedAmountSchema.new(submitted_fields).validate
        result.success?.should be_false
        result.errors.first.should be_a(Amber::Schema::TypeMismatchError)
        result.errors.first.message.should eq "Field 'amounts' must be of type Array(Int64), got #{actual}"
      end
    end

    it "accepts encoded signs for decimal Booleans and Unix seconds" do
      {"%2B1.0" => true, "%2B0.0" => false}.each do |encoded, expected|
        submitted_fields = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&issued=%2B1703502600&enabled=#{encoded}")
        schema = SubmittedAmountSchema.new(submitted_fields)
        schema.validate.success?.should be_true
        schema.enabled.should eq expected
        schema.issued.should eq Time.unix(1_703_502_600_i64)
      end
    end

    it "accepts the first and last Unix seconds and decimal shifts zero and eighteen" do
      [{-62_135_596_800_i64, "1e0", 1_i64}, {253_402_300_799_i64, "1e18", 1_000_000_000_000_000_000_i64}].each do |second, value, expected|
        submitted_fields = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&issued=#{second}&large_change=#{value}")
        schema = SubmittedAmountSchema.new(submitted_fields)
        schema.validate.success?.should be_true
        schema.issued.should eq Time.unix(second)
        schema.large_change.should eq expected
      end
    end

    it "reports adjacent Boolean, integer and Unix-second conversion failures" do
      [{"enabled", "Bool", ["-1.0", "2.0", "1.00000000000000001", "0.1"]},
       {"issued", "Time", ["-62135596801", "253402300800"]},
       {"large_change", "Int64", ["1e19"]}].each do |key, type, list_of_inputs|
        list_of_inputs.each do |text|
          submitted_fields = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&#{key}=#{text}")
          result = SubmittedAmountSchema.new(submitted_fields).validate
          result.success?.should be_false
          result.errors.first.should be_a(Amber::Schema::TypeMismatchError)
          result.errors.first.message.should eq "Field '#{key}' must be of type #{type}, got String"
        end
      end
    end

    context "at the boundary: signed exponents and finite Float32" do
      it "accepts both Int32 exponent endpoints and an encoded positive sign" do
        {"0e2147483647" => 0, "0e-2147483648" => 0, "42e%2B0" => 42}.each do |text, expected|
          data = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&change=#{text}")
          schema = SubmittedAmountSchema.new(data)
          schema.validate.success?.should be_true
          schema.change.should eq expected
        end
      end

      it "keeps both Float32 endpoints finite" do
        {"3.4028234663852886e38" => Float32::MAX, "-3.4028234663852886e38" => -Float32::MAX}.each do |text, expected|
          data = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&small_ratio=#{text}")
          schema = SubmittedAmountSchema.new(data)
          schema.validate.success?.should be_true
          schema.small_ratio.should eq expected
        end
      end
    end

    context "just past the boundary: malformed exponents and Float32 overflow" do
      it "refuses exponent whitespace, missing digits and each adjacent overflow" do
        ["42e%200", "42e%090", "42e0%20", "42e", "42e%2B", "0e2147483648", "0e-2147483649"].each do |text|
          data = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&change=#{text}")
          result = SubmittedAmountSchema.new(data).validate
          result.success?.should be_false
          result.errors.first.should be_a(Amber::Schema::TypeMismatchError)
          result.errors.first.message.should eq "Field 'change' must be of type Int32, got String"
        end
      end

      it "reports the exact Float32 mismatch for either overflow" do
        ["3.402824e38", "-3.402824e38"].each do |text|
          data = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&small_ratio=#{text}")
          result = SubmittedAmountSchema.new(data).validate
          result.success?.should be_false
          result.errors.first.should be_a(Amber::Schema::TypeMismatchError)
          result.errors.first.message.should eq "Field 'small_ratio' must be of type Float32, got String"
        end
      end
    end

    context "at the boundary: signed integer limits and finite Float64" do
      it "preserves both endpoints, written plain or with a zero fraction, without rounding through floating point" do
        [{Int32::MIN, Int64::MIN, "-1.7976931348623157e308", -Float64::MAX},
         {Int32::MAX, Int64::MAX, "1.7976931348623157e308", Float64::MAX}].each do |small, large, ratio, expected|
          {"", ".0"}.each do |fraction|
            data = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&change=#{small}#{fraction}&large_change=#{large}#{fraction}&ratio=#{ratio}")
            schema = SubmittedAmountSchema.new(data)
            schema.validate.success?.should be_true
            schema.change.should eq small
            schema.large_change.should eq large
            schema.ratio.should eq expected
          end
        end
      end
    end

    context "just past the boundary: fractions and numeric overflow" do
      it "reports the declared field type for each invalid input" do
        [
          {"change", "Int32", ["-2147483649", "2147483648", "42.01", "1e-1", "42e", "1e2147483648"]},
          {"large_change", "Int64", ["-9223372036854775809.0", "9223372036854775808.0", "9007199254740993.1", "1e19"]},
          {"ratio", "Float64", ["1.7976931348623159e308", "-1.7976931348623159e308"]},
        ].each do |field, type, inputs|
          inputs.each do |value|
            data = Amber::Schema::Parser::QueryParser.parse_query_string("price=1&#{field}=#{value}")
            result = SubmittedAmountSchema.new(data).validate
            result.success?.should be_false
            result.errors.first.should be_a(Amber::Schema::TypeMismatchError)
            result.errors.first.message.should eq "Field '#{field}' must be of type #{type}, got String"
          end
        end
      end
    end

    it "preserves leading zeroes and a URL-encoded plus sign in a form" do
      headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}
      request = HTTP::Request.new("POST", "/", headers, "price=%2B0.00&reference=00123")
      schema = SubmittedAmountSchema.new(Amber::Schema::Parser::ParserRegistry.parse_request(request))
      schema.validate.success?.should be_true
      schema.price.should eq "+0.00"
      schema.reference.should eq "00123"
    end

    it "preserves decimal places in a multipart text part (RFC 7578 section 4.2)" do
      body = "--price-part\r\nContent-Disposition: form-data; name=\"price\"\r\n\r\n12.30\r\n--price-part--\r\n"
      headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=price-part"}
      request = HTTP::Request.new("POST", "/", headers, body)
      schema = SubmittedAmountSchema.new(Amber::Schema::Parser::ParserRegistry.parse_request(request))
      schema.validate.success?.should be_true
      schema.price.should eq "12.30"
    end

    context "at the boundary: a one-digit value and a full five-byte budget" do
      it "preserves the exact input at both ends, parsed directly and from a request" do
        limits = Amber::Configuration::ParamsConfig.new
        limits.max_value_bytes = 5
        Amber::Schema::Parser::QueryParser.parse_query_string("price=0", limits)["price"].as_s.should eq "0"
        Amber::Schema::Parser::QueryParser.parse_query_string("price=12.30", limits)["price"].as_s.should eq "12.30"
        headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}
        request = HTTP::Request.new("POST", "/", headers, "price=12.30")
        request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
        Amber::Schema::Parser::ParserRegistry.parse_request(request)["price"].as_s.should eq "12.30"
      end
    end

    context "just past the boundary: missing or excessive price" do
      it "reports a missing required string" do
        result = SubmittedAmountSchema.new(Amber::Schema::Parser::QueryParser.parse_query_string("")).validate
        result.success?.should be_false
        result.errors.first.should be_a(Amber::Schema::RequiredFieldError)
        result.errors.first.message.should eq "Field 'price' is required"
      end

      it "raises the exact HTTP 400 parameter error for six bytes" do
        limits = Amber::Configuration::ParamsConfig.new
        limits.max_value_bytes = 5
        failure = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
          Amber::Schema::Parser::QueryParser.parse_query_string("price=12.300", limits)
        end
        failure.status_code.should eq 400
        failure.message.should eq "Request parameters exceed the max_value_bytes limit of 5."
      end

      it "refuses six bytes with the schema's HTTP 400 when the form arrives as a request" do
        limits = Amber::Configuration::ParamsConfig.new
        limits.max_value_bytes = 5
        headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}
        request = HTTP::Request.new("POST", "/", headers, "price=12.300")
        request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
        failure = expect_raises(Amber::Schema::RequestParseError) do
          Amber::Schema::Parser::ParserRegistry.parse_request(request)
        end
        failure.http_status.should eq 400
        failure.code.should eq "parameter_limit_exceeded"
        failure.message.should eq "Request parameters exceed the max_value_bytes limit of 5."
      end
    end
  end

  describe "enhanced form parsing" do
    it "handles application/x-www-form-urlencoded content via ParserRegistry" do
      body = "name=John&age=30&tags[]=ruby&tags[]=crystal&user[profile][city]=NYC"
      request = HTTP::Request.new("POST", "/test")
      request.headers["Content-Type"] = "application/x-www-form-urlencoded"
      request.body = IO::Memory.new(body)

      result = Amber::Schema::Parser::ParserRegistry.parse_request(request)

      result["name"].as_s.should eq "John"
      result["age"].as_s.should eq "30"
      result["tags"].as_a.size.should eq 2
      result["tags"].as_a[0].as_s.should eq "ruby"
      result["tags"].as_a[1].as_s.should eq "crystal"
      result["user"].as_h["profile"].as_h["city"].as_s.should eq "NYC"
    end

    it "handles empty form data" do
      request = HTTP::Request.new("POST", "/test")
      request.headers["Content-Type"] = "application/x-www-form-urlencoded"
      request.body = IO::Memory.new("")

      result = Amber::Schema::Parser::ParserRegistry.parse_request(request)
      result.should be_empty
    end

    it "handles missing content type" do
      request = HTTP::Request.new("POST", "/test")
      request.body = IO::Memory.new("name=test")

      # This should fall back to query parameters (empty in this case)
      result = Amber::Schema::Parser::ParserRegistry.parse_request(request)
      result.should be_empty
    end

    it "handles unknown content type" do
      request = HTTP::Request.new("POST", "/test")
      request.headers["Content-Type"] = "text/plain"
      request.body = IO::Memory.new("some text")

      result = Amber::Schema::Parser::ParserRegistry.parse_request(request)
      result.should be_empty
    end
  end

  describe ".parse_params_to_nested" do
    it "parses simple key-value pairs" do
      params = HTTP::Params.parse("name=John&age=30&active=true")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result["name"].as_s.should eq "John"
      result["age"].as_s.should eq "30"
      result["active"].as_bool.should be_true
    end

    it "parses array notation with indices" do
      params = HTTP::Params.parse("items[0]=first&items[1]=second&items[2]=third")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result["items"].as_a.size.should eq 3
      result["items"].as_a[0].as_s.should eq "first"
      result["items"].as_a[1].as_s.should eq "second"
      result["items"].as_a[2].as_s.should eq "third"
    end

    it "parses simple array notation" do
      params = HTTP::Params.parse("tags[]=ruby&tags[]=crystal&tags[]=amber")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result["tags"].as_a.size.should eq 3
      result["tags"].as_a[0].as_s.should eq "ruby"
      result["tags"].as_a[1].as_s.should eq "crystal"
      result["tags"].as_a[2].as_s.should eq "amber"
    end

    it "parses nested object notation" do
      params = HTTP::Params.parse("user[name]=John&user[profile][age]=30&user[profile][city]=NYC")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result["user"].as_h["name"].as_s.should eq "John"
      result["user"].as_h["profile"].as_h["age"].as_s.should eq "30"
      result["user"].as_h["profile"].as_h["city"].as_s.should eq "NYC"
    end

    it "parses dot notation" do
      params = HTTP::Params.parse("user.name=John&user.profile.age=30")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result["user"].as_h["name"].as_s.should eq "John"
      result["user"].as_h["profile"].as_h["age"].as_s.should eq "30"
    end

    it "handles mixed notation" do
      params = HTTP::Params.parse("user[name]=John&tags[]=ruby&settings.theme=dark&count=5")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result["user"].as_h["name"].as_s.should eq "John"
      result["tags"].as_a[0].as_s.should eq "ruby"
      result["settings"].as_h["theme"].as_s.should eq "dark"
      result["count"].as_s.should eq "5"
    end

    it "handles URL encoding" do
      params = HTTP::Params.parse("message=Hello%20World&email=test%40example.com")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result["message"].as_s.should eq "Hello World"
      result["email"].as_s.should eq "test@example.com"
    end

    it "parses boolean values" do
      params = HTTP::Params.parse("active=true&disabled=false&enabled=1&hidden=0")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result["active"].as_bool.should be_true
      result["disabled"].as_bool.should be_false
      result["enabled"].as_s.should eq "1"
      result["hidden"].as_s.should eq "0"
    end

    it "keeps numeric fields as text for the schema" do
      params = HTTP::Params.parse("int_val=42&float_val=3.14&negative=-5")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result["int_val"].as_s.should eq "42"
      result["float_val"].as_s.should eq "3.14"
      result["negative"].as_s.should eq "-5"

      typed = SubmittedAmountSchema.new(Amber::Schema::Parser::QueryParser.parse_query_string("price=42&change=-5&ratio=3.14"))
      typed.validate.success?.should be_true
      typed.price.should eq "42"
      typed.change.should eq -5
      typed.ratio.should eq 3.14
    end

    it "handles empty values" do
      params = HTTP::Params.parse("empty=&blank=&name=John")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result["empty"].as_s.should eq ""
      result["blank"].as_s.should eq ""
      result["name"].as_s.should eq "John"
    end

    it "handles sparse arrays" do
      params = HTTP::Params.parse("items[0]=first&items[2]=third&items[5]=sixth")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result["items"].as_a.size.should eq 6
      result["items"].as_a[0].as_s.should eq "first"
      result["items"].as_a[1].raw.should be_nil
      result["items"].as_a[2].as_s.should eq "third"
      result["items"].as_a[3].raw.should be_nil
      result["items"].as_a[4].raw.should be_nil
      result["items"].as_a[5].as_s.should eq "sixth"
    end

    it "parses nested bracketed arrays, objects inside indexed arrays, and nested array appends" do
      params = HTTP::Params.parse("user[tags][]=ruby&user[tags][]=crystal&items[0][name]=alice&items[0][tags][]=one&items[0][tags][]=two&matrix[0][]=x&matrix[0][]=y")
      result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

      result.has_key?("user[tags]").should be_false
      result["user"].as_h["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      items = result["items"].as_a
      items.size.should eq(1)
      items[0].as_h["name"].as_s.should eq("alice")
      items[0].as_h["tags"].as_a.map(&.as_s).should eq(["one", "two"])
      result["matrix"].as_a[0].as_a.map(&.as_s).should eq(["x", "y"])
    end

    context "at the boundary: nested array append right at max_nesting_depth" do
      it "accepts a key whose trailing array level equals max_nesting_depth" do
        limits = Amber::Configuration::ParamsConfig.new
        limits.max_nesting_depth = 4
        params = HTTP::Params.parse("a[b][c][]=x&a[b][c][]=y")
        result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params, limits)

        result["a"].as_h["b"].as_h["c"].as_a.map(&.as_s).should eq(["x", "y"])
      end

      it "keeps dot-containing keys with edge brackets intact instead of misclassifying dot segments as indices" do
        params = HTTP::Params.parse("user.tags[]=a&user.tags[]=b&user.0.tags[]=c&user.-1.tags[]=d&user.0.b[=e")
        result = Amber::Schema::Parser::QueryParser.parse_params_to_nested(params)

        result["user.tags"].as_a.map(&.as_s).should eq(["a", "b"])
        result["user.0.tags"].as_a.map(&.as_s).should eq(["c"])
        result["user.-1.tags"].as_a.map(&.as_s).should eq(["d"])
        result["user.0.b["].as_s.should eq("e")
        result.has_key?("user").should be_false
      end
    end

    context "just past the boundary: nested array append one level deeper than max_nesting_depth" do
      it "raises ParameterLimitExceeded for max_nesting_depth" do
        limits = Amber::Configuration::ParamsConfig.new
        limits.max_nesting_depth = 4
        params = HTTP::Params.parse("a[b][c][d][]=x")

        error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_nesting_depth limit of 4.") do
          Amber::Schema::Parser::QueryParser.parse_params_to_nested(params, limits)
        end
        error.limit_name.should eq("max_nesting_depth")
      end
    end
  end

  describe ".parse_admitted_params" do
    it "nests bracketed arrays and indexed object arrays using a shared budget" do
      budget = Amber::Router::Parsers::ParamBudget.new
      params = HTTP::Params.parse("user[tags][]=ruby&user[tags][]=crystal&items[0][name]=alice")
      result = Amber::Schema::Parser::QueryParser.parse_admitted_params(params, budget)

      result["user"].as_h["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      result["items"].as_a[0].as_h["name"].as_s.should eq("alice")
    end

    context "at the boundary: indexed array followed by nested array append" do
      it "populates nested arrays inside indexed array elements" do
        budget = Amber::Router::Parsers::ParamBudget.new
        params = HTTP::Params.parse("items[0][tags][]=a&items[0][tags][]=b")
        result = Amber::Schema::Parser::QueryParser.parse_admitted_params(params, budget)

        result["items"].as_a[0].as_h["tags"].as_a.map(&.as_s).should eq(["a", "b"])
      end
    end

    context "just past the boundary: type conflict between scalar and nested array" do
      it "skips conflicting array keys without crashing" do
        budget = Amber::Router::Parsers::ParamBudget.new
        params = HTTP::Params.parse("user[tags]=scalar&user[tags][]=conflict")
        result = Amber::Schema::Parser::QueryParser.parse_admitted_params(params, budget)

        result["user"].as_h["tags"].as_s.should eq("scalar")
        result.has_key?("user[tags]").should be_false
      end
    end
  end

  describe ".set_nested_value" do
    it "appends into nested bracketed arrays via block form" do
      result = {} of String => JSON::Any
      budget = Amber::Router::Parsers::ParamBudget.new
      Amber::Schema::Parser::QueryParser.set_nested_value(result, "user[tags][]", budget) { JSON::Any.new("ruby") }.should be_true
      Amber::Schema::Parser::QueryParser.set_nested_value(result, "user[tags][]", budget) { JSON::Any.new("crystal") }.should be_true

      result["user"].as_h["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
    end

    context "at the boundary: nested indexed array with sparse padding" do
      it "replaces nil padding with an object when a nested key arrives" do
        result = {} of String => JSON::Any
        budget = Amber::Router::Parsers::ParamBudget.new
        Amber::Schema::Parser::QueryParser.set_nested_value(result, "items[1][name]", budget) { JSON::Any.new("bob") }.should be_true
        Amber::Schema::Parser::QueryParser.set_nested_value(result, "items[0][name]", budget) { JSON::Any.new("alice") }.should be_true

        result["items"].as_a.map(&.as_h["name"].as_s).should eq(["alice", "bob"])
      end
    end

    context "just past the boundary: conflicting scalar blocks nested array yield" do
      it "returns false without running the block" do
        result = {} of String => JSON::Any
        budget = Amber::Router::Parsers::ParamBudget.new
        Amber::Schema::Parser::QueryParser.set_nested_value(result, "items[0]", budget) { JSON::Any.new("scalar") }.should be_true
        ran = false
        Amber::Schema::Parser::QueryParser.set_nested_value(result, "items[0][name]", budget) do
          ran = true
          JSON::Any.new("ignored")
        end.should be_false
        ran.should be_false
      end
    end
  end

  describe ".set_nested_array" do
    it "appends arrays into nested bracketed keys and sets non-append nested array values" do
      result = {} of String => JSON::Any
      budget = Amber::Router::Parsers::ParamBudget.new

      Amber::Schema::Parser::QueryParser.set_nested_array(result, "user[tags][]", budget) do
        [JSON::Any.new("ruby"), JSON::Any.new("crystal")]
      end.should be_true
      Amber::Schema::Parser::QueryParser.set_nested_array(result, "items[0][labels]", budget) do
        [JSON::Any.new("v2")]
      end.should be_true

      result["user"].as_h["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      result["items"].as_a[0].as_h["labels"].as_a.map(&.as_s).should eq(["v2"])
    end

    context "at the boundary: empty append preserves an existing array and skips a scalar conflict" do
      it "preserves existing elements, refuses to clobber a scalar, and accepts depth at the limit" do
        limits = Amber::Configuration::ParamsConfig.new
        limits.max_nesting_depth = 4
        budget = Amber::Router::Parsers::ParamBudget.new(limits)
        result = {} of String => JSON::Any

        Amber::Schema::Parser::QueryParser.set_nested_value(result, "user[tags][0]", budget) { JSON::Any.new("a") }.should be_true
        Amber::Schema::Parser::QueryParser.set_nested_array(result, "user[tags][]", budget) { [] of JSON::Any }.should be_true
        result["user"].as_h["tags"].as_a.map(&.as_s).should eq(["a"])

        Amber::Schema::Parser::QueryParser.set_nested_value(result, "user[note]", budget) { JSON::Any.new("scalar") }.should be_true
        ran = false
        Amber::Schema::Parser::QueryParser.set_nested_array(result, "user[note][]", budget) do
          ran = true
          [] of JSON::Any
        end.should be_false
        ran.should be_false
        result["user"].as_h["note"].as_s.should eq("scalar")

        Amber::Schema::Parser::QueryParser.set_nested_array(result, "a[b][c]", budget) { [JSON::Any.new("ok")] }.should be_true
        result["a"].as_h["b"].as_h["c"].as_a.map(&.as_s).should eq(["ok"])
      end
    end

    context "just past the boundary: nested array container exceeds max_nesting_depth" do
      it "raises ParameterLimitExceeded without running the block for both append and plain array keys" do
        limits = Amber::Configuration::ParamsConfig.new
        limits.max_nesting_depth = 4

        ["a[b][c][d][]", "a[b][c][d]", "a.b.c.d"].each do |key|
          budget = Amber::Router::Parsers::ParamBudget.new(limits)
          result = {} of String => JSON::Any
          ran = false
          error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_nesting_depth limit of 4.") do
            Amber::Schema::Parser::QueryParser.set_nested_array(result, key, budget) do
              ran = true
              [] of JSON::Any
            end
          end
          error.limit_name.should eq("max_nesting_depth")
          ran.should be_false
        end
      end
    end
  end
end

describe Amber::Schema::Parser::ParserRegistry do
  describe ".parse_request" do
    it "parses nested URL-encoded form arrays and repeated multipart array fields" do
      form_req = HTTP::Request.new(
        "POST",
        "/",
        HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"},
        "user[tags][]=ruby&user[tags][]=crystal&items[0][name]=alice"
      )
      form_parsed = Amber::Schema::Parser::ParserRegistry.parse_request(form_req)
      form_parsed["user"].as_h["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      form_parsed["items"].as_a[0].as_h["name"].as_s.should eq("alice")

      boundary = "B1563"
      mp_body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\nruby\r\n" \
                "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\ncrystal\r\n" \
                "--#{boundary}\r\nContent-Disposition: form-data; name=\"user[tags][]\"\r\n\r\nweb\r\n" \
                "--#{boundary}\r\nContent-Disposition: form-data; name=\"user[tags][]\"\r\n\r\napi\r\n" \
                "--#{boundary}\r\nContent-Disposition: form-data; name=\"items[0][name]\"\r\n\r\nalice\r\n" \
                "--#{boundary}--\r\n"
      mp_req = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, mp_body)
      mp_parsed = Amber::Schema::Parser::ParserRegistry.parse_request(mp_req)
      mp_parsed["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      mp_parsed["user"].as_h["tags"].as_a.map(&.as_s).should eq(["web", "api"])
      mp_parsed["items"].as_a[0].as_h["name"].as_s.should eq("alice")
    end

    context "at the boundary: multipart repeated fields after routing or CSRF already read request.params" do
      it "preserves all repeated array values from the cached multipart parse" do
        boundary = "B1563Cached"
        mp_body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"_csrf\"\r\n\r\ntok\r\n" \
                  "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\nruby\r\n" \
                  "--#{boundary}\r\nContent-Disposition: form-data; name=\"tags[]\"\r\n\r\ncrystal\r\n" \
                  "--#{boundary}--\r\n"
        mp_req = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, mp_body)
        mp_req.params["_csrf"].should eq("tok")

        parsed = Amber::Schema::Parser::ParserRegistry.parse_request(mp_req)
        parsed["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      end
    end

    context "just past the boundary: multipart nested array key exceeding max_nesting_depth" do
      it "raises RequestParseError with parameter_limit_exceeded" do
        boundary = "B1563Deep"
        limits = Amber::Configuration::ParamsConfig.new
        limits.max_nesting_depth = 4
        mp_body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"a[b][c][d][]\"\r\n\r\nx\r\n--#{boundary}--\r\n"
        mp_req = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, mp_body)
        mp_req.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)

        error = expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_nesting_depth limit of 4.") do
          Amber::Schema::Parser::ParserRegistry.parse_request(mp_req)
        end
        error.http_status.should eq(400)
        error.code.should eq("parameter_limit_exceeded")
      end
    end
  end
end

describe Amber::Schema::Parser::MultipartParser do
  describe ".parse_router_params" do
    it "preserves repeated array fields passed via HTTP::Params" do
      entries = HTTP::Params.new
      entries.add("tags[]", "ruby")
      entries.add("tags[]", "crystal")
      entries.add("user[tags][]", "web")
      entries.add("user[tags][]", "api")

      parsed = Amber::Schema::Parser::MultipartParser.parse_router_params(entries, Amber::Router::Types::Files.new)
      parsed["tags"].as_a.map(&.as_s).should eq(["ruby", "crystal"])
      parsed["user"].as_h["tags"].as_a.map(&.as_s).should eq(["web", "api"])
    end

    context "at the boundary: single-value Types::Params hash still works" do
      it "parses a Types::Params hash without losing backwards compatibility" do
        fields = {"user[name]" => "alice", "tags[]" => "ruby"} of String => String
        parsed = Amber::Schema::Parser::MultipartParser.parse_router_params(fields, Amber::Router::Types::Files.new)
        parsed["user"].as_h["name"].as_s.should eq("alice")
        parsed["tags"].as_a.map(&.as_s).should eq(["ruby"])
      end
    end

    context "just past the boundary: nested array parameter exceeding max_nesting_depth" do
      it "raises ParameterLimitExceeded for max_nesting_depth" do
        limits = Amber::Configuration::ParamsConfig.new
        limits.max_nesting_depth = 4
        entries = HTTP::Params.new
        entries.add("a[b][c][d][]", "x")

        error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_nesting_depth limit of 4.") do
          Amber::Schema::Parser::MultipartParser.parse_router_params(entries, Amber::Router::Types::Files.new, limits)
        end
        error.limit_name.should eq("max_nesting_depth")
      end
    end
  end
end

describe Amber::Schema::Parser::FileUploadValidator do
  describe ".validate_file" do
    it "validates file size constraints" do
      file_data = JSON::Any.new({
        "filename"     => JSON::Any.new("test.jpg"),
        "content_type" => JSON::Any.new("image/jpeg"),
        "size"         => JSON::Any.new(1000_i64),
        "content"      => JSON::Any.new("fake content"),
        "headers"      => JSON::Any.new({} of String => JSON::Any),
      } of String => JSON::Any)

      options = {
        "max_size" => JSON::Any.new(500_i64),
      } of String => JSON::Any

      errors = Amber::Schema::Parser::FileUploadValidator.validate_file("avatar", file_data, options)
      errors.size.should eq 1
      errors[0].field.should eq "avatar"
      errors[0].code.should eq "file_too_large"
    end

    it "validates content type restrictions" do
      file_data = JSON::Any.new({
        "filename"     => JSON::Any.new("test.txt"),
        "content_type" => JSON::Any.new("text/plain"),
        "size"         => JSON::Any.new(100_i64),
        "content"      => JSON::Any.new("fake content"),
        "headers"      => JSON::Any.new({} of String => JSON::Any),
      } of String => JSON::Any)

      options = {
        "allowed_types" => JSON::Any.new([
          JSON::Any.new("image/jpeg"),
          JSON::Any.new("image/png"),
        ] of JSON::Any),
      } of String => JSON::Any

      errors = Amber::Schema::Parser::FileUploadValidator.validate_file("avatar", file_data, options)
      errors.size.should eq 1
      errors[0].field.should eq "avatar"
      errors[0].code.should eq "invalid_content_type"
    end

    it "validates file extensions" do
      file_data = JSON::Any.new({
        "filename"     => JSON::Any.new("test.exe"),
        "content_type" => JSON::Any.new("application/octet-stream"),
        "size"         => JSON::Any.new(100_i64),
        "content"      => JSON::Any.new("fake content"),
        "headers"      => JSON::Any.new({} of String => JSON::Any),
      } of String => JSON::Any)

      options = {
        "allowed_extensions" => JSON::Any.new([
          JSON::Any.new(".jpg"),
          JSON::Any.new(".png"),
          JSON::Any.new(".gif"),
        ] of JSON::Any),
      } of String => JSON::Any

      errors = Amber::Schema::Parser::FileUploadValidator.validate_file("document", file_data, options)
      errors.size.should eq 1
      errors[0].field.should eq "document"
      errors[0].code.should eq "invalid_file_extension"
    end

    it "validates filename patterns" do
      file_data = JSON::Any.new({
        "filename"     => JSON::Any.new("invalid@file&name.jpg"),
        "content_type" => JSON::Any.new("image/jpeg"),
        "size"         => JSON::Any.new(100_i64),
        "content"      => JSON::Any.new("fake content"),
        "headers"      => JSON::Any.new({} of String => JSON::Any),
      } of String => JSON::Any)

      options = {
        "filename_pattern" => JSON::Any.new("^[a-zA-Z0-9._-]+$"),
      } of String => JSON::Any

      errors = Amber::Schema::Parser::FileUploadValidator.validate_file("avatar", file_data, options)
      errors.size.should eq 1
      errors[0].field.should eq "avatar"
      errors[0].code.should eq "invalid_filename_pattern"
    end

    it "accepts valid files" do
      file_data = JSON::Any.new({
        "filename"     => JSON::Any.new("profile.jpg"),
        "content_type" => JSON::Any.new("image/jpeg"),
        "size"         => JSON::Any.new(500_i64),
        "content"      => JSON::Any.new("fake content"),
        "headers"      => JSON::Any.new({} of String => JSON::Any),
      } of String => JSON::Any)

      options = {
        "max_size"           => JSON::Any.new(1000_i64),
        "allowed_types"      => JSON::Any.new([JSON::Any.new("image/jpeg")] of JSON::Any),
        "allowed_extensions" => JSON::Any.new([JSON::Any.new(".jpg")] of JSON::Any),
        "filename_pattern"   => JSON::Any.new("^[a-zA-Z0-9._-]+$"),
      } of String => JSON::Any

      errors = Amber::Schema::Parser::FileUploadValidator.validate_file("avatar", file_data, options)
      errors.size.should eq 0
    end

    it "rejects non-file data" do
      file_data = JSON::Any.new({
        "not_a_file" => JSON::Any.new("value"),
      } of String => JSON::Any)

      options = {} of String => JSON::Any

      errors = Amber::Schema::Parser::FileUploadValidator.validate_file("avatar", file_data, options)
      errors.size.should eq 1
      errors[0].field.should eq "avatar"
      errors[0].code.should eq "not_a_file"
    end
  end
end
