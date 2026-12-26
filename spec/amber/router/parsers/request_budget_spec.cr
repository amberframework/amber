require "../../../spec_helper"
require "file_utils"

private MAX_REJECTION_BYTES = 8_u64 * 1024 * 1024

private def limits_with(&) : Amber::Configuration::ParamsConfig
  config = Amber::Configuration::ParamsConfig.new
  yield config
  config
end

private def multipart_body(boundary : String, list_of_parts : Array(Tuple(String, String?, String)), epilogue : String = "") : String
  String.build do |io|
    list_of_parts.each do |name, filename, content|
      io << "--" << boundary << "\r\n"
      io << %(Content-Disposition: form-data; name="#{name}")
      io << %(; filename="#{filename}") if filename
      io << "\r\n\r\n" << content << "\r\n"
    end
    io << "--" << boundary << "--\r\n" << epilogue
  end
end

private def multipart_post(body : String, boundary : String = "AmberBudgetBoundary") : HTTP::Request
  # Content-Length is set as a client sets it, so every Crystal version
  # builds the same request (it decides whether Amber copies the body).
  headers = HTTP::Headers{
    "Content-Type"   => "multipart/form-data; boundary=#{boundary}",
    "Content-Length" => body.bytesize.to_s,
  }
  HTTP::Request.new("POST", "/", headers, body)
end

# Parses *body* as a multipart request with the default limits, and deletes
# the body copy Amber makes for restoring `request.body`, which these specs
# do not read.
private def parse_multipart(body : String, boundary : String = "AmberBudgetBoundary") : Tuple(Amber::Router::Types::Params, Amber::Router::Types::Files)
  budget = Amber::Router::Parsers::ParamBudget.new(Amber::Configuration::ParamsConfig.new)
  fields, files, body_copy = Amber::Router::Parsers::Multipart.parse(multipart_post(body, boundary), budget)
  Amber::Router::File.discard(body_copy) if body_copy
  {fields, files}
end

# Reads *first*, then makes *directory* read-only, then reads *rest*.
private class LockingIO < IO
  @locked = false

  def initialize(@first : IO, @rest : IO, @directory : String)
  end

  def read(slice : Bytes) : Int32
    count = @first.read(slice)
    return count if count > 0

    unless @locked
      ::File.chmod(@directory, 0o500)
      @locked = true
    end
    @rest.read(slice)
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("read only")
  end
end

private class RequestBudgetSchema < Amber::Schema::Definition
  field :title, String
end

private def upload_tempfile_count : Int32
  Dir.children(Amber::Router::File.upload_directory).count(&.starts_with?("amber-upload"))
end

