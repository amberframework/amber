require "../../../spec_helper"

# Proves each request-parameter limit in `Amber::Configuration::ParamsConfig`
# at its edge: input exactly at the limit is accepted, and input one unit
# past it (one byte, parameter, nesting level, or index) is rejected with
# `Amber::Exceptions::ParameterLimitExceeded`, status 400, naming the limit.
# Each case goes through the entry points a request takes in an application.

private BOUNDARY = "AmberOnePastBoundary"

# A media type registered to the schema query parser, so a schema parse
# reads the request's query string through `HTTP::Request#query_params`.
private QUERY_MEDIA_TYPE = "application/x-amber-one-past-query"

Amber::Schema::Parser::ParserRegistry.register(QUERY_MEDIA_TYPE, "query")

# A request body that counts how often it is read.
private class ReadCountingBody < IO
  getter read_count = 0_u32

  def read(slice : Bytes) : Int32
    @read_count += 1
    0
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("a request body is not written to")
  end
end

private def limits_with(&) : Amber::Configuration::ParamsConfig
  config = Amber::Configuration::ParamsConfig.new
  yield config
  config
end

private def budget_for(config : Amber::Configuration::ParamsConfig) : Amber::Router::Parsers::ParamBudget
  Amber::Router::Parsers::ParamBudget.new(config)
end

# Expects the block to raise the router's limit error for *limit_name* with *message*.
private def expect_limit(limit_name : String, message : String, &) : Nil
  error = expect_raises(Amber::Exceptions::ParameterLimitExceeded, message) do
    yield
  end
  error.status_code.should eq 400
  error.limit_name.should eq limit_name
end

# Establish the same wire length on Crystal versions that infer it and
# those that leave it unset when a request is constructed from a String.
private def set_test_length(request : HTTP::Request, body : String, declared : Bool) : Nil
  if declared
    request.headers["Content-Length"] = body.bytesize.to_s
    request.headers["Content-Length"]?.should eq body.bytesize.to_s
  else
    request.headers.delete("Content-Length")
    request.headers["Content-Length"]?.should be_nil
  end
end

# Expects the block to raise the schema's 400 for the limit *limit_name* with *message*.
private def expect_schema_limit(limit_name : String, message : String, &) : Nil
  error = expect_raises(Amber::Schema::RequestParseError, message) do
    yield
  end
  error.http_status.should eq 400
  error.code.should eq "parameter_limit_exceeded"
  (error.message || "").should contain limit_name
end

# A GET request for *query* under *config*. With *uri_parsed*, the request's
# URI is parsed before anything reads the query, as a pipe that reads
# `request.uri` or `request.path` first would do.
private def query_request(query : String, config : Amber::Configuration::ParamsConfig, uri_parsed : Bool, content_type : String? = nil) : HTTP::Request
  headers = HTTP::Headers.new
  headers["Content-Type"] = content_type if content_type
  request = HTTP::Request.new("GET", "/?#{query}", headers)
  request.param_budget = budget_for(config)
  request.uri.query.should eq query if uri_parsed
  request
end

private def form_request(body : String, config : Amber::Configuration::ParamsConfig) : HTTP::Request
  headers = HTTP::Headers{
    "Content-Type"   => "application/x-www-form-urlencoded",
    "Content-Length" => body.bytesize.to_s,
  }
  request = HTTP::Request.new("POST", "/", headers, body)
  request.param_budget = budget_for(config)
  request
end

private def multipart_body(list_of_parts : Array(Tuple(String, String?, String))) : String
  String.build do |io|
    list_of_parts.each do |name, filename, content|
      io << "--" << BOUNDARY << "\r\n"
      io << %(Content-Disposition: form-data; name="#{name}")
      io << %(; filename="#{filename}") if filename
      io << "\r\n\r\n" << content << "\r\n"
    end
    io << "--" << BOUNDARY << "--\r\n"
  end
end

# A multipart request without `Content-Length`, so Amber parses it as it
# streams and makes no body copy.
private def multipart_request(body : String, config : Amber::Configuration::ParamsConfig, content_length : Bool = false) : HTTP::Request
  headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=#{BOUNDARY}"}
  headers["Content-Length"] = body.bytesize.to_s if content_length
  request = HTTP::Request.new("POST", "/", headers, body)
  request.param_budget = budget_for(config)
  request
end

# Parses *request* with `Multipart.parse`, then deletes every tempfile it
# made, and returns the fields.
private def parse_multipart(request : HTTP::Request) : Amber::Router::Types::Params
  fields, files, body_copy = Amber::Router::Parsers::Multipart.parse(request, request.param_budget)
  Amber::Router::File.discard(body_copy) if body_copy
  files.each_value(&.delete_tempfile)
  fields
end

# The bytes one multipart part's boundary line and headers take, up to and
# including the blank line that ends the headers.
private def first_part_header_bytes(name : String) : UInt32
  "--#{BOUNDARY}\r\nContent-Disposition: form-data; name=\"#{name}\"\r\n\r\n".bytesize.to_u32
end

private def json_request(body : String, config : Amber::Configuration::ParamsConfig) : HTTP::Request
  request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/json"}, body)
  request.param_budget = budget_for(config)
  request
end

private def cbor_request(body : Bytes, config : Amber::Configuration::ParamsConfig) : HTTP::Request
  request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/cbor"}, body)
  request.param_budget = budget_for(config)
  request
end

# Hands out at most *step* bytes per read, as a socket delivers a body in
# pieces, so `ParamBudget#read_bounded` fills its scratch buffer over
# several reads.
private class TrickleIO < IO
  def initialize(@source : IO::Memory, @step : Int32)
  end

  def read(slice : Bytes) : Int32
    @source.read(slice[0, Math.min(slice.size, @step)])
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("TrickleIO is read only")
  end
end

# Frames a client would send for *message*: masked text, split into
# continuation frames of *frame_size* bytes.
private def client_frames(message : String, frame_size : Int32) : Bytes
  wire = IO::Memory.new
  client = HTTP::WebSocket::Protocol.new(wire, masked: true)
  client.stream(binary: false, frame_size: frame_size) do |io|
    io << message
  end
  wire.to_slice
end

# Runs a server-side session over *frames* and returns the messages it
# delivered and the bytes it wrote back.
private def serve(frames : Bytes, max_message_bytes : UInt32) : Tuple(Array(String), Bytes)
  reply = IO::Memory.new
  io = IO::Stapled.new(IO::Memory.new(frames), reply)
  session = HTTP::WebSocket.new(Amber::WebSockets::BoundedProtocol.new(io, max_message_bytes, sync_close: false))
  list_of_messages = [] of String
  session.on_message { |message| list_of_messages << message }
  session.run
  {list_of_messages, reply.to_slice}
end

private def close_code(reply : Bytes) : Int32?
  # Server frames are unmasked: an opcode byte, a length (7 bits, or 126 and
  # 2 bytes, or 127 and 8 bytes), then the payload.
  io = IO::Memory.new(reply)
  while first = io.read_byte
    length = (io.read_byte || return).to_i64 & 0x7F
    length = io.read_bytes(UInt16, IO::ByteFormat::NetworkEndian).to_i64 if length == 126
    length = io.read_bytes(UInt64, IO::ByteFormat::NetworkEndian).to_i64 if length == 127
    if first & 0x0F_u8 == 0x08_u8 && length >= 2
      return io.read_bytes(UInt16, IO::ByteFormat::NetworkEndian).to_i32
    end
    io.skip(length)
  end
  nil
