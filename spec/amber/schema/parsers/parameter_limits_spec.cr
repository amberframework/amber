require "../../../spec_helper"

private MAX_REJECTION_BYTES = 8_u64 * 1024 * 1024

private def parse_nested(query : String, config = Amber::Configuration::ParamsConfig.new) : Hash(String, JSON::Any)
  Amber::Schema::Parser::QueryParser.parse_params_to_nested(HTTP::Params.parse(query), config)
end

private def expect_rejected(query : String, limit_name : String, message : String, config = Amber::Configuration::ParamsConfig.new) : Nil
  allocated = bytes_allocated_by do
    error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, message) do
      parse_nested(query, config)
    end
    error.status_code.should eq 400
    error.limit_name.should eq limit_name
  end
  allocated.should be < MAX_REJECTION_BYTES
end

describe Amber::Schema::Parser::QueryParser do
  describe ".parse_params_to_nested limits" do
    it "keeps ordinary indexed parameters working" do
      result = parse_nested("items[1]=b&items[0]=a")
      result["items"].as_a.map(&.as_s).should eq ["a", "b"]
    end

    it "rejects items[999999999] with a 400 and bounded memory" do
      expect_rejected("items[999999999]=x", "max_array_index", "Request parameter array indices must be whole numbers from 0 to 100 (max_array_index).")
    end

    it "rejects an index that overflows Int64 with a 400" do
      expect_rejected("items[9999999999999999999999]=x", "max_array_index", "Request parameter array indices must be whole numbers from 0 to 100 (max_array_index).")
    end

    it "rejects a negative index with a 400" do
      expect_rejected("items[-1]=x", "max_array_index", "Request parameter array indices must be whole numbers from 0 to 100 (max_array_index).")
    end

    it "rejects a key nested deeper than max_nesting_depth" do
      key = "a" + "[b]" * 40
      expect_rejected("#{key}=x", "max_nesting_depth", "Request parameters exceed the max_nesting_depth limit of 32.")
    end

    it "rejects more parameters than max_params" do
      query = (0..1_000).map { |i| "f#{i}=x" }.join("&")
      expect_rejected(query, "max_params", "Request parameters exceed the max_params limit of 1000.")
    end

    it "bounds total array padding across one request" do
      query = (0..40).map { |i| "list#{i}[32]=x" }.join("&")
      expect_rejected(query, "max_array_padding", "Request parameters exceed the max_array_padding limit of 1000.")
    end
  end

  describe ".parse_request" do
    it "turns a limit violation into a 400 request parse error" do
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}, "items[999999999]=x")

      error = expect_raises(Amber::Schema::RequestParseError, "Request parameter array indices must be whole numbers from 0 to 100 (max_array_index).") do
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
      end
      error.http_status.should eq 400
      error.code.should eq "parameter_limit_exceeded"
    end
  end
end

describe Amber::Schema::Parser::JSONParser do
  describe ".parse_params limits" do
    it "rejects a large bracket index without padding" do
      allocated = bytes_allocated_by do
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /array indices/) do
          Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params.parse("items[999999999][name]=x"))
        end
      end
      allocated.should be < MAX_REJECTION_BYTES
    end

    it "rejects a nested index that overflows Int32" do
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameter array indices must be whole numbers from 0 to 100 (max_array_index).") do
        Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params.parse("user[tags][9999999999]=x"))
      end
    end
  end
end

describe Amber::Schema::Parser::MultipartParser do
  describe ".parse_multipart_request limits" do
    it "rejects an indexed field name above max_array_index" do
      boundary = "AmberLimitBoundary"
      body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"items[999999999]\"\r\n\r\nx\r\n--#{boundary}--\r\n"
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)

      allocated = bytes_allocated_by do
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /array indices/) do
          Amber::Schema::Parser::MultipartParser.parse_multipart_request(request)
        end
      end
      allocated.should be < MAX_REJECTION_BYTES
    end
  end
end

describe "schema parsers sharing one budget per request" do
  it "charges field and file padding against one max_array_padding" do
    boundary = "AmberLimitBoundary"
    body = String.build do |io|
      31.times do |i|
        io << "--#{boundary}\r\nContent-Disposition: form-data; name=\"a#{i}[32]\"\r\n\r\nx\r\n"
        io << "--#{boundary}\r\nContent-Disposition: form-data; name=\"f#{i}[32]\"; filename=\"f.txt\"\r\n\r\nx\r\n"
      end
      io << "--#{boundary}--\r\n"
    end
    request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)
    fields, files = Amber::Router::Parsers::Multipart.parse(request)

    error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_array_padding limit of 1000.") do
      Amber::Schema::Parser::MultipartParser.parse_router_params(fields, files)
    end
    error.limit_name.should eq "max_array_padding"
  end

  it "rejects an indexed upload's key before reading the file" do
    boundary = "IndexedUploadBoundary"
    payload = "f" * (4 * 1024 * 1024)
    body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"files[33]\"; filename=\"a.bin\"\r\n\r\n#{payload}\r\n--#{boundary}--\r\n"
    request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)

    allocated = bytes_allocated_by do
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_array_index_gap/) do
        Amber::Schema::Parser::MultipartParser.parse_multipart_request(request)
      end
    end
    allocated.should be < 1_u64 * 1024 * 1024
  end

  it "holds a skipped conflicting part to its own cap" do
    boundary = "ConflictBoundary"
    config = Amber::Configuration::ParamsConfig.new
    config.max_value_bytes = 64
    config.max_file_bytes = 64_i64
    {
      %(name="a[b]"),
      %(name="a[b]"; filename="big.bin"),
    }.each do |disposition|
      body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\nx\r\n" \
             "--#{boundary}\r\nContent-Disposition: form-data; #{disposition}\r\n\r\n#{"y" * 128}\r\n--#{boundary}--\r\n"
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_(value|file)_bytes/) do
        Amber::Schema::Parser::MultipartParser.parse_multipart_request(request, Amber::Router::Parsers::ParamBudget.new(config))
      end
    end
  end

  it "rejects a cached upload's key before reading its tempfile" do
    boundary = "IndexedUploadBoundary"
    payload = "f" * (4 * 1024 * 1024)
    body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"files[33]\"; filename=\"a.bin\"\r\n\r\n#{payload}\r\n--#{boundary}--\r\n"
    request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)
    files = request.params.files

    allocated = bytes_allocated_by do
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_array_index_gap/) do
        Amber::Schema::Parser::MultipartParser.parse_router_params(request.params.multipart_params, files, request.param_budget)
      end
    end
    allocated.should be < 1_u64 * 1024 * 1024
    request.delete_uploaded_files
  end

  it "bounds uploads the schema multipart parser reads into memory" do
    config = Amber::Configuration::ParamsConfig.new
    config.max_file_bytes = 1_024_i64
    boundary = "AmberLimitBoundary"
    body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"d.txt\"\r\n\r\n#{"x" * 4_096}\r\n--#{boundary}--\r\n"
    request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"}, body)

    expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_file_bytes/) do
      Amber::Schema::Parser::MultipartParser.parse_multipart_request(request, Amber::Router::Parsers::ParamBudget.new(config))
    end
  end