module Amber::Router::Parsers
  describe "HTTP::Request#query_params" do
    it "rejects an oversized query on every access, including after a caught error" do
      query = Array.new(1_001, "a=1").join("&")
      request = HTTP::Request.new("GET", "/?#{query}")

      2.times do
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_params/) do
          request.query_params
        end
      end
    end

    it "bounds the schema query path that reads query_params directly" do
      query = Array.new(1_001, "a=1").join("&")
      # A media type registered to the query parser reads `query_params`.
      Amber::Schema::Parser::ParserRegistry.register("application/x-amber-query-test", "query")
      request = HTTP::Request.new("GET", "/?#{query}", HTTP::Headers{"Content-Type" => "application/x-amber-query-test"})

      error = expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_params limit of 1000.") do
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
      end
      error.code.should eq "parameter_limit_exceeded"
    end

    it "parses an ordinary query once" do
      request = HTTP::Request.new("GET", "/?a=1&b=2")
      request.query_params["b"].should eq "2"
      request.query_params["a"].should eq "1"
      request.param_budget.param_count.should eq 2
    end
  end

  describe "one budget per request" do
    it "counts query pairs and form fields together" do
      request = HTTP::Request.new("POST", "/?q1=1&q2=2", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}, "a=1&b=2")
      request.param_budget = ParamBudget.new(limits_with(&.max_params = 3))

      request.query_params.size.should eq 2
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_params/) do
        request.params.form_params
      end
    end

    it "charges router-cached fields once during schema conversion" do
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}, "a=1&b=2")
      request.param_budget = ParamBudget.new(limits_with(&.max_params = 2))

      request.params.form_params.size.should eq 2
      result = Amber::Schema::Parser::ParserRegistry.parse_request(request)
      result.keys.should eq ["a", "b"]
    end

    it "shares array padding between routing and schema conversion" do
      fields = Array.new(31) { |i| "a#{i}[32]=x" }.join("&")
      request = HTTP::Request.new("POST", "/?#{Array.new(2) { |i| "q#{i}[32]=x" }.join("&")}", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}, fields)

      request.params.form_params
      Amber::Schema::Parser::ParserRegistry.parse_request(request)
      request.param_budget.padding_used.should eq 31 * 32
    end
  end

  describe "URL-encoded reads" do
    it "never reads past the remaining body allowance" do
      config = limits_with(&.max_form_body_bytes = 10)
      body = "a=" + "x" * 2_097_152

      allocated = bytes_allocated_by do
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_form_body_bytes/) do
          ParamBudget.new(config).parse_form(IO::Memory.new(body))
        end
      end
      allocated.should be < 1_048_576_u64
    end

    it "rejects an oversized encoded key before decoding it" do
      config = limits_with(&.max_key_bytes = 16)
      body = "#{"%41" * 100}=x"

      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_key_bytes/) do
        ParamBudget.new(config).parse_form(IO::Memory.new(body))
      end
    end

    # Was compared with `HTTP::Params.parse`, which also splits on `;`; the
    # WHATWG urlencoded parser (section 5.1) splits on `&` only.
    it "decodes like the WHATWG urlencoded parser: & separates, ; stays, + is a space" do
      params = ParamBudget.new(Amber::Configuration::ParamsConfig.new).parse_form(IO::Memory.new("a=1+2;b=%41&flag&&c="))
      params.to_a.should eq [{"a", "1 2;b=A"}, {"flag", ""}, {"c", ""}]
    end
  end

  describe "key depth" do
    it "rejects a deep key without splitting it" do
      config = limits_with(&.max_key_bytes = 1_048_576)
      key = "a" + "[b]" * 100_000
      params = {key => "x"}

      allocated = bytes_allocated_by do
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_nesting_depth/) do
          Amber::Schema::Parser::QueryParser.parse_params_to_nested(params, config)
        end
      end
      allocated.should be < 1_048_576_u64
    end
  end

  describe Multipart do
    it "rejects an oversized part header while reading it" do
      config = limits_with(&.max_part_header_bytes = 1_024)
      body = multipart_body("AmberBudgetBoundary", [{"a" * 10_000_000, nil, "x"}])
      request = multipart_post(body)

      allocated = bytes_allocated_by do
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_part_header_bytes/) do
          Multipart.parse(request, ParamBudget.new(config))
        end
      end
      allocated.should be < 1_048_576_u64
    end

    it "counts an epilogue after the closing boundary toward the body cap" do
      config = limits_with(&.max_multipart_body_bytes = 1_024_i64)
      body = multipart_body("AmberBudgetBoundary", [{"note", nil, "x"}], epilogue: "y" * 4_096)

      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_multipart_body_bytes/) do
        Multipart.parse(multipart_post(body), ParamBudget.new(config))
      end
    end

    it "removes earlier upload tempfiles when a later part is rejected" do
      config = limits_with(&.max_params = 1)
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "x"}, {"note", nil, "y"}])
      before = upload_tempfile_count

      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_params/) do
        Multipart.parse(multipart_post(body), ParamBudget.new(config))
      end
      upload_tempfile_count.should eq before
    end

    it "parses an ordinary multipart body with a file and a field" do
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "file body"}, {"note", nil, "hello"}])
      fields, files = parse_multipart(body)

      fields["note"].should eq "hello"
      ::File.read(files["doc"].path).should eq "file body"
      files["doc"].delete_tempfile
    end

    it "keeps both uploads until cleanup and the last one in the single-file view" do
      body = multipart_body("AmberBudgetBoundary", [{"doc", "first.txt", "first"}, {"doc", "second.txt", "second"}])
      before = upload_tempfile_count
      request = multipart_post(body)
      files = request.params.files
      begin
        files.size.should eq 1
        ::File.read(files["doc"].path).should eq "second"
        files.get_all("doc").map { |file| ::File.read(file.path) }.should eq ["first", "second"]
        files.get_all("missing").should be_empty
        upload_tempfile_count.should eq before + 2
      ensure
        request.params.delete_uploaded_files
      end
      files.get_all("doc").should be_empty
      upload_tempfile_count.should eq before
    end

    it "removes every tempfile, duplicates included, when a later part is rejected" do
      config = limits_with(&.max_params = 3)
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "1"}, {"doc", "b.txt", "2"}, {"doc", "c.txt", "3"}, {"note", nil, "x"}])
      before = upload_tempfile_count

      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_params/) do
        Multipart.parse(multipart_post(body), ParamBudget.new(config))
      end
      upload_tempfile_count.should eq before
    end

    it "reports the bytes received, not the client's declared size" do
      boundary = "AmberBudgetBoundary"
      body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"a.txt\"; size=1\r\n\r\n#{"x" * 4_096}\r\n--#{boundary}--\r\n"
      fields, files = parse_multipart(body, boundary)

      files["doc"].size.should eq 4_096
      schema_data = Amber::Schema::Parser::MultipartParser.parse_router_params(fields, files)
      schema_data["doc"]["size"].as_i64.should eq 4_096
      files["doc"].delete_tempfile
    end

    it "answers malformed part metadata with a bad request" do
      boundary = "AmberBudgetBoundary"
      body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"x\"; size=bogus\r\n\r\nx\r\n--#{boundary}--\r\n"

      error = expect_raises(Amber::Exceptions::BadRequest, /malformed/) do
        Multipart.parse(multipart_post(body, boundary), ParamBudget.new(Amber::Configuration::ParamsConfig.new))
      end
      error.status_code.should eq 400
    end
  end

  describe "multipart rejection cleanup" do
    it "keeps the limit error when deleting the tempfiles fails" do
      pending!("root ignores directory permissions") unless directory_permissions_enforced?
      boundary = "AmberBudgetBoundary"
      body = multipart_body(boundary, [{"a", "a.txt", "first"}, {"b", "b.txt", "second"}, {"note", nil, "x" * 64}])
      directory = Amber::Router::File.upload_directory
      before = Dir.children(directory).to_set
      # Make the directory read-only once both files are written, so every
      # cleanup delete fails while the oversized field is rejected.
      trigger = body.index!("name=\"note\"")
      source = IO::Memory.new(body)
      reader = IO::Sized.new(source, trigger)
      rest = IO::Memory.new(body.byte_slice(trigger))
      locking = LockingIO.new(reader, rest, directory)
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"})
      request.body = locking

      begin
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_value_bytes/) do
          Multipart.parse(request, ParamBudget.new(limits_with(&.max_value_bytes = 8)))
        end
      ensure
        ::File.chmod(directory, 0o700)
      end

      (Dir.children(directory).to_set - before).size.should eq 2

      # The request retries the cleanup when it finishes.
      request.delete_uploaded_files
      (Dir.children(directory).to_set - before).should be_empty
    end
  end

  describe "an upload rejected while its directory cannot be written" do
    it "keeps the limit error and deletes the tempfile when the request finishes" do
      pending!("root ignores directory permissions") unless directory_permissions_enforced?
      boundary = "AmberBudgetBoundary"
      body = multipart_body(boundary, [{"doc", "a.bin", "z" * 131_072}])
      directory = Amber::Router::File.upload_directory
      before = Dir.children(directory).to_set
      # Lock the directory once the part's headers are read and its tempfile
      # exists, so deleting the over-limit tempfile fails.
      trigger = body.index!("\r\n\r\n") + 4 + 40_000
      locking = LockingIO.new(IO::Sized.new(IO::Memory.new(body), trigger), IO::Memory.new(body.byte_slice(trigger)), directory)
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{boundary}"})
      request.body = locking

      begin
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_file_bytes/) do
          Multipart.parse(request, ParamBudget.new(limits_with(&.max_file_bytes = 65_536_i64)))
        end
      ensure
        ::File.chmod(directory, 0o700)
      end
      (Dir.children(directory).to_set - before).size.should eq 1

      request.delete_uploaded_files
      (Dir.children(directory).to_set - before).should be_empty
    end
  end

  describe "an upload whose deletion fails when the request finishes" do
    it "is deleted by a later request once the directory is writable again" do
      pending!("root ignores directory permissions") unless directory_permissions_enforced?
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "file body"}])
      directory = Amber::Router::File.upload_directory
      before = Dir.children(directory).to_set
      request = multipart_post(body)
      request.params.files["doc"].path.should_not be_empty

      ::File.chmod(directory, 0o500)
      begin
        request.delete_uploaded_files
      ensure
        ::File.chmod(directory, 0o700)
      end
      # The upload's tempfile and the multipart body copy are both left.
      (Dir.children(directory).to_set - before).size.should eq 2

      HTTP::Request.new("GET", "/").delete_uploaded_files
      (Dir.children(directory).to_set - before).should be_empty
    end
  end

  describe "an upload moved across file systems whose original cannot be deleted" do
    it "is deleted by a later request once the directory is writable again" do
      pending!("root ignores directory permissions") unless directory_permissions_enforced?
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "file body"}])
      directory = Amber::Router::File.upload_directory
      before = Dir.children(directory).to_set
      request = multipart_post(body)
      upload = request.params.files["doc"]
      target_directory = ::File.tempname("amber-move-target")
      Dir.mkdir(target_directory)
      target = ::File.join(target_directory, "kept.txt")
      across_file_systems = ->(from : String, to : String) do
        raise ::File::Error.from_os_error("Error renaming file", Errno::EXDEV, file: from, other: to)
      end

      ::File.chmod(directory, 0o500)
      begin
        upload.move_to(target, across_file_systems).should eq target
        request.delete_uploaded_files
      ensure
        ::File.chmod(directory, 0o700)
      end
      ::File.read(target).should eq "file body"
      # The moved upload's original and the multipart body copy are both left.
      (Dir.children(directory).to_set - before).size.should eq 2

      HTTP::Request.new("GET", "/").delete_uploaded_files
      (Dir.children(directory).to_set - before).should be_empty
      ::File.read(target).should eq "file body"
      FileUtils.rm_rf(target_directory)
    end
  end

  describe "repeated schema parses" do
    it "charge the request's array padding once" do
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}, "a[32]=x")
      request.param_budget = ParamBudget.new(limits_with(&.max_array_padding = 32))

      first = Amber::Schema::Parser::ParserRegistry.parse_request(request)
      second = Amber::Schema::Parser::ParserRegistry.parse_request(request)
      second.should eq first
      first["a"].as_a.size.should eq 33
    end
  end

  describe "form charsets" do
    it "decodes a declared charset while the form streams" do
      body = "title=caf".to_slice + Bytes[0xE9]
      request = HTTP::Request.new("PUT", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=ISO-8859-1"}, body)
      request.form_params["title"]?.should eq "café"
    end

    it "decodes a UTF-16 form" do
      request = HTTP::Request.new("PUT", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=UTF-16LE"}, "title=ok".encode("UTF-16LE"))
      request.form_params["title"]?.should eq "ok"
    end

    it "counts the raw bytes of a form in a charset that shrinks when decoded" do
      body = "a=#{"x" * 40}".encode("UTF-16LE")
      request = HTTP::Request.new("PUT", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=UTF-16LE"}, body)
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_form_body_bytes/) do
        FormData.parse(request, ParamBudget.new(limits_with(&.max_form_body_bytes = 64)))
      end
    end

    it "leaves the declared charset out of the error message" do
      request = HTTP::Request.new("PUT", "/", HTTP::Headers{"Content-Type" => %(application/x-www-form-urlencoded; charset="<script>alert(1)</script>")}, "title=x")
      error = expect_raises(Amber::Exceptions::BadRequest, /declared charset/) { request.form_params }
      error.message.to_s.should_not contain("script")
    end

    it "refuses an unknown charset" do
      request = HTTP::Request.new("PUT", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=no-such-charset"}, "title=x")
      expect_raises(Amber::Exceptions::UnsupportedCharset, /not supported/) { request.form_params }
    end

    # WHATWG Encoding §6 uses replacement mode for decoding.
    it "replaces each invalid Shift_JIS byte and caches the exact decoded form" do
      request = HTTP::Request.new("PUT", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=Shift_JIS"}, "title=".to_slice + Bytes[0xFD, 0xFF])
      request.param_budget.param_count.should eq 0_u8
      request.form_params["title"]?.should eq "��"
      request.param_budget.param_count.should eq 1_u8
      request.form_params["title"]?.should eq "��"
      request.param_budget.param_count.should eq 1_u8
    end

    it "keeps a Shift_JIS lead byte across a refill and flushes a final incomplete sequence" do
      headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=Shift_JIS"}
      prefix = "x" * 4_093_u16
      body = "a=#{prefix}".to_slice + Bytes[0x82, 0xA0] + "&b=ok&c=".to_slice + Bytes[0x82]
      request = HTTP::Request.new("POST", "/", headers, body)
      request.form_params["a"]?.should eq "#{prefix}あ"
      request.form_params["b"]?.should eq "ok"
      request.form_params["c"]?.should eq "�"
      request.param_budget.param_count.should eq 3_u8
    end

    it "drains a replacement split across scanner reads before decoding the next field" do
      # After "a=", U+FFFD ends at byte 4,096 or leaves one or two bytes
      # for the next read. The raw input block ends before the next value.
      {4_091_u16, 4_092_u16, 4_093_u16}.each do |prefix_bytes|
        prefix = "x" * prefix_bytes
        headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=Shift_JIS"}
        body = "a=#{prefix}".to_slice + Bytes[0xFF] + "&b=ok".to_slice
        request = HTTP::Request.new("POST", "/", headers, body)

        request.param_budget.param_count.should eq 0_u8
        params = request.form_params
        params["a"]?.should eq "#{prefix}�"
        params["b"]?.should eq "ok"
        request.param_budget.param_count.should eq 2_u8
        request.form_params["a"]?.should eq "#{prefix}�"
        request.param_budget.param_count.should eq 2_u8
      end
    end

    it "bounds allocation for replacement and continues with the next field" do
      headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=Shift_JIS"}
      body = "a=".to_slice + Bytes[0x82] + "&b=ok".to_slice
      request = HTTP::Request.new("POST", "/", headers, body)
      request.form_params["a"]?.should eq "�"
      request.form_params["b"]?.should eq "ok"
      expect_allocation_under(32_768_u64, "Shift_JIS replacement form") do
        HTTP::Request.new("POST", "/", headers, body).form_params
      end
    end
  end

  describe "a rejected body" do
    it "is not served from the router's cached form after a schema contract rejects it" do
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}, "a[33]=x")
      request.params.form_params["a[33]"]?.should eq "x"

      expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_array_index_gap limit of 32.") do
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
      end
      expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_array_index_gap limit of 32.") { request.form_params? }
      expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_array_index_gap limit of 32.") { request.params["a[33]"]? }
    end

    it "raises the same schema error on a repeated parse" do
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, %({"title":"seventeen"}))
      request.param_budget = ParamBudget.new(limits_with(&.max_document_body_bytes = 16))

      first = expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_document_body_bytes limit of 16.") do
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
      end
      second = expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_document_body_bytes limit of 16.") do
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
      end
      second.should be(first)
    end

    it "stays rejected for params after a schema read rejects it" do
      body = "#{" " * 70_000}{\"role\":\"admin\"}"
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, body)
      request.param_budget = ParamBudget.new(limits_with(&.max_document_body_bytes = 16))

      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_document_body_bytes/) do
        Amber::Schema::Parser::JSONParser.parse_request(request)
      end
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_document_body_bytes/) do
        request.params["role"]?
      end
    end
  end

  describe "cached schema data" do
    it "rejects an unsupported media type for a schema after a plain parse cached the body" do
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/octet-stream"}, "{}")
      Amber::Schema::Parser::ParserRegistry.parse_request(request).should be_empty

      expect_raises(Amber::Schema::UnsupportedMediaTypeError, /application\/octet-stream/) do
        Amber::Schema::Parser::ParserRegistry.parse_request(request, RequestBudgetSchema)
      end
    end

    it "keeps rejecting a malformed JSON body on a later schema parse" do
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, "{")
      first = expect_raises(Amber::Schema::RequestParseError, /Invalid JSON/) do
        Amber::Schema::Parser::ParserRegistry.parse_request(request, RequestBudgetSchema)
      end
      first.code.should eq "invalid_request_body"
      second = expect_raises(Amber::Schema::RequestParseError, "Invalid JSON request body") do
        Amber::Schema::Parser::ParserRegistry.parse_request(request, RequestBudgetSchema)
      end
      second.should be(first)
    end

    it "gives each parse its own copy of nested values" do
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, %({"a":{"b":[1]}}))
      first = Amber::Schema::Parser::ParserRegistry.parse_request(request)
      first["a"].as_h["c"] = ::JSON::Any.new(2_i64)
      first["a"].as_h["b"].as_a << ::JSON::Any.new(3_i64)

      second = Amber::Schema::Parser::ParserRegistry.parse_request(request)
      second["a"].as_h.has_key?("c").should be_false
      second["a"].as_h["b"].as_a.size.should eq 1
    end
  end

  describe "CBOR and COSE bodies" do
    it "rejects a CBOR body over max_document_body_bytes" do
      body = Amber::Schema::CBOR.encode({"title" => ::JSON::Any.new("x" * 40)})
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/cbor"}, body)
      request.param_budget = ParamBudget.new(limits_with(&.max_document_body_bytes = 16))

      error = expect_raises(Amber::Schema::RequestParseError, /max_document_body_bytes/) do
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
      end
      error.code.should eq "parameter_limit_exceeded"
    end

    it "rejects a declared CBOR length past max_document_body_bytes before allocating it" do
      # A one-entry map whose text value declares 1,048,568 bytes and sends none.
      body = Bytes[0xA1, 0x61, 0x61, 0x7A, 0x00, 0x0F, 0xFF, 0xF8]
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/cbor"}, body)
      request.param_budget = ParamBudget.new(limits_with(&.max_document_body_bytes = 16))

      allocated_before = GC.stats.total_bytes
      error = expect_raises(Amber::Schema::RequestParseError, /max_document_body_bytes/) do
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
      end
      (GC.stats.total_bytes - allocated_before).should be < 262_144
      error.code.should eq "parameter_limit_exceeded"
    end

    it "allocates a long declared CBOR value only as its bytes arrive" do
      body = Bytes[0xA1, 0x61, 0x61, 0x7A, 0x00, 0x0F, 0xFF, 0xF8]
      allocated_before = GC.stats.total_bytes
      expect_raises(Amber::Schema::CBOR::DecodeError, /unexpected end of input/) do
        Amber::Schema::CBOR.decode_object(IO::Memory.new(body))
      end
      (GC.stats.total_bytes - allocated_before).should be < 262_144
    end

    # RFC 9052 section 12 sets no byte limit; the fixed 1,048,576-byte cap is
    # Amber's own `CBOR::MAX_BODY_BYTES` (src/amber/schema/cbor.cr).
    context "at the boundary: max_document_body_bytes and CBOR::MAX_BODY_BYTES (1,048,576) COSE document budgets" do
      it "opens the last allowed byte of a configured or fixed-size document" do
        provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "k")
        short = Amber::Schema::COSE.encrypt0(Bytes.empty, provider)
        Amber::Schema::COSE.decrypt0(IO::Memory.new(short), provider, max_document_body_bytes: short.size).should eq(Bytes.empty)
        # 25 bytes of headers, a 5-byte length and a 16-byte tag.
        plain = Bytes.new(1_048_530, 0_u8)
        wire = Amber::Schema::COSE.encrypt0(plain, provider)
        wire.size.should eq(1_048_576)
        Amber::Schema::COSE.decrypt0(IO::Memory.new(wire), provider).should eq(plain)
      end
    end

    context "just past the boundary: one byte over each COSE document limit" do
      it "distinguishes the configured refusal from the format cap" do
        provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "k")
        short = Amber::Schema::COSE.encrypt0(Bytes.empty, provider)
        short.size.should eq(42)
        error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
          Amber::Schema::COSE.decrypt0(IO::Memory.new(short), provider, max_document_body_bytes: 41)
        end
        error.message.should eq("Request parameters exceed the max_document_body_bytes limit of 41.")
        error.limit_name.should eq("max_document_body_bytes")
        error.status_code.should eq(400)
        wire = Amber::Schema::COSE.encrypt0(Bytes.new(1_048_531, 0_u8), provider)
        wire.size.should eq(1_048_577)
        error = expect_raises(Amber::Schema::COSE::Error) do
          Amber::Schema::COSE.decrypt0(IO::Memory.new(wire), provider)
        end
        error.message.should eq("Encrypted request authentication failed")
        error.http_status.should eq(400)
      end
    end

    it "reports a COSE body over max_document_body_bytes as a limit error" do
      provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "primary")
      encrypted = Amber::Schema::COSE.encrypt0(Amber::Schema::CBOR.encode({"title" => ::JSON::Any.new("x" * 40)}), provider)
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_document_body_bytes/) do
        Amber::Schema::COSE.decrypt0(IO::Memory.new(encrypted), provider, max_document_body_bytes: 16)
      end
    end

    it "reports a declared CBOR length past both caps as a request limit error" do
      # A text value declaring 2 MiB, past the decoder's own 1 MiB text cap.
      body = Bytes[0xA1, 0x61, 0x61, 0x7A, 0x00, 0x20, 0x00, 0x00]
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_document_body_bytes/) do
        Amber::Schema::CBOR.decode_object(IO::Memory.new(body), 16)
      end
    end

    it "reports a trailing byte past max_document_body_bytes as a request limit error" do
      document = Amber::Schema::CBOR.encode({"t" => ::JSON::Any.new("x")})
      body = IO::Memory.new
      body.write(document)
      body.write_byte(0x00)
      body.rewind
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_document_body_bytes/) do
        Amber::Schema::CBOR.decode_object(body, document.size)
      end
    end

    it "grows CBOR arrays as elements arrive rather than from declared counts" do
      body = IO::Memory.new
      body.write(Bytes[0xA1, 0x61, 0x61])
      # 32 nested arrays, each declaring 16,384 elements.
      32.times { body.write(Bytes[0x99, 0x40, 0x00]) }
      body.rewind

      allocated_before = GC.stats.total_bytes
      expect_raises(Amber::Schema::CBOR::DecodeError, /\AInvalid CBOR: nesting exceeds 32\z/) do
        Amber::Schema::CBOR.decode_object(body)
      end
      (GC.stats.total_bytes - allocated_before).should be < 262_144
    end

    it "reports the largest declared CBOR length as a request limit error" do
      body = Bytes[0xA1, 0x61, 0x61, 0x7B, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_document_body_bytes/) do
        Amber::Schema::CBOR.decode_object(IO::Memory.new(body), 16)
      end
    end

    it "reports a CBOR body that ends early as ending early, even at the limit" do
      expect_raises(Amber::Schema::CBOR::DecodeError, /unexpected end of input/) do
        Amber::Schema::CBOR.decode_object(IO::Memory.new(Bytes[0x18]), 1)
      end
    end

    it "reads a long CBOR value that arrives in full" do
      title = "t" * 200_000
      decoded = Amber::Schema::CBOR.decode_object(IO::Memory.new(Amber::Schema::CBOR.encode({"title" => ::JSON::Any.new(title)})))
      decoded["title"].as_s.should eq title
    end
  end

  describe "the development exception page" do
    it "renders a rejected query's error without reading the query again" do
      request = HTTP::Request.new("GET", "/?#{"a=1&" * 1_001}")
      context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
      error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_params/) { request.query_params }

      page = Amber::Exceptions::Page.new(context, error).to_s
      page.should contain("max_params")
    end
  end

  describe Amber::Router::File do
    it "deletes every upload even when closing one handle fails" do
      body = multipart_body("AmberBudgetBoundary", [{"a", "a.txt", "first"}, {"b", "b.txt", "second"}])
      request = multipart_post(body)
      files = request.params.files
      list_of_paths = files.values.map(&.path)
      handle = files["a"].file
      # Closing the descriptor underneath makes the handle's own close fail.
      LibC.close(handle.fd)

      request.delete_uploaded_files

      list_of_paths.each { |path| ::File.exists?(path).should be_false }
    end

    it "holds no open handle until the action calls file" do
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "file body"}])
      _fields, files = parse_multipart(body)

      files["doc"].open_tempfile(&.gets_to_end).should eq "file body"
      handle = files["doc"].file
      handle.gets_to_end.should eq "file body"
      files["doc"].delete_tempfile
      handle.closed?.should be_true
    end

    it "refuses to read a tempfile whose path now names another file" do
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "file body"}])
      _fields, files = parse_multipart(body)
      path = files["doc"].path
      # Written while the tempfile still exists, so it has its own inode.
      replacement = "#{path}.replacement"
      ::File.write(replacement, "replacement")
      ::File.rename(replacement, path)

      expect_raises(IO::Error, /replaced/) do
        files["doc"].open_tempfile(&.gets_to_end)
      end
      ::File.delete(path)
    end
  end

  describe FormScanner do
    # Was written with `a=1;` pairs while `;` separated pairs; `;` no longer
    # does, so the `&` form keeps the max_params check and the next example
    # covers the `;` body.
    it "stops a body of 2,000,000 a=1& pairs at max_params" do
      body = "a=1&" * 2_000_000

      allocated = bytes_allocated_by do
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_params/) do
          ParamBudget.new(Amber::Configuration::ParamsConfig.new).parse_form(IO::Memory.new(body))
        end
      end
      allocated.should be < 1_048_576_u64
    end

    it "stops a body of 2,000,000 a=1; runs at max_value_bytes, as one long value" do
      config = limits_with(&.max_value_bytes = 1_024)
      body = "a=1;" * 2_000_000

      allocated = bytes_allocated_by do
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_value_bytes/) do
          ParamBudget.new(config).parse_form(IO::Memory.new(body))
        end
      end
      allocated.should be < 1_048_576_u64
    end

    it "rejects a raw value while its bytes arrive" do
      config = limits_with(&.max_value_bytes = 1_024)
      body = "a=" + "x" * 10_000_000

      allocated = bytes_allocated_by do
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_value_bytes/) do
          ParamBudget.new(config).parse_form(IO::Memory.new(body))
        end
      end
      allocated.should be < 1_048_576_u64
    end

    # Was compared with `URI::Params.parse`, which also splits on `;`; the
    # expected pairs are now the WHATWG urlencoded parser's (section 5.1).
    it "matches the WHATWG urlencoded parser on edge cases" do
      list_of_cases = {
        ""              => [] of Tuple(String, String),
        "&"             => [] of Tuple(String, String),
        ";;"            => [{";;", ""}],
        "a"             => [{"a", ""}],
        "a="            => [{"a", ""}],
        "=b"            => [{"", "b"}],
        "a==b"          => [{"a", "=b"}],
        "a=1&a=2"       => [{"a", "1"}, {"a", "2"}],
        "a+b=c+d"       => [{"a b", "c d"}],
        "%41%42=%7e"    => [{"AB", "~"}],
        "%zz=%"         => [{"%zz", "%"}],
        "k=v;k2=v2&&k3" => [{"k", "v;k2=v2"}, {"k3", ""}],
      }
      list_of_cases.each do |input, expected|
        scanned = [] of Tuple(String, String)
        FormScanner.new(IO::Memory.new(input), Amber::Configuration::ParamsConfig.new).each_pair { |key, value| scanned << {key, value} }
        scanned.should eq expected
      end
    end
  end

  describe "plain field names" do
    it "accepts a plain field named -1 and still rejects a bracketed negative index" do
      Amber::Schema::Parser::QueryParser.parse_params_to_nested({"-1" => "foo"})["-1"].as_s.should eq "foo"
      Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params.parse("-1=foo"))["-1"].as_s.should eq "foo"

      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /array indices/) do
        Amber::Schema::Parser::QueryParser.parse_params_to_nested({"items[-1]" => "foo"})
      end
    end
  end

  describe "raw request target" do
    it "checks the query in the request target before the URI is parsed" do
      target = "/?" + "a=1&" * 2_000_000
      request = HTTP::Request.new("GET", target)

      allocated = bytes_allocated_by do
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_params/) do
          request.query_params
        end
      end
      allocated.should be < 1_048_576_u64
    end

    it "stops the query at a fragment and reads an app-set query" do
      request = HTTP::Request.new("GET", "/?a=1#b=2")
      request.query_params.to_h.should eq({"a" => "1"})

      request = HTTP::Request.new("GET", "/")
      request.query = "c=3"
      request.query_params["c"].should eq "3"
    end

    it "leaves a file that replaced the tempfile's path during cleanup" do
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "file body"}])
      _fields, files = parse_multipart(body)
      path = files["doc"].path
      # Moving the tempfile aside, rather than deleting it, keeps its inode
      # in use, so the replacement is a different file on every file system.
      moved_path = "#{path}.moved"
      ::File.rename(path, moved_path)
      ::File.write(path, "replacement")

      files["doc"].delete_tempfile
      ::File.read(path).should eq "replacement"
      ::File.delete(path)
      ::File.delete(moved_path)
    end

    it "keeps uploads in a directory closed to other users" do
      info = ::File.info(Amber::Router::File.upload_directory, follow_symlinks: false)
      info.directory?.should be_true
      (info.permissions.value & 0o077).should eq 0
    end
  end

  describe "document bodies" do
    it "rejects a JSON body one byte over max_document_body_bytes" do
      config = limits_with(&.max_document_body_bytes = 16)
      fits = %({"a":"12345678"})
      fits.bytesize.should eq 16

      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, fits)
      request.param_budget = ParamBudget.new(config)
      Amber::Schema::Parser::ParserRegistry.parse_request(request)["a"].as_s.should eq "12345678"

      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, %({"a":"123456789"}))
      request.param_budget = ParamBudget.new(config)
      error = expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_document_body_bytes limit of 16.") do
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
      end
      error.http_status.should eq 400
      error.code.should eq "parameter_limit_exceeded"
    end

    it "bounds the router's JSON params read" do
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, %({"a":"#{"x" * 100}"}))
      request.param_budget = ParamBudget.new(limits_with(&.max_document_body_bytes = 16))

      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_document_body_bytes/) do
        Amber::Router::Parsers::JSON.parse(request)
      end
    end
  end

  describe "array-form keys in the JSON schema helpers" do
    it "checks depth and bracketed indices before collecting array values" do
      deep_key = "a" + "[b]" * 40 + "[]"

      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_nesting_depth/) do
        Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params.parse("#{deep_key}=x"))
      end
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /max_nesting_depth/) do
        Amber::Schema::Parser::JSONParser.parse_multipart({deep_key => ["x"]} of String => String | Array(String))
      end
      expect_raises(Amber::Exceptions::ParameterLimitExceeded, /array indices/) do
        Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params.parse("tags[-1][]=x"))
      end
      Amber::Schema::Parser::JSONParser.parse_params(HTTP::Params.parse("tags[]=a&tags[]=b"))["tags"].as_a.map(&.as_s).should eq ["a", "b"]
    end
  end