end

describe Amber::Router::Parsers::FormData do
  describe ".parse" do
    it "decodes valid Shift_JIS, replaces an invalid byte and keeps the next pair" do
      headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=Shift_JIS"}
      body = "a=".to_slice + Bytes[0x82, 0xA0, 0xFF] + "&b=ok".to_slice
      request = HTTP::Request.new("POST", "/", headers, body)
      params = Amber::Router::Parsers::FormData.parse(request)
      params["a"]?.should eq "あ�"
      params["b"]?.should eq "ok"
      request.param_budget.param_count.should eq 2_u8
    end

    # WHATWG Encoding §4.2. The wire budget applies before transcoding.
    context "at the boundary: raw UTF-16LE form bytes" do
      it "accepts an empty body and a complete 64-byte body" do
        config = limits_with(&.max_form_body_bytes = 64)
        headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=UTF-16LE"}
        empty = HTTP::Request.new("POST", "/", headers, "")
        Amber::Router::Parsers::FormData.parse(empty, budget_for(config)).should be_empty
        body = "a=#{"x" * 30_u8}".encode("UTF-16LE")
        body.size.should eq 64_u8
        request = HTTP::Request.new("POST", "/", headers, body)
        Amber::Router::Parsers::FormData.parse(request, budget_for(config))["a"]?.should eq "x" * 30_u8
      end
    end

    context "just past the boundary: raw UTF-16LE form bytes" do
      it "rejects the 65th byte and one additional complete code unit before admitting a pair" do
        config = limits_with(&.max_form_body_bytes = 64)
        body = "a=#{"x" * 31_u8}".encode("UTF-16LE")
        body.size.should eq 66_u8
        [body[0_u8, 65_u8], body].each do |raw|
          headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=UTF-16LE"}
          request = HTTP::Request.new("POST", "/", headers, raw)
          budget = budget_for(config)
          error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
            Amber::Router::Parsers::FormData.parse(request, budget)
          end
          error.limit_name.should eq "max_form_body_bytes"
          error.status_code.should eq 400_u16
          error.message.should eq "Request parameters exceed the max_form_body_bytes limit of 64."
          budget.param_count.should eq 0_u8
        end
      end
    end

    # WHATWG Encoding §6 expands an invalid Shift_JIS byte into three UTF-8 bytes.
    context "at the boundary: decoded form bytes after replacement" do
      it "admits a 62-byte body that expands to exactly 64 bytes" do
        headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=Shift_JIS"}
        prefix = "x" * 59_u8
        raw = "a=#{prefix}".to_slice + Bytes[0xFF]
        raw.size.should eq 62_u8
        request = HTTP::Request.new("POST", "/", headers, raw)
        request.param_budget = budget_for(limits_with(&.max_form_body_bytes = 64))

        request.param_budget.param_count.should eq 0_u8
        request.form_params["a"]?.should eq "#{prefix}�"
        request.param_budget.param_count.should eq 1_u8
        request.form_params["a"]?.should eq "#{prefix}�"
        request.param_budget.param_count.should eq 1_u8
      end
    end

    context "just past the boundary: decoded form bytes after replacement" do
      it "refuses decoded byte 65 before admitting a pair from 63 raw bytes" do
        headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=Shift_JIS"}
        raw = "a=#{"x" * 60_u8}".to_slice + Bytes[0xFF]
        raw.size.should eq 63_u8
        request = HTTP::Request.new("POST", "/", headers, raw)
        request.param_budget = budget_for(limits_with(&.max_form_body_bytes = 64))

        request.param_budget.param_count.should eq 0_u8
        error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { request.form_params }
        error.limit_name.should eq "max_form_body_bytes"
        error.status_code.should eq 400_u16
        error.message.should eq "Request parameters exceed the max_form_body_bytes limit of 64."
        request.param_budget.param_count.should eq 0_u8
      end
    end

    context "at the boundary: one Shift_JIS byte per read" do
      it "reads again after a lead byte produces no text and keeps the next field" do
        headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=Shift_JIS"}
        raw = "a=".to_slice + Bytes[0x82, 0xA0] + "&b=ok".to_slice
        source = IO::Memory.new(raw)
        request = HTTP::Request.new("PUT", "/", headers, TrickleIO.new(source, 1))

        source.pos.should eq 0_u8
        request.param_budget.param_count.should eq 0_u8
        request.form_params["a"]?.should eq "あ"
        source.pos.should eq raw.size
        request.param_budget.param_count.should eq 2_u8
        request.form_params["b"]?.should eq "ok"
        request.form_params["a"]?.should eq "あ"
        request.param_budget.param_count.should eq 2_u8
      end

      it "flushes an isolated final lead byte exactly once at EOF" do
        headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=Shift_JIS"}
        raw = "a=".to_slice + Bytes[0x82]
        source = IO::Memory.new(raw)
        request = HTTP::Request.new("PUT", "/", headers, TrickleIO.new(source, 1))

        source.pos.should eq 0_u8
        request.param_budget.param_count.should eq 0_u8
        request.form_params["a"]?.should eq "�"
        source.pos.should eq raw.size
        request.param_budget.param_count.should eq 1_u8
        request.form_params["a"]?.should eq "�"
        request.param_budget.param_count.should eq 1_u8
      end
    end

    it "keeps the original bytes and cached fields after inspecting a method override" do
      headers = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded; charset=Shift_JIS"}
      raw = "a=".to_slice + Bytes[0xFF] + "&_method=PATCH".to_slice
      request = HTTP::Request.new("POST", "/", headers, raw)

      request.param_budget.param_count.should eq 0_u8
      request.method.should eq "PATCH"
      request.param_budget.param_count.should eq 2_u8
      restored = request.body || fail "Expected the original form body after method inspection"
      restored.pos.should eq 0_u8
      restored.gets_to_end.to_slice.should eq raw
      request.form_params["a"]?.should eq "�"
      request.form_params["_method"]?.should eq "PATCH"
      request.param_budget.param_count.should eq 2_u8
    end
  end
end