end

describe Amber::Schema::Parser::JSONParser do
  it "builds objects inside indexed arrays" do
    result = Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params.parse("items[1][name]=bob&items[0][name]=alice"))
    result["items"].as_a.map(&.["name"].as_s).should eq ["alice", "bob"]
  end

  it "builds [{\"name\" => \"alice\"}] from items[0][name]=alice" do
    result = Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params.parse("items[0][name]=alice"))
    result["items"].should eq JSON.parse(%([{"name":"alice"}]))
  end

  it "counts and size-checks every element of an array value in parse_multipart" do
    config = Amber::Configuration::ParamsConfig.new
    config.max_params = 1
    params = {"tags[]" => ["x"] * 100} of String => String | Array(String)

    expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_params/) do
      Amber::Schema::Parser::JSONParser.parse_multipart(params, config)
    end

    config = Amber::Configuration::ParamsConfig.new
    config.max_value_bytes = 4
    params = {"tags[]" => ["ok", "too long"]} of String => String | Array(String)
    expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_value_bytes/) do
      Amber::Schema::Parser::JSONParser.parse_multipart(params, config)
    end
  end

  it "checks parse_query_string pair by pair as it decodes" do
    config = Amber::Configuration::ParamsConfig.new
    query = "a=1&" * 2_000_000

    allocated = bytes_allocated_by do
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_params/) do
        Amber::Schema::Parser::QueryParser.parse_query_string(query, config)
      end
    end
    allocated.should be < MAX_REJECTION_BYTES
  end
end

describe "schema body rejections" do
  it "keeps a CBOR decoding rejection for later parses" do
    request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/cbor"}, Bytes[0xFF, 0x00])
    first = expect_raises(Amber::Schema::RequestParseError, "Invalid CBOR: unsupported simple or floating-point value") do
      Amber::Schema::Parser::ParserRegistry.parse_request(request)
    end
    second = expect_raises(Amber::Schema::RequestParseError, "Invalid CBOR: unsupported simple or floating-point value") do
      Amber::Schema::Parser::ParserRegistry.parse_request(request)
    end
    second.should be(first)
  end
end

describe "an application-registered body parser" do
  it "reads the body through a stream capped at max_document_body_bytes" do
    media_type = "application/x-amber-bounded-test"
    Amber::Schema::Parser::ParserRegistry.register_body_parser(media_type) do |body|
      {"body" => JSON::Any.new(body.gets_to_end)}
    end
    begin
      config = Amber::Configuration::ParamsConfig.new
      config.max_document_body_bytes = 16

      within_limit = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => media_type}, "x" * 16)
      within_limit.param_budget = Amber::Router::Parsers::ParamBudget.new(config)
      Amber::Schema::Parser::ParserRegistry.parse_request(within_limit)["body"].as_s.bytesize.should eq 16

      over_limit = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => media_type}, "x" * (16 * 1024 * 1024))
      over_limit.param_budget = Amber::Router::Parsers::ParamBudget.new(config)
      allocated = bytes_allocated_by do
        first = expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_document_body_bytes limit of 16.") do
          Amber::Schema::Parser::ParserRegistry.parse_request(over_limit)
        end
        first.http_status.should eq 400
        first.code.should eq "parameter_limit_exceeded"

        second = expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_document_body_bytes limit of 16.") do
          Amber::Schema::Parser::ParserRegistry.parse_request(over_limit)
        end
        second.should be(first)
      end
      allocated.should be < MAX_REJECTION_BYTES
    ensure
      Amber::Schema::Parser::ParserRegistry.request_body_parsers.delete(media_type)
    end
  end

  it "rejects an over-limit body even when the parser reads only its first byte" do
    media_type = "application/x-amber-prefix-test"
    Amber::Schema::Parser::ParserRegistry.register_body_parser(media_type) do |body|
      {"first" => JSON::Any.new(body.read_byte.to_s)}
    end
    begin
      config = Amber::Configuration::ParamsConfig.new
      config.max_document_body_bytes = 16
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => media_type}, "x" * 17)
      request.param_budget = Amber::Router::Parsers::ParamBudget.new(config)

      error = expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_document_body_bytes limit of 16.") do
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
      end
      error.code.should eq "parameter_limit_exceeded"
    ensure
      Amber::Schema::Parser::ParserRegistry.request_body_parsers.delete(media_type)
    end
  end
end