end

describe "RFC 7578 multipart input" do
  context "at the boundary: RFC 7578 section 4.1 and RFC 2046 section 5.1.1" do
    it "reads one and seventy boundary characters" do
      {"a", "a" * 70}.each do |boundary|
        body = multipart_body(boundary, [{"note", nil, "accepted"}])
        parse_multipart(body, boundary)[0]["note"].should eq "accepted"
      end
    end
  end

  context "a multipart request without a body (RFC 7578 section 4.1)" do
    it "rejects a nil body with HTTP 400" do
      headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=a"}
      request = HTTP::Request.new("POST", "/", headers)
      error = expect_raises(Amber::Exceptions::BadRequest) do
        Amber::Router::Parsers::Multipart.each_part(request, request.param_budget.limits) { |_part| fail "no part to read" }
      end
      error.message.should eq "The multipart request has no body."
      error.status_code.should eq 400
    end
  end

  context "just past the boundary: invalid multipart delimiters" do
    it "rejects a missing boundary with HTTP 400" do
      request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data"}, "content")
      error = expect_raises(Amber::Exceptions::BadRequest) { request.params.files }
      error.message.should eq "The multipart request has no boundary in its Content-Type."
      error.status_code.should eq 400
    end

    it "rejects empty, overlong, non-ASCII, forbidden and space-terminated boundaries" do
      {"", "a" * 71, "é", "a@b", "a "}.each do |boundary|
        body = multipart_body(boundary, [{"note", nil, "refused"}])
        request = multipart_post(body, %("#{boundary}"))
        error = expect_raises(Amber::Exceptions::BadRequest) { request.params.files }
        error.status_code.should eq 400
        expected = boundary.empty? ? "The multipart request has no boundary in its Content-Type." : "Invalid multipart boundary."
        error.message.should eq expected
        expect_raises(Amber::Exceptions::BadRequest, expected) { request.params.files }.should be(error)
      end
    end
  end

  it "checks every byte against max_file_bytes on the direct and cached schema paths" do
    config = limits_with(&.max_file_bytes = 16_i64)
    parser = Amber::Schema::Parser::MultipartParser
    {"", "x" * 16}.each do |content|
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", content}])
      budget = Amber::Router::Parsers::ParamBudget.new(config)
      direct = parser.parse_multipart_request(multipart_post(body), budget)
      direct["doc"]["size"].as_i.should eq content.bytesize
      request = multipart_post(body)
      begin
        cached = parser.parse_router_params(request.params.multipart_params, request.params.files, config)
        cached["doc"]["content"].as_s.should eq content
        cached["doc"]["size"].as_i.should eq content.bytesize
      ensure
        request.params.delete_uploaded_files
      end
    end

    body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "x" * 17}])
    request = multipart_post(body)
    begin
      direct_error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
        parser.parse_multipart_request(multipart_post(body), Amber::Router::Parsers::ParamBudget.new(config))
      end
      cached_error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
        parser.parse_router_params(request.params.multipart_params, request.params.files, config)
      end
      {direct_error, cached_error}.each do |error|
        error.status_code.should eq 400
        error.limit_name.should eq "max_file_bytes"
        error.message.should eq "Request parameters exceed the max_file_bytes limit of 16."
      end
    ensure
      request.params.delete_uploaded_files
    end
  end

  context "same-name file parts on the direct and cached schema paths" do
    it "preserves same-name file parts in arrival order in both schema paths" do
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "first"}, {"doc", "b.txt", "second"}, {"doc", "c.txt", "third"}])
      parser = Amber::Schema::Parser::MultipartParser
      request = multipart_post(body)
      before = upload_tempfile_count
      begin
        direct = parser.parse_multipart_request(multipart_post(body))
        cached = parser.parse_router_params(request.params.multipart_params, request.params.files)
        {direct, cached}.each do |parsed|
          parts = parsed["doc"].as_a
          parts.map { |part| part["content"].as_s }.should eq ["first", "second", "third"]
          parts.map { |part| part["filename"].as_s }.should eq ["a.txt", "b.txt", "c.txt"]
        end
        upload_tempfile_count.should eq before + 3
      ensure
        request.params.delete_uploaded_files
      end
      upload_tempfile_count.should eq before
    end
  end