module Amber::Router::Parsers::FormData
  # Records the source position and both sides of each real decode in the
  # three-byte fixture. The reader reuses its input buffer on every refill.
  private class TracedShiftJISDecoder < Mica::Encoding::ShiftJISDecoder
    getter list_of_steps = [] of Tuple(UInt8, Bytes, Bool, String)

    # Observes the cursor of the stream supplying one byte at a time.
    def initialize(@source : IO::Memory)
      super(Mica::Encoding::Codec::ShiftJIS, Mica::Encoding::ErrorMode::Replacement)
    end

    # Saves the decoder result with the input that produced it.
    def decode(input : Bytes, last : Bool = true) : String
      text = super(input, last)
      @list_of_steps << {@source.pos.to_u8, input.dup, last, text}
      text
    end
  end

  describe UTF8Reader do
    describe "#read" do
      it "delivers a complete Shift_JIS character in a single read" do
        source = IO::Memory.new(Bytes[0x82, 0xA0])
        bounded = Amber::Router::Parsers::BoundedIO.new(source, 2_u8, "max_form_body_bytes")
        reader = UTF8Reader.new(bounded, Mica::Encoding::Codec::ShiftJIS.decoder)
        output = Bytes.new(3_u8)

        reader.read(output).should eq 3_u8
        output.should eq "あ".to_slice
        reader.read(output).should eq 0_u8
      end

      context "at the boundary: a full block of replacement bytes" do
        it "delivers all 12,288 UTF-8 bytes before reading input byte 4,097" do
          source = IO::Memory.new(Bytes.new(4_097_u16, 0xFF_u8))
          bounded = Amber::Router::Parsers::BoundedIO.new(source, 4_097_u16, "max_form_body_bytes")
          reader = UTF8Reader.new(bounded, Mica::Encoding::Codec::ShiftJIS.decoder)
          block = Bytes.new(12_288_u16)

          source.pos.should eq 0_u8
          reader.read(block).should eq 12_288_u16
          block.should eq ("�" * 4_096_u16).to_slice
          source.pos.should eq 4_096_u16
          reader.read(block).should eq 3_u8
          block[0_u8, 3_u8].should eq "�".to_slice
          source.pos.should eq 4_097_u16
          reader.read(block).should eq 0_u8
        end
      end

      context "just past the boundary: an incomplete character at EOF" do
        it "drains a split character before refilling and flushes the last lead byte once" do
          source = IO::Memory.new(Bytes[0x82, 0xA0, 0x82])
          decoder = TracedShiftJISDecoder.new(source)
          bounded = Amber::Router::Parsers::BoundedIO.new(TrickleIO.new(source, 1), 3_u8, "max_form_body_bytes")
          reader = UTF8Reader.new(bounded, decoder)
          byte = Bytes[0_u8]
          steps = decoder.list_of_steps

          reader.read(Bytes.empty).should eq 0_u8
          source.pos.should eq 0_u8
          steps.should be_empty
          reader.read(byte).should eq 1_u8
          byte.should eq Bytes[0xE3]
          steps.should eq [{1_u8, Bytes[0x82], false, ""}, {2_u8, Bytes[0xA0], false, "あ"}]
          reader.@pending_utf8.should eq Bytes[0x81, 0x82]
          reader.read(byte).should eq 1_u8
          byte.should eq Bytes[0x81]
          source.pos.should eq 2_u8
          reader.@pending_utf8.should eq Bytes[0x82]
          reader.read(byte).should eq 1_u8
          byte.should eq Bytes[0x82]
          source.pos.should eq 2_u8
          steps.size.should eq 2_u8
          reader.@pending_utf8.should be_empty

          reader.read(byte).should eq 1_u8
          byte.should eq Bytes[0xEF]
          steps[2_u8].should eq({3_u8, Bytes[0x82], false, ""})
          steps[3_u8].should eq({3_u8, Bytes.empty, true, "�"})
          reader.@pending_utf8.should eq Bytes[0xBF, 0xBD]
          tail = Bytes[0_u8, 0_u8]
          reader.read(tail).should eq 2_u8
          tail.should eq Bytes[0xBF, 0xBD]
          reader.@pending_utf8.should be_empty
          reader.read(byte).should eq 0_u8
          reader.read(byte).should eq 0_u8
          steps.size.should eq 4_u8
        end
      end
    end
  end
end