end

describe Amber::Router::Parsers::Multipart do
  describe ".each_part" do
    it "reads a field with a quoted boundary containing an internal space" do
      body = multipart_body("a b", [{"x", nil, "field"}])
      request = multipart_post(body, %("a b"))
      values = [] of String
      Amber::Router::Parsers::Multipart.each_part(request, Amber::Configuration::ParamsConfig.new) do |part|
        values << part.body.gets_to_end
      end
      values.should eq ["field"]
    end

    context "at the boundary: 70 bytes" do
      it "consumes a complete field and closing delimiter" do
        boundary = "a" * 70
        body = multipart_body(boundary, [{"key", nil, "value"}])
        parse_multipart(body, boundary)[0]["key"].should eq "value"
      end
    end

    context "just past the boundary: 71 bytes" do
      it "rejects the header before reading any part" do
        boundary = "a" * 71
        body = multipart_body(boundary, [{"key", nil, "value"}])
        expect_raises(Amber::Exceptions::BadRequest, "Invalid multipart boundary.") do
          parse_multipart(body, boundary)
        end
      end
    end
  end
end

describe Amber::Schema::Parser::MultipartParser do
  describe ".parse_multipart_request" do
    it "keeps the single upload shape" do
      body = multipart_body("AmberBudgetBoundary", [{"avatar", "profile.png", "photo"}])
      result = Amber::Schema::Parser::MultipartParser.parse_multipart_request(multipart_post(body))
      result["avatar"]["filename"].as_s.should eq "profile.png"
    end

    context "at the boundary: the second file under one name" do
      it "promotes only the repeated file to a list" do
        body = multipart_body("AmberBudgetBoundary", [{"x", "a", "1"}, {"y", "b", "2"}, {"x", "c", "3"}])
        result = Amber::Schema::Parser::MultipartParser.parse_multipart_request(multipart_post(body))
        result["x"].as_a.map { |part| part["content"].as_s }.should eq ["1", "3"]
        result["y"]["content"].as_s.should eq "2"
      end
    end

    context "just past the boundary: the second file exceeds the cap" do
      it "rejects the entire group at the first extra byte" do
        body = multipart_body("AmberBudgetBoundary", [{"x", "a", "1"}, {"x", "b", "22"}])
        config = limits_with(&.max_file_bytes = 1_i64)
        budget = Amber::Router::Parsers::ParamBudget.new(config)
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_file_bytes limit of 1.") do
          Amber::Schema::Parser::MultipartParser.parse_multipart_request(multipart_post(body), budget)
        end
      end
    end
  end
end

# RFC 7578 section 4.3. Each file occupies one slot even under a repeated name.
describe Amber::Schema::Parser::MultipartParser do
  it "retains both literal bracket-key uploads on both schema paths" do
    {"[]", "[][]"}.each do |key|
      body = multipart_body("AmberBudgetBoundary", [{key, "a", "1"}, {key, "b", "2"}])
      parser = Amber::Schema::Parser::MultipartParser
      request = multipart_post(body)
      begin
        direct = parser.parse_multipart_request(multipart_post(body))
        cached = parser.parse_router_params(request.params.multipart_params, request.params.files)
        {direct, cached}.each do |parsed|
          parts = parsed[key].as_a
          parts.map { |part| part["filename"].as_s }.should eq ["a", "b"]
          parts.map { |part| part["content"].as_s }.should eq ["1", "2"]
        end
      ensure
        request.params.delete_uploaded_files
      end
    end
  end

  context "at the boundary: single-segment bracketed keys beside an independent plain key" do
    it "keeps promoted uploads under the literal bracketed key on both schema paths without overwriting the plain key" do
      {"[doc]", "doc["}.each do |bracketed_key|
        body = multipart_body(
          "AmberBudgetBoundary",
          [
            {"doc", "plain.txt", "plain"},
            {bracketed_key, "first.txt", "1"},
            {bracketed_key, "second.txt", "2"},
          ]
        )
        parser = Amber::Schema::Parser::MultipartParser
        request = multipart_post(body)
        begin
          direct = parser.parse_multipart_request(multipart_post(body))
          cached = parser.parse_router_params(request.params.multipart_form_params, request.params.files)
          {direct, cached}.each do |parsed|
            parsed.keys.sort.should eq [bracketed_key, "doc"].sort
            parsed["doc"]["filename"].as_s.should eq "plain.txt"
            parsed["doc"]["content"].as_s.should eq "plain"
            promoted = parsed[bracketed_key].as_a
            promoted.map { |part| part["filename"].as_s }.should eq ["first.txt", "second.txt"]
            promoted.map { |part| part["content"].as_s }.should eq ["1", "2"]
          end
        ensure
          request.params.delete_uploaded_files
        end
      end
    end
  end

  context "just past the boundary: promoting a single-segment bracketed key at max_nesting_depth 1" do
    it "raises ParameterLimitExceeded on both schema paths before reading the second file" do
      config = limits_with(&.max_nesting_depth = 1)
      body = multipart_body("AmberBudgetBoundary", [{"[doc]", "first.txt", "1"}, {"[doc]", "second.txt", "2"}])
      parser = Amber::Schema::Parser::MultipartParser
      request = multipart_post(body)
      begin
        direct_error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
          parser.parse_multipart_request(multipart_post(body), Amber::Router::Parsers::ParamBudget.new(config))
        end
        cached_error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
          parser.parse_router_params(request.params.multipart_form_params, request.params.files, config)
        end
        {direct_error, cached_error}.each do |error|
          error.status_code.should eq 400
          error.limit_name.should eq "max_nesting_depth"
          error.message.should eq "Request parameters exceed the max_nesting_depth limit of 1."
        end
      ensure
        request.params.delete_uploaded_files
      end
    end
  end

  context "at the boundary: mixed text and file parts under the same field name" do
    it "keeps repeated uploads in order whether a same-name text part arrives before, between or after them" do
      orders = [
        [{"doc", nil, "note"}, {"doc", "a.txt", "1"}, {"doc", "b.txt", "2"}],
        [{"doc", "a.txt", "1"}, {"doc", nil, "note"}, {"doc", "b.txt", "2"}],
        [{"doc", "a.txt", "1"}, {"doc", "b.txt", "2"}, {"doc", nil, "note"}],
      ]
      parser = Amber::Schema::Parser::MultipartParser
      orders.each do |parts|
        body = multipart_body("AmberBudgetBoundary", parts)
        request = multipart_post(body)
        begin
          direct = parser.parse_multipart_request(multipart_post(body))
          cached = parser.parse_router_params(request.params.multipart_form_params, request.params.files)
          {direct, cached}.each do |parsed|
            parsed.keys.should eq ["doc"]
            uploads = parsed["doc"].as_a
            uploads.map { |part| part["filename"].as_s }.should eq ["a.txt", "b.txt"]
            uploads.map { |part| part["content"].as_s }.should eq ["1", "2"]
          end
        ensure
          request.params.delete_uploaded_files
        end
      end
    end

    it "keeps a single upload when a same-name text part follows it on both schema paths" do
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "1"}, {"doc", nil, "note"}])
      parser = Amber::Schema::Parser::MultipartParser
      request = multipart_post(body)
      begin
        direct = parser.parse_multipart_request(multipart_post(body))
        cached = parser.parse_router_params(request.params.multipart_form_params, request.params.files)
        {direct, cached}.each do |parsed|
          parsed.keys.should eq ["doc"]
          parsed["doc"]["filename"].as_s.should eq "a.txt"
          parsed["doc"]["content"].as_s.should eq "1"
        end
      ensure
        request.params.delete_uploaded_files
      end
    end
  end

  context "just past the boundary: an ignored trailing same-name text part exceeds max_value_bytes" do
    it "still raises ParameterLimitExceeded on both schema paths" do
      config = limits_with(&.max_value_bytes = 4)
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a.txt", "1"}, {"doc", "b.txt", "2"}, {"doc", nil, "12345"}])
      parser = Amber::Schema::Parser::MultipartParser
      request = multipart_post(body)
      begin
        direct_error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
          parser.parse_multipart_request(multipart_post(body), Amber::Router::Parsers::ParamBudget.new(config))
        end
        cached_error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
          parser.parse_router_params(request.params.multipart_form_params, request.params.files, config)
        end
        {direct_error, cached_error}.each do |error|
          error.status_code.should eq 400
          error.limit_name.should eq "max_value_bytes"
          error.message.should eq "Request parameters exceed the max_value_bytes limit of 4."
        end
      ensure
        request.params.delete_uploaded_files
      end
    end
  end

  context "at the boundary: two files at depth two" do
    it "admits exactly two parts through direct and cached conversion" do
      config = limits_with(&.max_params = 2)
      config.max_nesting_depth = 2
      parser = Amber::Schema::Parser::MultipartParser
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a", "1"}, {"doc", "b", "2"}])
      request = multipart_post(body)
      begin
        direct = parser.parse_multipart_request(multipart_post(body), Amber::Router::Parsers::ParamBudget.new(config))
        files = request.params.files
        before = GC.stats.total_bytes
        cached = parser.parse_router_params(request.params.multipart_params, files, config)
        (GC.stats.total_bytes - before).should be < 1_048_576_u32
        {direct, cached}.each do |parsed|
          parsed["doc"].as_a.map { |part| part["content"].as_s }.should eq ["1", "2"]
        end
      ensure
        request.params.delete_uploaded_files
      end
    end
  end

  context "just past the boundary: a third part or promotion above depth one" do
    it "reports each configured limit on both schema paths" do
      parser = Amber::Schema::Parser::MultipartParser
      {"max_params", "max_nesting_depth"}.each do |limit|
        config = limits_with(&.max_params = 2)
        parts = [{"doc", "a", "1"}, {"doc", "b", "2"}] of Tuple(String, String?, String)
        if limit == "max_params"
          parts << {"doc", "c", "3"}
        else
          config.max_nesting_depth = 1
        end
        body = multipart_body("AmberBudgetBoundary", parts)
        request = multipart_post(body)
        begin
          error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
            parser.parse_multipart_request(multipart_post(body), Amber::Router::Parsers::ParamBudget.new(config))
          end
          cached_error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
            parser.parse_router_params(request.params.multipart_params, request.params.files, config)
          end
          {error, cached_error}.each do |failure|
            failure.status_code.should eq 400
            failure.limit_name.should eq limit
            failure.message.should eq(limit == "max_params" ? "Request parameters exceed the max_params limit of 2." : "Request parameters exceed the max_nesting_depth limit of 1.")
          end
        ensure
          request.params.delete_uploaded_files
        end
      end
    end
  end