describe "request parameter limits, at the limit and one unit past it" do
  # WHATWG URL §5.1. The raw guard runs before percent decoding.
  context "at the boundary: URL-encoded key and value bytes" do
    it "admits empty keys and values and exactly 48 encoded bytes on both sides" do
      config = limits_with do |limits|
        limits.max_key_bytes = 16
        limits.max_value_bytes = 16
      end
      field = "%41" * 16
      body = "=x&empty=&#{field}=#{field}"
      request = form_request(body, config)
      request.form_params[""]?.should eq "x"
      request.form_params["empty"]?.should eq ""
      request.form_params["A" * 16]?.should eq "A" * 16
      request.param_budget.param_count.should eq 3
      query_request(body, config, false).query_params["A" * 16]?.should eq "A" * 16
    end
  end

  context "just past the boundary: URL-encoded key and value bytes" do
    it "stops before yielding a 49-byte field and names the exact limit" do
      config = limits_with do |limits|
        limits.max_key_bytes = 16
        limits.max_value_bytes = 16
      end
      field = "#{"%41" * 16}A"
      {"#{field}=x" => "max_key_bytes", "x=#{field}" => "max_value_bytes"}.each do |pair, limit|
        body = "a=1&#{pair}&b=2"
        trace = [] of Tuple(String, String)
        scanner = Amber::Router::Parsers::FormScanner.new(IO::Memory.new(body), config)
        error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
          scanner.each_pair { |key, value| trace << {key, value} }
        end
        trace.should eq [{"a", "1"}]
        error.status_code.should eq 400
        error.limit_name.should eq limit
        error.message.should eq "Request parameters exceed the #{limit} limit of 16."
        expect_limit(limit, "Request parameters exceed the #{limit} limit of 16.") { form_request(body, config).form_params }
        expect_limit(limit, "Request parameters exceed the #{limit} limit of 16.") { query_request(body, config, false).query_params }
      end
    end
  end

  context "WHATWG URL §5.1 UTF-8 decoding without BOM removal" do
    it "repairs keys and values after percent decoding and preserves following fields" do
      body = "%FF=%E2%82&title=caf%C3%A9+%2B&bom=%EF%BB%BFok&bad=%C3%28&tail=ok"
      config = Amber::Configuration::ParamsConfig.new
      [form_request(body, config).form_params, query_request(body, config, false).query_params].each do |params|
        params["�"]?.should eq "�"
        params["title"]?.should eq "café +"
        params["bom"]?.should eq "\uFEFFok"
        params["bad"]?.should eq "�("
        params["tail"]?.should eq "ok"
      end
    end

    it "charges all three UTF-8 bytes of a replacement character" do
      edge = limits_with(&.max_value_bytes = 3)
      form_request("a=%FF", edge).form_params["a"]?.should eq "�"
      value_error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
        form_request("a=%FFx", edge).form_params
      end
      value_error.status_code.should eq 400
      value_error.limit_name.should eq "max_value_bytes"
      value_error.message.should eq "Request parameters exceed the max_value_bytes limit of 3."

      key_edge = limits_with(&.max_key_bytes = 3)
      form_request("%FF=a", key_edge).form_params["�"]?.should eq "a"
      key_error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
        form_request("%FFx=a", key_edge).form_params
      end
      key_error.status_code.should eq 400
      key_error.limit_name.should eq "max_key_bytes"
      key_error.message.should eq "Request parameters exceed the max_key_bytes limit of 3."

      expect_allocation_under(4_096_u64, "form replacement decoding") do
        budget_for(edge).parse_form(IO::Memory.new("a=%FF"))
      end
    end
  end

  describe "max_params" do
    config = limits_with(&.max_params = 3)
    at_limit = "a=1&b=2&c=3"
    one_past = "a=1&b=2&c=3&d=4"

    [false, true].each do |uri_parsed|
      it "accepts 3 query pairs and rejects 4 through query_params (URI parsed first: #{uri_parsed})" do
        query_request(at_limit, config, uri_parsed).query_params.size.should eq 3
        expect_limit("max_params", "Request parameters exceed the max_params limit of 3.") { query_request(one_past, config, uri_parsed).query_params }
      end

      it "accepts 3 query pairs and rejects 4 through request.params (URI parsed first: #{uri_parsed})" do
        query_request(at_limit, config, uri_parsed).params["c"]?.should eq "3"
        expect_limit("max_params", "Request parameters exceed the max_params limit of 3.") { query_request(one_past, config, uri_parsed).params["a"]? }
      end
    end

    it "accepts 3 URL-encoded fields and rejects 4 through request.params" do
      form_request(at_limit, config).params.form_params.size.should eq 3
      expect_limit("max_params", "Request parameters exceed the max_params limit of 3.") { form_request(one_past, config).params.form_params }
    end

    it "accepts 3 multipart parts and rejects 4, counting files and fields together" do
      at_limit_parts = [{"a", nil, "1"}, {"b", "b.txt", "2"}, {"c", nil, "3"}]
      fields = parse_multipart(multipart_request(multipart_body(at_limit_parts), config))
      fields.size.should eq 2

      one_past_parts = at_limit_parts + [{"d", nil, "4"}]
      expect_limit("max_params", "Request parameters exceed the max_params limit of 3.") { parse_multipart(multipart_request(multipart_body(one_past_parts), config)) }
    end
  end

  describe "max_key_bytes" do
    config = limits_with(&.max_key_bytes = 16)
    at_limit = "k" * 16
    one_past = "k" * 17

    [false, true].each do |uri_parsed|
      it "accepts a 16-byte query key and rejects a 17-byte one through query_params (URI parsed first: #{uri_parsed})" do
        query_request("#{at_limit}=x", config, uri_parsed).query_params[at_limit]?.should eq "x"
        expect_limit("max_key_bytes", "Request parameters exceed the max_key_bytes limit of 16.") { query_request("#{one_past}=x", config, uri_parsed).query_params }
      end

      it "accepts a 16-byte query key and rejects a 17-byte one through request.params (URI parsed first: #{uri_parsed})" do
        query_request("#{at_limit}=x", config, uri_parsed).params[at_limit]?.should eq "x"
        expect_limit("max_key_bytes", "Request parameters exceed the max_key_bytes limit of 16.") { query_request("#{one_past}=x", config, uri_parsed).params[one_past]? }
      end
    end

    it "accepts a 16-byte URL-encoded key and rejects a 17-byte one through request.params" do
      form_request("#{at_limit}=x", config).params.form_params[at_limit]?.should eq "x"
      expect_limit("max_key_bytes", "Request parameters exceed the max_key_bytes limit of 16.") { form_request("#{one_past}=x", config).params.form_params }
    end

    it "accepts a 16-byte multipart field name and rejects a 17-byte one" do
      parse_multipart(multipart_request(multipart_body([{at_limit, nil, "x"}]), config))[at_limit]?.should eq "x"
      expect_limit("max_key_bytes", "Request parameters exceed the max_key_bytes limit of 16.") do
        parse_multipart(multipart_request(multipart_body([{one_past, nil, "x"}]), config))
      end
    end
  end

  describe "max_value_bytes" do
    config = limits_with(&.max_value_bytes = 16)
    at_limit = "v" * 16
    one_past = "v" * 17

    [false, true].each do |uri_parsed|
      it "accepts a 16-byte query value and rejects a 17-byte one through query_params (URI parsed first: #{uri_parsed})" do
        query_request("a=#{at_limit}", config, uri_parsed).query_params["a"]?.should eq at_limit
        expect_limit("max_value_bytes", "Request parameters exceed the max_value_bytes limit of 16.") { query_request("a=#{one_past}", config, uri_parsed).query_params }
      end

      it "accepts a 16-byte query value and rejects a 17-byte one through request.params (URI parsed first: #{uri_parsed})" do
        query_request("a=#{at_limit}", config, uri_parsed).params["a"]?.should eq at_limit
        expect_limit("max_value_bytes", "Request parameters exceed the max_value_bytes limit of 16.") { query_request("a=#{one_past}", config, uri_parsed).params["a"]? }
      end
    end

    it "accepts a 16-byte URL-encoded value and rejects a 17-byte one through request.params" do
      form_request("a=#{at_limit}", config).params.form_params["a"]?.should eq at_limit
      expect_limit("max_value_bytes", "Request parameters exceed the max_value_bytes limit of 16.") { form_request("a=#{one_past}", config).params.form_params }
    end

    it "accepts a 16-byte multipart field value and rejects a 17-byte one through request.params" do
      multipart_request(multipart_body([{"a", nil, at_limit}]), config).params.multipart_params["a"]?.should eq at_limit
      expect_limit("max_value_bytes", "Request parameters exceed the max_value_bytes limit of 16.") do
        multipart_request(multipart_body([{"a", nil, one_past}]), config).params.multipart_params
      end
    end
  end

  describe "max_nesting_depth" do
    config = limits_with(&.max_nesting_depth = 3)
    at_limit = "a[b][c]"
    one_past = "a[b][c][d]"

    [false, true].each do |uri_parsed|
      it "accepts a 3-level query key and rejects a 4-level one through query_params (URI parsed first: #{uri_parsed})" do
        query_request("#{at_limit}=x", config, uri_parsed).query_params[at_limit]?.should eq "x"
        expect_limit("max_nesting_depth", "Request parameters exceed the max_nesting_depth limit of 3.") { query_request("#{one_past}=x", config, uri_parsed).query_params }
      end
    end

    it "accepts a 3-level query key and rejects a 4-level one through request.params" do
      query_request("#{at_limit}=x", config, false).params[at_limit]?.should eq "x"
      expect_limit("max_nesting_depth", "Request parameters exceed the max_nesting_depth limit of 3.") { query_request("#{one_past}=x", config, false).params[one_past]? }
    end

    it "accepts a 3-level URL-encoded key and rejects a 4-level one through request.params" do
      form_request("#{at_limit}=x", config).params.form_params[at_limit]?.should eq "x"
      expect_limit("max_nesting_depth", "Request parameters exceed the max_nesting_depth limit of 3.") { form_request("#{one_past}=x", config).params.form_params }
    end

    it "accepts a 3-level multipart field name and rejects a 4-level one" do
      parse_multipart(multipart_request(multipart_body([{at_limit, nil, "x"}]), config))[at_limit]?.should eq "x"
      expect_limit("max_nesting_depth", "Request parameters exceed the max_nesting_depth limit of 3.") do
        parse_multipart(multipart_request(multipart_body([{one_past, nil, "x"}]), config))
      end
    end
  end

  # Bracket indices are checked where a schema parse builds arrays, so these
  # go through `ParserRegistry.parse_request`, which reads the query string
  # through `HTTP::Request#query_params` and the form through
  # `request.params`.
  describe "max_array_index" do
    config = limits_with(&.max_array_index = 4)

    [false, true].each do |uri_parsed|
      it "accepts index 4 and rejects index 5 in a schema parse of the query string (URI parsed first: #{uri_parsed})" do
        request = query_request("items[4]=x", config, uri_parsed, QUERY_MEDIA_TYPE)
        Amber::Schema::Parser::ParserRegistry.parse_request(request)["items"].as_a.size.should eq 5

        request = query_request("items[5]=x", config, uri_parsed, QUERY_MEDIA_TYPE)
        expect_schema_limit("max_array_index", "Request parameter array indices must be whole numbers from 0 to 4 (max_array_index).") { Amber::Schema::Parser::ParserRegistry.parse_request(request) }
      end
    end

    it "accepts index 4 and rejects index 5 in a schema parse of a URL-encoded body" do
      Amber::Schema::Parser::ParserRegistry.parse_request(form_request("items[4]=x", config))["items"].as_a.size.should eq 5
      expect_schema_limit("max_array_index", "Request parameter array indices must be whole numbers from 0 to 4 (max_array_index).") do
        Amber::Schema::Parser::ParserRegistry.parse_request(form_request("items[5]=x", config))
      end
    end

    it "accepts index 4 and rejects index 5 in ParamBudget#reserve_array_slot!, with the limit's name" do
      budget_for(config).reserve_array_slot!([] of String?, "4", nil).should eq 4
      expect_limit("max_array_index", "Request parameter array indices must be whole numbers from 0 to 4 (max_array_index).") { budget_for(config).reserve_array_slot!([] of String?, "5", nil) }
    end
  end

  describe "max_array_index_gap" do
    config = limits_with(&.max_array_index_gap = 2)

    [false, true].each do |uri_parsed|
      it "accepts a gap of 2 and rejects a gap of 3 in a schema parse of the query string (URI parsed first: #{uri_parsed})" do
        request = query_request("items[2]=x", config, uri_parsed, QUERY_MEDIA_TYPE)
        Amber::Schema::Parser::ParserRegistry.parse_request(request)["items"].as_a.size.should eq 3

        request = query_request("items[3]=x", config, uri_parsed, QUERY_MEDIA_TYPE)
        expect_schema_limit("max_array_index_gap", "Request parameters exceed the max_array_index_gap limit of 2.") { Amber::Schema::Parser::ParserRegistry.parse_request(request) }
      end
    end

    it "accepts a gap of 2 and rejects a gap of 3 in a schema parse of a URL-encoded body" do
      Amber::Schema::Parser::ParserRegistry.parse_request(form_request("items[2]=x", config))["items"].as_a.size.should eq 3
      expect_schema_limit("max_array_index_gap", "Request parameters exceed the max_array_index_gap limit of 2.") do
        Amber::Schema::Parser::ParserRegistry.parse_request(form_request("items[3]=x", config))
      end
    end

    it "accepts a gap of 2 and rejects a gap of 3 in ParamBudget#reserve_array_slot!, with the limit's name" do
      budget_for(config).reserve_array_slot!([] of String?, "2", nil).should eq 2
      expect_limit("max_array_index_gap", "Request parameters exceed the max_array_index_gap limit of 2.") { budget_for(config).reserve_array_slot!([] of String?, "3", nil) }
    end
  end

  describe "max_array_padding" do
    config = limits_with(&.max_array_padding = 4)
    at_limit = "a[2]=x&b[2]=x"
    one_past = "a[2]=x&b[3]=x"

    [false, true].each do |uri_parsed|
      it "accepts 4 padded entries and rejects 5 in a schema parse of the query string (URI parsed first: #{uri_parsed})" do
        request = query_request(at_limit, config, uri_parsed, QUERY_MEDIA_TYPE)
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
        request.param_budget.padding_used.should eq 4

        request = query_request(one_past, config, uri_parsed, QUERY_MEDIA_TYPE)
        expect_schema_limit("max_array_padding", "Request parameters exceed the max_array_padding limit of 4.") { Amber::Schema::Parser::ParserRegistry.parse_request(request) }
      end
    end

    it "accepts 4 padded entries and rejects 5 in a schema parse of a URL-encoded body" do
      request = form_request(at_limit, config)
      Amber::Schema::Parser::ParserRegistry.parse_request(request)
      request.param_budget.padding_used.should eq 4

      expect_schema_limit("max_array_padding", "Request parameters exceed the max_array_padding limit of 4.") do
        Amber::Schema::Parser::ParserRegistry.parse_request(form_request(one_past, config))
      end
    end

    it "accepts 4 padded entries and rejects 5 in ParamBudget#reserve_array_slot!, with the limit's name" do
      budget = budget_for(config)
      budget.reserve_array_slot!([] of String?, "2", nil)
      budget.reserve_array_slot!([] of String?, "2", nil)
      budget.padding_used.should eq 4

      budget = budget_for(config)
      budget.reserve_array_slot!([] of String?, "2", nil)
      expect_limit("max_array_padding", "Request parameters exceed the max_array_padding limit of 4.") { budget.reserve_array_slot!([] of String?, "3", nil) }
    end
  end

  describe "max_form_body_bytes" do
    it "accepts a zero-byte form without creating parameters" do
      limits = limits_with(&.max_form_body_bytes = 16)
      form_request("", limits).params.form_params.should be_empty
    end

    config = limits_with(&.max_form_body_bytes = 16)
    at_limit = "a=" + "x" * 14
    one_past = "a=" + "x" * 15

    it "checks the exact form body boundary with and without an explicit length" do
      [false, true].each do |declared|
        one_past.bytesize.should eq at_limit.bytesize + 1
        accepted = form_request(at_limit, config)
        set_test_length(accepted, at_limit, declared)
        accepted.params.form_params["a"]?.should eq "x" * 14_u8
        refused = form_request(one_past, config)
        set_test_length(refused, one_past, declared)
        error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { refused.params.form_params["a"]? }
        error.status_code.should eq 400
        error.limit_name.should eq "max_form_body_bytes"
        error.message.should eq "Request parameters exceed the max_form_body_bytes limit of #{at_limit.bytesize}."
      end
    end

    it "accepts a 16-byte URL-encoded body and rejects a 17-byte one through request.params" do
      at_limit.bytesize.should eq 16
      form_request(at_limit, config).params.form_params["a"]?.should eq "x" * 14
      expect_limit("max_form_body_bytes", "Request parameters exceed the max_form_body_bytes limit of 16.") { form_request(one_past, config).params.form_params }
    end

    it "accepts a 16-byte URL-encoded body and rejects a 17-byte one through FormData.parse" do
      request = form_request(at_limit, config)
      Amber::Router::Parsers::FormData.parse(request, request.param_budget)["a"].should eq "x" * 14

      request = form_request(one_past, config)
      expect_limit("max_form_body_bytes", "Request parameters exceed the max_form_body_bytes limit of 16.") { Amber::Router::Parsers::FormData.parse(request, request.param_budget) }
    end

    it "accepts a 16-byte body and rejects a 17-byte one that declares no Content-Length" do
      request = form_request(at_limit, config)
      request.headers.delete("Content-Length")
      request.form_params.try(&.["a"]?).should eq "x" * 14

      request = form_request(one_past, config)
      request.headers.delete("Content-Length")
      expect_limit("max_form_body_bytes", "Request parameters exceed the max_form_body_bytes limit of 16.") { request.form_params }
    end
  end

  describe "max_multipart_body_bytes" do
    context "at the boundary: an RFC 2046 section 5.1.1 epilogue fills the body budget" do
      it "returns the original field before and after the final allowed epilogue byte, with and without Content-Length" do
        body = multipart_body([{"note", nil, "x"}])
        body.should end_with("--#{BOUNDARY}--\r\n")
        maximum = body.bytesize.to_u64 + 2
        config = limits_with(&.max_multipart_body_bytes = maximum)
        [false, true].each do |declared|
          {"", "x", "xy"}.each do |suffix|
            message = body + suffix
            message.bytesize.should be <= maximum
            request = multipart_request(message, config)
            set_test_length(request, message, declared)
            parse_multipart(request)["note"]?.should eq("x")
          end
        end
      end
    end

    context "just past the boundary: an extra byte after the closing delimiter" do
      it "charges the third epilogue byte and keeps the next request independent, with and without Content-Length" do
        body = multipart_body([{"note", nil, "x"}]) + "xy"
        maximum = body.bytesize.to_u64
        config = limits_with(&.max_multipart_body_bytes = maximum)
        [false, true].each do |declared|
          accepted = multipart_request(body, config)
          set_test_length(accepted, body, declared)
          parse_multipart(accepted)["note"]?.should eq("x")
          refused = multipart_request(body + "z", config)
          set_test_length(refused, body + "z", declared)
          error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
            parse_multipart(refused)
          end
          error.status_code.should eq(400)
          error.limit_name.should eq("max_multipart_body_bytes")
          error.limit_value.should eq(maximum)
          error.message.should eq("Request parameters exceed the max_multipart_body_bytes limit of #{maximum}.")
          next_request = multipart_request(body, config)
          set_test_length(next_request, body, declared)
          parse_multipart(next_request)["note"]?.should eq("x")
        end
      end
    end

    at_limit = multipart_body([{"note", nil, "x" * 10}])
    one_past = multipart_body([{"note", nil, "x" * 11}])
    config = limits_with(&.max_multipart_body_bytes = at_limit.bytesize.to_u64)

    it "checks the exact multipart body boundary with and without an explicit length" do
      [false, true].each do |declared|
        one_past.bytesize.should eq at_limit.bytesize + 1
        accepted = multipart_request(at_limit, config)
        set_test_length(accepted, at_limit, declared)
        accepted.params.multipart_params["note"]?.should eq "x" * 10_u8
        refused = multipart_request(one_past, config)
        set_test_length(refused, one_past, declared)
        error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { refused.params.multipart_params["note"]? }
        error.status_code.should eq 400
        error.limit_name.should eq "max_multipart_body_bytes"
        error.message.should eq "Request parameters exceed the max_multipart_body_bytes limit of #{at_limit.bytesize}."
      ensure
        accepted.try(&.delete_uploaded_files)
        refused.try(&.delete_uploaded_files)
      end
    end

    it "accepts a body of exactly the limit and rejects one byte more through Multipart.parse" do
      parse_multipart(multipart_request(at_limit, config))["note"]?.should eq "x" * 10
      expect_limit("max_multipart_body_bytes", "Request parameters exceed the max_multipart_body_bytes limit of #{config.max_multipart_body_bytes}.") { parse_multipart(multipart_request(one_past, config)) }
    end

    it "accepts a body of exactly the limit and rejects one byte more through request.params" do
      request = multipart_request(at_limit, config)
      request.params.multipart_params["note"]?.should eq "x" * 10
      request.delete_uploaded_files

      expect_limit("max_multipart_body_bytes", "Request parameters exceed the max_multipart_body_bytes limit of #{config.max_multipart_body_bytes}.") { multipart_request(one_past, config).params.multipart_params }
    end

    it "accepts and rejects the same way when the body declares its Content-Length" do
      parse_multipart(multipart_request(at_limit, config, content_length: true))["note"]?.should eq "x" * 10
      expect_limit("max_multipart_body_bytes", "Request parameters exceed the max_multipart_body_bytes limit of #{config.max_multipart_body_bytes}.") do
        parse_multipart(multipart_request(one_past, config, content_length: true))
      end
    end
  end

  describe "a declared Content-Length against max_multipart_body_bytes" do
    config = limits_with(&.max_multipart_body_bytes = 64_i64)

    it "keeps a POST that declares the limit and refuses one byte more, both unread" do
      {0_u8, 1_u8}.each do |over|
        body = ReadCountingBody.new
        headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=a", "Content-Length" => (64 + over).to_s}
        request = HTTP::Request.new("POST", "/", headers, body)
        request.param_budget = Amber::Router::Parsers::ParamBudget.new(config)
        if over == 0
          request.enforce_form_body_limit
        else
          error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { request.enforce_form_body_limit }
          error.limit_name.should eq "max_multipart_body_bytes"
          error.message.should eq "Request parameters exceed the max_multipart_body_bytes limit of 64."
        end
        body.read_count.should eq 0
      end
    end
  end

  describe "max_file_bytes" do
    config = limits_with(&.max_file_bytes = 16)

    it "accepts a 16-byte upload and rejects a 17-byte one through Multipart.parse" do
      request = multipart_request(multipart_body([{"doc", "a.txt", "f" * 16}]), config)
      _fields, files, _body_copy = Amber::Router::Parsers::Multipart.parse(request, request.param_budget)
      upload = files["doc"]
      upload.file.gets_to_end.should eq "f" * 16
      upload.delete_tempfile

      request = multipart_request(multipart_body([{"doc", "a.txt", "f" * 17}]), config)
      expect_limit("max_file_bytes", "Request parameters exceed the max_file_bytes limit of 16.") { parse_multipart(request) }
    end

    it "accepts a 16-byte upload and rejects a 17-byte one through request.params" do
      request = multipart_request(multipart_body([{"doc", "a.txt", "f" * 16}]), config)
      request.params.files["doc"].file.gets_to_end.should eq "f" * 16
      request.delete_uploaded_files

      request = multipart_request(multipart_body([{"doc", "a.txt", "f" * 17}]), config)
      expect_limit("max_file_bytes", "Request parameters exceed the max_file_bytes limit of 16.") { request.params.files }
    end
  end

  describe "max_part_header_bytes" do
    at_limit_name = "n" * 8
    one_past_name = "n" * 9
    config = limits_with(&.max_part_header_bytes = first_part_header_bytes(at_limit_name))

    it "accepts a part whose boundary line and headers fill the limit and rejects one byte more" do
      first_part_header_bytes(one_past_name).should eq config.max_part_header_bytes + 1
      parse_multipart(multipart_request(multipart_body([{at_limit_name, nil, "x"}]), config))[at_limit_name]?.should eq "x"
      expect_limit("max_part_header_bytes", "Request parameters exceed the max_part_header_bytes limit of #{config.max_part_header_bytes}.") do
        parse_multipart(multipart_request(multipart_body([{one_past_name, nil, "x"}]), config))
      end
    end

    it "accepts and rejects the same way through request.params" do
      multipart_request(multipart_body([{at_limit_name, nil, "x"}]), config).params.multipart_params[at_limit_name]?.should eq "x"
      expect_limit("max_part_header_bytes", "Request parameters exceed the max_part_header_bytes limit of #{config.max_part_header_bytes}.") do
        multipart_request(multipart_body([{one_past_name, nil, "x"}]), config).params.multipart_params
      end
    end
  end

  describe "max_document_body_bytes" do
    config = limits_with(&.max_document_body_bytes = 16)
    json_at_limit = %({"a":"12345678"})
    json_one_past = %({"a":"123456789"})

    it "checks the exact document body boundary with and without an explicit length" do
      [false, true].each do |declared|
        json_one_past.bytesize.should eq json_at_limit.bytesize + 1
        accepted = json_request(json_at_limit, config)
        set_test_length(accepted, json_at_limit, declared)
        accepted.params["a"]?.should eq "12345678"
        refused = json_request(json_one_past, config)
        set_test_length(refused, json_one_past, declared)
        error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { refused.params["a"]? }
        error.status_code.should eq 400
        error.limit_name.should eq "max_document_body_bytes"
        error.message.should eq "Request parameters exceed the max_document_body_bytes limit of #{json_at_limit.bytesize}."
      end
    end

    it "applies the exact document limit without Content-Length (RFC 9110 section 15.5.14)" do
      accepted = json_request(json_at_limit, config)
      accepted.headers.delete("Content-Length")
      accepted.params["a"]?.should eq "12345678"
      refused = json_request(json_one_past, config)
      refused.headers.delete("Content-Length")
      error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) { refused.params["a"]? }
      error.status_code.should eq 400
      error.message.should eq "Request parameters exceed the max_document_body_bytes limit of 16."
    end

    it "accepts a 16-byte JSON body and rejects a 17-byte one through ParserRegistry.parse_request" do
      json_at_limit.bytesize.should eq 16
      json_one_past.bytesize.should eq 17
      Amber::Schema::Parser::ParserRegistry.parse_request(json_request(json_at_limit, config))["a"].as_s.should eq "12345678"
      expect_schema_limit("max_document_body_bytes", "Request parameters exceed the max_document_body_bytes limit of 16.") do
        Amber::Schema::Parser::ParserRegistry.parse_request(json_request(json_one_past, config))
      end
    end

    it "accepts a 16-byte JSON body and rejects a 17-byte one through request.params" do
      json_request(json_at_limit, config).params["a"]?.should eq "12345678"
      expect_limit("max_document_body_bytes", "Request parameters exceed the max_document_body_bytes limit of 16.") { json_request(json_one_past, config).params["a"]? }
    end

    it "accepts a 16-byte CBOR body and rejects a 17-byte one through ParserRegistry.parse_request" do
      # A one-entry map: 0xA1, the key "t" (2 bytes), then a text value whose
      # 1-byte header carries its length.
      cbor_at_limit = Amber::Schema::CBOR.encode({"t" => JSON::Any.new("c" * 12)})
      cbor_one_past = Amber::Schema::CBOR.encode({"t" => JSON::Any.new("c" * 13)})
      cbor_at_limit.size.should eq 16
      cbor_one_past.size.should eq 17

      Amber::Schema::Parser::ParserRegistry.parse_request(cbor_request(cbor_at_limit, config))["t"].as_s.should eq "c" * 12
      error = expect_raises(Amber::Schema::RequestParseError) do
        Amber::Schema::Parser::ParserRegistry.parse_request(cbor_request(cbor_one_past, config))
      end
      error.http_status.should eq 400
      error.code.should eq "parameter_limit_exceeded"
      error.message.should eq "Request parameters exceed the max_document_body_bytes limit of 16."
    end

    it "distinguishes the one-byte empty map from a missing CBOR body" do
      Amber::Schema::CBOR.decode_object(Bytes[0xa0], 1).should be_empty
      error = expect_raises(Amber::Schema::CBOR::DecodeError) do
        Amber::Schema::CBOR.decode_object(Bytes.empty, 1)
      end
      error.message.should eq("Invalid CBOR: unexpected end of input")
      error.http_status.should eq(400)
    end

    it "accepts a 16-byte CBOR body and rejects a 17-byte one in the decoder, with the limit's name" do
      cbor_at_limit = Amber::Schema::CBOR.encode({"t" => JSON::Any.new("c" * 12)})
      cbor_one_past = Amber::Schema::CBOR.encode({"t" => JSON::Any.new("c" * 13)})

      Amber::Schema::CBOR.decode_object(IO::Memory.new(cbor_at_limit), 16)["t"].as_s.should eq "c" * 12
      error = expect_raises(Amber::Exceptions::ParameterLimitExceeded) do
        Amber::Schema::CBOR.decode_object(IO::Memory.new(cbor_one_past), 16)
      end
      error.status_code.should eq 400
      error.limit_name.should eq "max_document_body_bytes"
      error.message.should eq "Request parameters exceed the max_document_body_bytes limit of 16."
    end
  end

  # `ParamBudget#read_bounded` reads through an 8,192-byte scratch buffer and
  # returns a body shorter than the buffer straight from it, so the limits
  # around that size cover both the direct return and the gathered path.
  describe "ParamBudget#read_bounded around its 8,192-byte scratch buffer" do
    budget = budget_for(Amber::Configuration::ParamsConfig.new)

    {8_191_u32, 8_192_u32, 8_193_u32}.each do |limit|
      {"one read" => nil, "1,000-byte reads" => 1_000}.each do |delivery, step|
        it "accepts #{limit} bytes and rejects #{limit + 1} with the limit at #{limit} (#{delivery})" do
          at_limit = "r" * limit
          one_past = "r" * (limit + 1)
          source = ->(body : String) do
            memory = IO::Memory.new(body)
            step ? TrickleIO.new(memory, step).as(IO) : memory.as(IO)
          end

          budget.read_bounded(source.call(at_limit), limit, "max_document_body_bytes").should eq at_limit
          expect_limit("max_document_body_bytes", "Request parameters exceed the max_document_body_bytes limit of #{limit}.") do
            budget.read_bounded(source.call(one_past), limit, "max_document_body_bytes")
          end
        end
      end
    end

    it "accepts 8,192 bytes and rejects 8,193 through a JSON request with max_document_body_bytes at 8,192" do
      config = limits_with(&.max_document_body_bytes = 8_192)
      at_limit = %({"a":"#{"j" * 8_184}"})
      one_past = %({"a":"#{"j" * 8_185}"})
      at_limit.bytesize.should eq 8_192

      Amber::Schema::Parser::ParserRegistry.parse_request(json_request(at_limit, config))["a"].as_s.bytesize.should eq 8_184
      expect_schema_limit("max_document_body_bytes", "Request parameters exceed the max_document_body_bytes limit of 8192.") do
        Amber::Schema::Parser::ParserRegistry.parse_request(json_request(one_past, config))
      end
    end
  end

  describe "max_websocket_message_bytes" do
    config = limits_with(&.max_websocket_message_bytes = 125)

    it "delivers a 125-byte message and closes with 1009 for a 126-byte one" do
      messages, reply = serve(client_frames("w" * 125, 1_024), config.max_websocket_message_bytes)
      messages.should eq ["w" * 125]
      reply.size.should eq 0

      messages, reply = serve(client_frames("w" * 126, 1_024), config.max_websocket_message_bytes)
      messages.should be_empty
      close_code(reply).should eq 1009
    end

    it "counts a fragmented message across its frames: 125 bytes delivered, 126 closed with 1009" do
      messages, reply = serve(client_frames("w" * 125, 25), config.max_websocket_message_bytes)
      messages.should eq ["w" * 125]
      reply.size.should eq 0

      messages, reply = serve(client_frames("w" * 126, 25), config.max_websocket_message_bytes)
      messages.should be_empty
      close_code(reply).should eq 1009
    end
  end

  # Not a rejection limit: a multipart body whose declared length is within
  # `max_multipart_restore_bytes` is copied so `request.body` can be read
  # again; a longer one is parsed as it streams and stays drained.
  describe "max_multipart_restore_bytes" do
    at_limit = multipart_body([{"note", nil, "x" * 10}])
    one_past = multipart_body([{"note", nil, "x" * 11}])
    config = limits_with(&.max_multipart_restore_bytes = at_limit.bytesize.to_u64)

    it "restores a body of exactly the limit and leaves a body one byte longer drained" do
      request = multipart_request(at_limit, config, content_length: true)
      fields, files, body_copy = Amber::Router::Parsers::Multipart.parse(request, request.param_budget)
      fields["note"]?.should eq "x" * 10
      request.body.as(IO).gets_to_end.should eq at_limit
      body_copy.should_not be_nil
      Amber::Router::File.discard(body_copy) if body_copy
      files.each_value(&.delete_tempfile)

      request = multipart_request(one_past, config, content_length: true)
      fields, files, body_copy = Amber::Router::Parsers::Multipart.parse(request, request.param_budget)
      fields["note"]?.should eq "x" * 11
      body_copy.should be_nil
      request.body.as(IO).gets_to_end.should be_empty
      files.each_value(&.delete_tempfile)
    end
  end
end

# The names in the upload directory, where every upload of a request is kept.
private def list_of_upload_names : Array(String)
  Dir.children(Amber::Router::File.upload_directory).sort!
end

describe "max_form_body_bytes on the query string alone" do
  config = limits_with(&.max_form_body_bytes = 16)
  at_limit = "a=%41bcdefghijkl"
  one_past = "a=%41bcdefghijklm"

  [false, true].each do |uri_parsed|
    context "at the boundary: 16 raw query bytes (URI parsed first: #{uri_parsed})" do
      it "reads the decoded pair" do
        at_limit.bytesize.should eq 16
        request = query_request(at_limit, config, uri_parsed)
        request.query_params.to_a.should eq [{"a", "Abcdefghijkl"}]
        request.params["a"]?.should eq "Abcdefghijkl"
      end
    end

    context "just past the boundary: 17 raw query bytes (URI parsed first: #{uri_parsed})" do
      it "refuses the query on every read" do
        one_past.bytesize.should eq 17
        request = query_request(one_past, config, uri_parsed)
        2.times do
          expect_limit("max_form_body_bytes", "Request parameters exceed the max_form_body_bytes limit of 16.") { request.query_params }
          expect_limit("max_form_body_bytes", "Request parameters exceed the max_form_body_bytes limit of 16.") { request.params["a"]? }
        end
      end
    end
  end

  it "reads no pairs from a request without a query" do
    request = HTTP::Request.new("GET", "/")
    request.param_budget = budget_for(config)
    request.query_params.to_a.should be_empty
    request.params["a"]?.should be_nil
  end