end

describe Amber::Router::Params do
  describe "#override_in_form_body?" do
    it "reads the method and keeps both files available to the next reader" do
      body = multipart_body("AmberBudgetBoundary", [{"doc", "a", "1"}, {"_method", nil, "PUT"}, {"doc", "b", "2"}])
      request = multipart_post(body)
      begin
        request.params.override_in_form_body?("_method").should eq "PUT"
        request.params.files.get_all("doc").map(&.filename).should eq ["a", "b"]
        request.params.override_in_form_body?("absent").should be_nil
        request.body.try(&.gets_to_end).should eq body
      ensure
        request.params.delete_uploaded_files
      end
    end

    context "at the boundary: the last admitted part is the method" do
      it "reuses the charged value on the next read" do
        body = multipart_body("AmberBudgetBoundary", [{"_method", nil, "PUT"}])
        request = multipart_post(body)
        request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits_with(&.max_params = 1))
        request.params.override_in_form_body?("_method").should eq "PUT"
        request.params.override_in_form_body?("_method").should eq "PUT"
      end
    end

    context "just past the boundary: the method exceeds the part budget" do
      it "preserves the refusal for the next reader" do
        body = multipart_body("AmberBudgetBoundary", [{"a", nil, "1"}, {"_method", nil, "PUT"}])
        request = multipart_post(body)
        request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits_with(&.max_params = 1))
        request.params.override_in_form_body?("_method").should be_nil
        error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { request.params.multipart_form_params }
        error.status_code.should eq 400
        error.message.should eq "Request parameters exceed the max_params limit of 1."
      end
    end
  end
end