end

describe "max_value_bytes and max_file_bytes on one multipart body" do
  config = limits_with do |limits|
    limits.max_value_bytes = 16
    limits.max_file_bytes = 17_i64
  end

  context "at the boundary: a 16-byte field and a 17-byte file" do
    it "reads both and deletes the file with the request" do
      list_of_names_before = list_of_upload_names
      request = multipart_request(multipart_body([{"doc", "a.txt", "f" * 17}, {"note", nil, "v" * 16}]), config)
      request.params.multipart_params.should eq({"note" => "v" * 16})
      request.params.files["doc"].file.gets_to_end.should eq "f" * 17
      request.delete_uploaded_files
      list_of_upload_names.should eq list_of_names_before
    end
  end

  {
    "a 17-byte field" => {"max_value_bytes", 16, {"note", nil, "v" * 17}},
    "an 18-byte file" => {"max_file_bytes", 17, {"more", "b.txt", "f" * 18}},
  }.each do |description, (limit_name, limit, refused_part)|
    context "just past the boundary: #{description} after a 17-byte file" do
      it "names #{limit_name} and deletes the file it had stored" do
        list_of_names_before = list_of_upload_names
        list_of_parts = [{"doc", "a.txt", "f" * 17}] of Tuple(String, String?, String)
        request = multipart_request(multipart_body(list_of_parts << refused_part), config)
        expect_limit(limit_name, "Request parameters exceed the #{limit_name} limit of #{limit}.") { request.params.files }
        list_of_upload_names.should eq list_of_names_before
      end
    end
  end
end

# A file part, then a field named *second_name*. *preamble* stands before the
# first boundary and *padding* between that boundary and its line end.
private def two_part_body(preamble : String, padding : String, second_name : String) : String
  "#{preamble}--#{BOUNDARY}#{padding}\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"a.txt\"\r\n\r\nfile\r\n" \
  "--#{BOUNDARY}\r\nContent-Disposition: form-data; name=\"#{second_name}\"\r\n\r\nvalue\r\n--#{BOUNDARY}--\r\n"
end

describe "what max_part_header_bytes counts (RFC 2046 section 5.1.1)" do
  # The first part's boundary line and headers, and 8 bytes more. Behind the
  # first part, counting starts after the boundary, which ends that part's body.
  limit = "--#{BOUNDARY}\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"a.txt\"\r\n\r\n".bytesize + 8
  longest_second_name = "n" * (limit - "\r\nContent-Disposition: form-data; name=\"\"\r\n\r\n".bytesize)
  config = limits_with(&.max_part_header_bytes = limit.to_u32)

  it "accepts the body without a preamble, padding or a long name" do
    request = multipart_request(two_part_body("", "", "n"), config)
    request.params.multipart_params.should eq({"n" => "value"})
    request.delete_uploaded_files
  end

  {
    "the preamble"             => { {"123456\r\n", "", "n"}, {"1234567\r\n", "", "n"} },
    "the transport padding"    => { {"", " \t" * 4, "n"}, {"", " \t" * 4 + " ", "n"} },
    "the second part's header" => { {"", "", longest_second_name}, {"", "", longest_second_name + "n"} },
  }.each do |counted, (at_limit, one_past)|
    context "at the boundary: #{counted} fills the limit" do
      it "reads the field and the file" do
        request = multipart_request(two_part_body(*at_limit), config)
        request.params.multipart_params.should eq({at_limit.last => "value"})
        request.params.files["doc"].file.gets_to_end.should eq "file"
        request.delete_uploaded_files
      end
    end

    context "just past the boundary: #{counted} is one byte longer" do
      it "names max_part_header_bytes and keeps no file" do
        two_part_body(*one_past).bytesize.should eq two_part_body(*at_limit).bytesize + 1
        list_of_names_before = list_of_upload_names
        request = multipart_request(two_part_body(*one_past), config)
        expect_limit("max_part_header_bytes", "Request parameters exceed the max_part_header_bytes limit of #{limit}.") { request.params.files }
        list_of_upload_names.should eq list_of_names_before
      end
    end
  end
end
