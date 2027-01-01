require "../../spec_helper"
require "../../support/plain_log"
require "log/spec"
require "beryl"
require "compress/deflate"
require "compress/gzip"
require "compress/zip"
require "compress/zlib"

# A folder that does not exist: storing an upload there fails, as on a server
# whose disk or permissions are broken.
private MISSING_DIRECTORY = "/srv/private-app/secret-dir"

private PUBLIC_MESSAGE = "The server could not answer this request."

struct Amber::Router::File
  class_property upload_directory_of_the_spec : String?

  def self.upload_directory : String
    @@upload_directory_of_the_spec || previous_def
  end
end

# The error class of Crystal's `require "xml"`, which Amber's specs leave out
# because it links libxml2.
module XML
  class Error < Exception
    getter line_number : Int32

    def initialize(message : String, @line_number : Int32)
      super(message)
    end
  end
end

# As `crystal-db` names the error that its drivers inherit from.
module DB
  class ErrorOfTheBodyFaultSpec < Exception
  end
end

private class ShopStoreError < DB::ErrorOfTheBodyFaultSpec
end

private class ErrorOfAParserLibrary < Exception
end

# A subclass of each class whose exceptions the client's bytes cause.
private class MalformedBodyErrorOfTheApplication < Amber::Schema::MalformedBodyError
end

private class RequestParseErrorOfTheApplication < Amber::Schema::RequestParseError
end

private class BadRequestOfTheApplication < Amber::Exceptions::BadRequest
end

private class JSONParseErrorOfALibrary < JSON::ParseException
end

private class XMLErrorOfALibrary < XML::Error
end

private class MultipartErrorOfALibrary < MIME::Multipart::Error
end

private class FormDataErrorOfALibrary < HTTP::FormData::Error
end

private class GzipErrorOfALibrary < Compress::Gzip::Error
end

private class ZlibErrorOfALibrary < Compress::Zlib::Error
end

private class DeflateErrorOfALibrary < Compress::Deflate::Error
  def initialize(@message : String)
  end
end

# And one of each class that is a fault of the server.
private class KeyServiceError < Amber::Schema::COSE::KeyProviderError
end

private class NilErrorOfTheApplication < NilAssertionError
end

private class IOErrorOfTheApplication < IO::Error
end

private class EarlyEndOfAnotherStream < IO::EOFError
end

private class ByteSequenceErrorOfALibrary < InvalidByteSequenceError
end

private class RuleTableError < Amber::Schema::SchemaDefinitionError
end

# What reading a body over HTTPS raises when the connection breaks.
private def broken_tls_connection : Beryl::TLS::ConnectionFailed
  Beryl::TLS::ConnectionFailed.new(Beryl::TLS::Error.new("secret"))
end

# What reading broken deflate data raises. Standard Crystal builds this error
# from zlib's own state, so the spec takes it from a read that fails.
private def broken_deflate_data : Compress::Deflate::Error
  Compress::Deflate::Reader.open(IO::Memory.new(Bytes[0xff, 0xff]), &.gets_to_end)
  raise "The broken deflate data was read"
rescue error : Compress::Deflate::Error
  error
end

# A request body that cannot be peeked and hands out three bytes at a time.
private class BodyWithoutPeek < IO
  def initialize(text : String)
    @text = IO::Memory.new(text)
  end

  def read(slice : Bytes) : Int32
    @text.read(slice[0, Math.min(slice.size, 3)])
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("read-only")
  end
end

# A request body that hands out *text* and then raises *exception*.
private class BodyThatFails < IO
  def initialize(text : String, @exception : Exception)
    @text = IO::Memory.new(text)
  end

  def read(slice : Bytes) : Int32
    count = @text.read(slice)
    raise @exception if count == 0
    count
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("read-only")
  end
end

struct BodyFaultFields
  include JSON::Serializable
  include Amber::Schema::CBOR::Serializable

  getter pet_name : String
end

private class BodyFaultSchema < Amber::Schema::Definition
  content_type "application/json", "multipart/form-data", "application/x-www-form-urlencoded", "application/cbor", "application/cose", "application/x-body-fault"
  field :pet_name, String
  field :tag, String, pattern: "^[^0-9]*$"
end

class BodyFaultController < Amber::Controller::Base
  schema :create, BodyFaultSchema

  def create
    "created"
  end

  def read_params
    "read #{params["pet_name"]?}"
  end

  def read_json
    params.json_as(BodyFaultFields).pet_name
  end

  def read_typed_cbor
    body = request.body || raise "no body"
    Amber::Schema::CBOR.decode_typed(BodyFaultFields, body).pet_name
  end
end

private def multipart_body : String
  "--b\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"pet.txt\"\r\n\r\nhello\r\n--b--\r\n"
end

private def bad_chunks : HTTP::ChunkedContent
  HTTP::ChunkedContent.new(IO::Memory.new("zz\r\nabc\r\n0\r\n\r\n"))
end

private def answer(path : String, content_type : String, body : IO, content_length : Int32? = nil) : HTTP::Client::Response
  Amber::Server.router.draw :body_fault do
    post "/body-fault/schema", BodyFaultController, :create
    post "/body-fault/params", BodyFaultController, :read_params
    post "/body-fault/json", BodyFaultController, :read_json
    post "/body-fault/cbor", BodyFaultController, :read_typed_cbor
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build(:body_fault) { plug Amber::Pipe::Error.new }
  pipeline.prepare_pipelines
  request = HTTP::Request.new("POST", path, HTTP::Headers{"Content-Type" => content_type, "Accept" => "application/json"}, body)
  request.headers.delete("Content-Length")
  request.headers["Content-Length"] = content_length.to_s if content_length
  PlainLog.request(pipeline, request)
end

# A JSON body that is refused in memory and streamed: 400 with Amber's text,
# and nothing in the error log.
private def expect_invalid_json(path : String, text : String) : Nil
  {IO::Memory.new(text), HTTP::UnknownLengthContent.new(IO::Memory.new(text)), BodyWithoutPeek.new(text)}.each do |body|
    ::Log.capture("error", :error) do |logs|
      response = answer(path, "application/json", body, body.is_a?(IO::Memory) ? text.bytesize : nil)
      response.status_code.should eq 400
      response.body.should contain("Invalid JSON request")
      logs.empty
    end
  end
end

private def request_id_in(text : String) : String
  text[/[0-9a-f]{32}/]? || fail("no request id in #{text.inspect}")
end

private def with_parser(parser : IO -> Hash(String, JSON::Any), &) : Nil
  Amber::Schema::Parser::ParserRegistry.register_body_parser("application/x-body-fault", &parser)
  yield
ensure
  Amber::Schema::Parser::ParserRegistry.request_body_parsers.delete("application/x-body-fault")
end

private def described(exception : Exception) : String
  text = exception.class.name
  text += " without a message" unless exception.message
  cause = exception.cause
  cause ? "#{text} caused by #{cause.class}" : text
end

# Runs the block, whose answer must be a 400 with *text* and an id. The log
# must hold the reason first, under that id, and *exception* itself when one is
# given.
private def expect_refusal(exception : Exception?, text : String, & : -> HTTP::Client::Response) : Nil
  ::Log.capture("error", :debug) do |logs|
    response = yield
    response.status_code.should eq 400
    id = request_id_in(response.body)
    response.body.should contain("#{text} (request ID #{id})")
    response.body.should_not contain("secret")
    logs.next(:warn, "#{text} - Request ID: #{id}")
    exception ? logs.entry.exception.should(be(exception)) : logs.entry.exception.should_not(be_nil)
  end
end

# The same for a 500 with the fixed text, logged once.
private def expect_server_fault(exception : Exception, path : String, & : -> HTTP::Client::Response) : Nil
  ::Log.capture("error", :debug) do |logs|
    response = yield
    response.status_code.should eq 500
    id = request_id_in(response.body)
    response.body.should eq %({"error":"#{PUBLIC_MESSAGE}","request_id":"#{id}"})
    logs.check(:error, "Error 500 - POST #{path} - Request ID: #{id}")
    logs.entry.exception.should be exception
    logs.empty
  end
end

# Reads the whole body as a library does that puts an error of its own around
# any it meets, and then rejects what it read.
private def parse_with_a_library_that_wraps(body : IO) : Hash(String, JSON::Any)
  begin
    body.gets_to_end
  rescue ex
    raise ErrorOfAParserLibrary.new("secret", cause: ex)
  end
  {} of String => JSON::Any
end

private def gzip_of(text : String) : IO::Memory
  compressed = IO::Memory.new
  Compress::Gzip::Writer.open(compressed, &.<<(text))
  compressed.rewind
end

# Valid up to the checksum in the last eight bytes.
private def corrupt_gzip_of(text : String) : IO::Memory
  bytes = gzip_of(text).to_slice
  bytes[-8] ^= 0xff_u8
  IO::Memory.new(bytes)
end

# Text in Latin-1, where the byte 0xE9 is an accented letter.
private LATIN_1_TEXT = %({"pet_name":"Ren\xE9e"})

# As `JSON.parse(body)` in a registered parser, and the typed reader.
private LIST_OF_JSON_PARSERS = {
  "JSON.parse(body)"     => ->(body : IO) : Hash(String, JSON::Any) { JSON.parse(body).as_h },
  "Type.from_json(body)" => ->(body : IO) : Hash(String, JSON::Any) { {"pet_name" => JSON::Any.new(BodyFaultFields.from_json(body).pet_name)} },
}

private def uploaded_file_names : Array(String)
  Dir.children(Amber::Router::File.upload_directory).sort!
end

describe "a request body that cannot be stored, read or parsed" do
  around_each do |example|
    key_provider = Amber::Schema::COSE::Configuration.key_provider
    Amber::Schema::COSE.configure(Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "spec-key"))
    example.run
  ensure
    Amber::Schema::COSE::Configuration.key_provider = key_provider
  end

  describe "an upload while the upload directory cannot be written" do
    before_each { Amber::Router::File.upload_directory_of_the_spec = MISSING_DIRECTORY }
    after_each { Amber::Router::File.upload_directory_of_the_spec = nil }

    {"/body-fault/schema", "/body-fault/params"}.each do |path|
      it "answers 500 with the fixed text at #{path} for a body of unknown length, and logs the failure" do
        ::Log.capture("error", :debug) do |logs|
          response = answer(path, "multipart/form-data; boundary=b", HTTP::UnknownLengthContent.new(IO::Memory.new(multipart_body)))
          response.status_code.should eq 500
          response.body.should eq %({"error":"#{PUBLIC_MESSAGE}","request_id":"#{request_id_in(response.body)}"})
          logs.check(:error, "Error 500 - POST #{path} - Request ID: #{request_id_in(response.body)}")
          logs.entry.exception.should be_a(::File::Error)
          logs.empty
        end
      end

      it "answers the same at #{path} for a body with a Content-Length, which routing reads before any pipe" do
        ::Log.capture("error", :debug) do |logs|
          response = answer(path, "multipart/form-data; boundary=b", IO::Memory.new(multipart_body), multipart_body.bytesize)
          response.status_code.should eq 500
          response.body.should eq %({"error":"#{PUBLIC_MESSAGE}","request_id":"#{request_id_in(response.body)}"})
          logs.check(:error, "Error 500 - POST #{path} - Request ID: #{request_id_in(response.body)}")
          logs.entry.exception.should be_a(::File::Error)
          logs.empty
        end
      end
    end
  end

  describe "an upload while the upload directory can be written" do
    it "accepts it" do
      answer("/body-fault/params", "multipart/form-data; boundary=b", HTTP::UnknownLengthContent.new(IO::Memory.new(multipart_body))).status_code.should eq 200
    end
  end

  it "raises an IO::Error of the code that stores a part as it is" do
    request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=b"}, multipart_body)
    expect_raises(IO::Error, "No space left on device") do
      Amber::Router::Parsers::Multipart.each_part(request, Amber.settings.params) { raise IO::Error.new("No space left on device") }
    end
  end

  # Only what Amber reads itself is judged by the rule: the framing and the
  # headers of each part, and a read of the body that fails.
  describe "a block that reads the parts and raises an error of its own" do
    {
      JSON::ParseException.new("secret", 1, 2), ArgumentError.new("secret"), InvalidByteSequenceError.new("secret"), MIME::Multipart::Error.new("secret"),
      Compress::Gzip::Error.new("secret"), Amber::Schema::MalformedBodyError.new("secret"), KeyError.new("secret"),
    }.each do |exception|
      it "gets #{described(exception)} back as it is, before and after it read the part, and nothing is logged" do
        {true, false}.each do |reads_the_part|
          request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=b"}, multipart_body)
          ::Log.capture("error", :debug) do |logs|
            error = expect_raises(Exception) do
              Amber::Router::Parsers::Multipart.each_part(request, Amber.settings.params) do |part|
                part.body.gets_to_end if reads_the_part
                raise exception
              end
            end
            error.should be exception
            logs.empty
          end
        end
      end
    end
  end

  # A body that cannot be peeked, as one over HTTP/2, takes another way
  # through the standard library's reader.
  describe "a part header that is not UTF-8" do
    {"name" => "--b\r\nContent-Disposition: form-data; name=\"a\"\r\nX\xE9y: z\r\n\r\nv\r\n--b--\r\n", "end" => "--b\r\n\xE9"}.each do |place, text|
      {"/body-fault/schema", "/body-fault/params"}.each do |path|
        it "answers 400 for the byte in the #{place} at #{path}, whether the body can be peeked or not" do
          {IO::Memory.new(text), BodyWithoutPeek.new(text)}.each do |body|
            expect_refusal(nil, "The multipart body is malformed") { answer(path, "multipart/form-data; boundary=b", body) }
          end
        end
      end
    end
  end

  # RFC 8259 allows the byte zero nowhere; only its escape stands in a string.
  describe "a JSON body with a raw NUL or without a value" do
    {
      "NUL first"                  => %(\0{"pet_name":"Rex"}),
      "NUL after white space"      => %( \n\0{"pet_name":"Rex"}),
      "NUL inside a string"        => %({"pet_name":"R\0ex"}),
      "NUL inside a key"           => %({"pet\0_name":"Rex"}),
      "NUL inside a number"        => %({"pet_name":"Rex","age":1\0002}),
      "NUL between tokens"         => %({"pet_name"\0:"Rex"}),
      "NUL after the document"     => %({"pet_name":"Rex"}\0),
      "NUL and more after it"      => %({"pet_name":"Rex"}\0{}),
      "NUL after a plain value"    => "1\0",
      "NUL after white space only" => " \0",
      "NUL as the only byte"       => "\0",
      "white space only"           => " \r\n\t",
    }.each do |description, text|
      {"/body-fault/schema", "/body-fault/params", "/body-fault/json"}.each do |path|
        it "answers 400 at #{path} for #{description}, in memory and streamed" do
          expect_invalid_json(path, text)
        end
      end
    end

    {"/body-fault/schema" => "created", "/body-fault/params" => "read a\0b", "/body-fault/json" => "a\0b"}.each do |path, text|
      it "accepts the escape of a NUL in a string at #{path}, and white space around the document" do
        body = %( {"pet_name":"a\\u0000b"}\n)
        {IO::Memory.new(body), BodyWithoutPeek.new(body)}.each do |io|
          response = answer(path, "application/json", io)
          {response.status_code, response.body}.should eq({200, text})
        end
      end
    end
  end

  # RFC 8259 section 8.1: JSON between systems is UTF-8.
  describe "a JSON body that is not UTF-8" do
    {
      "in a string"                       => LATIN_1_TEXT,
      "in a key"                          => %({"pet\xE9_name":"Rex"}),
      "in a field with a pattern"         => %({"tag":"\xE9"}),
      "in a list inside another member"   => %({"pet_name":"Rex","list":[{"a":"\xE9"}]}),
      "that starts a character cut short" => %({"pet_name":"Ren\xC3"}),
      "sequence of a surrogate"           => %({"pet_name":"\xED\xA0\x80"}),
      "between tokens"                    => %({"pet_name":\xE9"Rex"}),
      "after the document"                => %({"pet_name":"Rex"}\xE9),
      "as the only byte"                  => "\xE9",
    }.each do |description, text|
      {"/body-fault/schema", "/body-fault/params", "/body-fault/json"}.each do |path|
        it "refuses an invalid byte #{description} at #{path} with 400, in memory and streamed" do
          expect_invalid_json(path, text)
        end
      end
    end

    # Amber reads a body in blocks of 8,192 bytes.
    {"\u00E9", "\u20AC", "\u{1F600}"}.each do |character|
      it "accepts a character of #{character.bytesize} bytes that the edge of a block cuts at any place" do
        (1..character.bytesize).each do |bytes_before_the_edge|
          start = %({"tag":")
          text = "#{start}#{"a" * (8_192 - start.bytesize - bytes_before_the_edge)}#{character}\"}"
          text.byte_index(character).should eq(8_192 - bytes_before_the_edge)
          {IO::Memory.new(text), HTTP::UnknownLengthContent.new(IO::Memory.new(text)), BodyWithoutPeek.new(text)}.each do |body|
            response = answer("/body-fault/schema", "application/json", body)
            {response.status_code, response.body}.should eq({200, "created"})
          end
        end
      end
    end

    it "judges the largest allowed body to its last character, and refuses one byte more by the limit" do
      limit = Amber.settings.params.max_document_body_bytes
      start = %({"pet_name":")
      largest = "#{start}#{"a" * (limit - start.bytesize - 4)}\u00E9\"}"
      largest.bytesize.should eq limit
      expect_invalid_json("/body-fault/schema", largest.sub("\u00E9", "a\xE9"))
      {IO::Memory.new(largest), HTTP::UnknownLengthContent.new(IO::Memory.new(largest))}.each do |body|
        answer("/body-fault/schema", "application/json", body).status_code.should eq 200
      end
      {IO::Memory.new("#{largest} "), HTTP::UnknownLengthContent.new(IO::Memory.new("#{largest} "))}.each do |body|
        response = answer("/body-fault/schema", "application/json", body)
        response.status_code.should eq 400
        response.body.should contain("parameter_limit_exceeded")
      end
    end
  end

  describe "a body with broken chunks, which is the client's fault" do
    {
      "application/json", "multipart/form-data; boundary=b", "application/x-www-form-urlencoded",
      "application/x-www-form-urlencoded; charset=windows-1252", "application/cbor", "application/cose",
    }.each do |content_type|
      it "answers 400 with Amber's text for #{content_type}, and logs the reason with the id" do
        ::Log.capture("error", :debug) do |logs|
          response = answer("/body-fault/schema", content_type, bad_chunks)
          response.status_code.should eq 400
          response.body.should contain("The request body could not be read (request ID ")
          response.body.should_not contain("chunk")
          logs.check(:warn, "The request body could not be read - Request ID: #{request_id_in(response.body)}")
          logs.entry.exception.should be_a(IO::Error)
        end
      end
    end

    it "answers 400 for a multipart body that declares its length" do
      response = answer("/body-fault/schema", "multipart/form-data; boundary=b", bad_chunks, 8)
      response.status_code.should eq 400
      response.body.should contain("The request body could not be read (request ID ")
    end
  end

  # The rule for a body: 400 for a fault known to come from the client's bytes,
  # 500 for every other one. Each class stands beside a subclass of it.
  describe "a registered parser that raises" do
    {
      Amber::Schema::MalformedBodyError.new("secret"),
      Amber::Schema::MalformedBodyError.new,
      MalformedBodyErrorOfTheApplication.new("secret", cause: IO::Error.new("secret")),
      JSON::ParseException.new("secret", 1, 2),
      JSONParseErrorOfALibrary.new("secret", 1, 2),
      XML::Error.new("secret", 3),
      XMLErrorOfALibrary.new("secret", 3),
      MIME::Multipart::Error.new("secret"),
      MultipartErrorOfALibrary.new("secret"),
      HTTP::FormData::Error.new("secret"),
      FormDataErrorOfALibrary.new("secret"),
      Compress::Gzip::Error.new("secret"),
      GzipErrorOfALibrary.new("secret"),
      Compress::Zlib::Error.new("secret"),
      ZlibErrorOfALibrary.new("secret"),
      broken_deflate_data,
      DeflateErrorOfALibrary.new("secret"),
      Compress::Zip::Error.new("secret"),
    }.each do |exception|
      it "answers 400 with Amber's text for #{described(exception)}, and logs it with the id" do
        with_parser(->(_body : IO) : Hash(String, JSON::Any) { raise exception }) do
          expect_refusal(exception, "Malformed request body") { answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("x")) }
        end
      end
    end

    {
      {Amber::Schema::RequestParseError.new("A tag is open at line 3, column 7"), "invalid_request_body"},
      {RequestParseErrorOfTheApplication.new("A tag is open at line 3, column 7"), "invalid_request_body"},
      {Amber::Exceptions::BadRequest.new("A tag is open at line 3, column 7"), "invalid_request_body"},
      {BadRequestOfTheApplication.new("A tag is open at line 3, column 7"), "invalid_request_body"},
      {Amber::Exceptions::ParameterLimitExceeded.new("max_tags", 8), "parameter_limit_exceeded"},
    }.each do |exception, code|
      it "answers 400 with the text of #{described(exception)}, written for the client" do
        with_parser(->(_body : IO) : Hash(String, JSON::Any) { raise exception }) do
          response = answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("x"))
          response.status_code.should eq 400
          error = JSON.parse(response.body)["errors"][0]
          {error["message"].as_s, error["code"].as_s}.should eq({exception.message, code})
        end
      end
    end

    {
      Amber::Schema::COSE::KeyProviderError.new("secret"),
      KeyServiceError.new("secret", cause: IO::Error.new("secret")),
      DB::ErrorOfTheBodyFaultSpec.new("secret"),
      ShopStoreError.new("secret"),
      Exception.new("secret"),
      ErrorOfAParserLibrary.new("secret"),
      ErrorOfAParserLibrary.new,
      ArgumentError.new("secret"),
      NilAssertionError.new("secret"),
      NilErrorOfTheApplication.new("secret"),
      IndexError.new("secret"),
      KeyError.new("secret"),
      TypeCastError.new("secret"),
      OverflowError.new("secret"),
      IO::Error.new("secret"),
      IOErrorOfTheApplication.new("secret"),
      IO::EOFError.new("secret"),
      EarlyEndOfAnotherStream.new("secret"),
      IO::TimeoutError.new("secret"),
      Socket::ConnectError.new("secret"),
      broken_tls_connection,
      ::File::NotFoundError.new("secret", file: "secret"),
      Amber::Schema::SchemaDefinitionError.new("secret"),
      RuleTableError.new("secret"),
      InvalidByteSequenceError.new("secret"),
      ByteSequenceErrorOfALibrary.new("secret"),
      Amber::Schema::InvalidSchemaError.new("rules table on db.internal:5432 is missing: secret"),
      ErrorOfAParserLibrary.new("secret", cause: IO::Error.new("secret")),
      ErrorOfAParserLibrary.new("secret", cause: ShopStoreError.new("secret")),
      ErrorOfAParserLibrary.new("secret", cause: Amber::Schema::MalformedBodyError.new("secret")),
      ErrorOfAParserLibrary.new("secret", cause: JSON::ParseException.new("secret", 1, 2)),
    }.each do |exception|
      it "answers 500 with the fixed text for #{described(exception)}, and logs it once with the id" do
        with_parser(->(_body : IO) : Hash(String, JSON::Any) { raise exception }) do
          expect_server_fault(exception, "/body-fault/schema") { answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("x")) }
        end
      end
    end

    it "answers 400 when the library wraps the failure to read the client's body" do
      with_parser(->parse_with_a_library_that_wraps(IO)) do
        ::Log.capture("error", :debug) do |logs|
          response = answer("/body-fault/schema", "application/x-body-fault", bad_chunks)
          response.status_code.should eq 400
          id = request_id_in(response.body)
          JSON.parse(response.body)["errors"][0]["message"].as_s.should eq "The request body could not be read (request ID #{id})"
          logs.check(:warn, "The request body could not be read - Request ID: #{id}")
          logs.entry.exception.should be_a(ErrorOfAParserLibrary)
        end
      end
    end

    LIST_OF_JSON_PARSERS.each do |name, parser|
      it "answers 400 when #{name} meets a body that is not UTF-8, and 200 for a valid one" do
        with_parser(parser) do
          {LATIN_1_TEXT, %({"pet_name":"Ren\xC3), %({"pet_name":"\xED\xA0\x80"})}.each do |text|
            {IO::Memory.new(text), BodyWithoutPeek.new(text)}.each do |body|
              expect_refusal(nil, "Malformed request body") { answer("/body-fault/schema", "application/x-body-fault", body) }
            end
          end
          text = %({"pet_name":"Ren\u00E9e \u20AC \u{1F600}"})
          {IO::Memory.new(text), BodyWithoutPeek.new(text)}.each do |body|
            answer("/body-fault/schema", "application/x-body-fault", body).status_code.should eq 200
          end
        end
      end

      it "answers 500 when #{name} meets such bytes in a file of the server while the body is valid" do
        {true, false}.each do |reads_the_body|
          server_parser = ->(body : IO) : Hash(String, JSON::Any) do
            body.gets_to_end if reads_the_body
            parser.call(IO::Memory.new(LATIN_1_TEXT))
          end
          with_parser(server_parser) do
            {IO::Memory.new(%({"pet_name":"Ren\u00E9e"})), BodyWithoutPeek.new("\u{1F600}"), IO::Memory.new}.each do |body|
              answer("/body-fault/schema", "application/x-body-fault", body).status_code.should eq 500
            end
          end
        end
      end
    end

    {InvalidByteSequenceError.new("secret"), ByteSequenceErrorOfALibrary.new("secret")}.each do |exception|
      it "judges #{exception.class} by the whole body, also the part the parser left unread" do
        with_parser(->(body : IO) : Hash(String, JSON::Any) { body.skip(1); raise exception }) do
          expect_refusal(exception, "Malformed request body") { answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("ab\xE9")) }
          expect_refusal(exception, "Malformed request body") { answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("\xE9ab")) }
          expect_server_fault(exception, "/body-fault/schema") { answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("ab\u00E9")) }
        end
      end

      it "answers 500 for #{exception.class} when the unread rest cannot be read, which proves nothing" do
        with_parser(->(_body : IO) : Hash(String, JSON::Any) { raise exception }) do
          expect_server_fault(exception, "/body-fault/schema") { answer("/body-fault/schema", "application/x-body-fault", BodyThatFails.new("ab", IO::Error.new("lost"))) }
          text = "a" * (Amber.settings.params.max_document_body_bytes + 1)
          expect_server_fault(exception, "/body-fault/schema") { answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new(text)) }
        end
      end

      it "answers 500 for an error of a library that #{exception.class} caused" do
        wrapped = ErrorOfAParserLibrary.new("secret", cause: exception)
        with_parser(->(_body : IO) : Hash(String, JSON::Any) { raise wrapped }) do
          expect_server_fault(wrapped, "/body-fault/schema") { answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("\xE9")) }
        end
      end
    end

    it "answers 400 for text that JSONParser.parse_string refuses" do
      parser = ->(body : IO) : Hash(String, JSON::Any) { Amber::Schema::Parser::JSONParser.parse_string(body.gets_to_end) }
      with_parser(parser) do
        {"{", " ", "\0", %({"pet_name":"Rex"}\0), LATIN_1_TEXT}.each do |text|
          expect_refusal(nil, "Malformed request body") { answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new(text)) }
        end
        answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new(%({"pet_name":"Rex"}))).status_code.should eq 200
      end
    end

    it "answers with the limit when the library wraps it" do
      with_parser(->parse_with_a_library_that_wraps(IO)) do
        limit = Amber.settings.params.max_document_body_bytes
        answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("x" * limit)).status_code.should_not eq 400
        ::Log.capture("error", :debug) do |logs|
          response = answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("x" * (limit + 1)))
          response.status_code.should eq 400
          error = JSON.parse(response.body)["errors"][0]
          {error["code"].as_s, error["message"].as_s}.should eq({"parameter_limit_exceeded", Amber::Exceptions::ParameterLimitExceeded.new("max_document_body_bytes", limit).message})
          response.body[/[0-9a-f]{32}/]?.should be_nil
          logs.empty
        end
      end
    end

    it "answers 500 for a fault that follows a read failure the parser recovered from" do
      parser = ->(body : IO) : Hash(String, JSON::Any) do
        begin
          body.gets_to_end
        rescue IO::Error
        end
        raise ShopStoreError.new("secret")
      end
      with_parser(parser) do
        answer("/body-fault/schema", "application/x-body-fault", bad_chunks).status_code.should eq 500
      end
    end

    it "sends the message of a RequestParseError, which the parser wrote for the client" do
      with_parser(->(_body : IO) : Hash(String, JSON::Any) { raise Amber::Schema::RequestParseError.new("A tag is open at line 3, column 7") }) do
        response = answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("x"))
        response.status_code.should eq 400
        response.body.should contain("A tag is open at line 3, column 7")
      end
    end

    it "shows the library's message in development, and still logs it" do
      Amber.env = :development
      with_parser(->(_body : IO) : Hash(String, JSON::Any) { raise Amber::Schema::MalformedBodyError.new("no such tag") }) do
        ::Log.capture("error", :debug) do |logs|
          answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("x")).body.should contain("Malformed request body: no such tag")
          logs.check(:warn, /\AMalformed request body - Request ID: [0-9a-f]{32}\z/)
        end
      end
    ensure
      Amber.env = :test
    end
  end

  # The same rule where Amber reads: each way to read a body, for an exception
  # that reading it raises.
  describe "reading a body raises" do
    {
      {"/body-fault/schema", "application/json", "{"},
      {"/body-fault/json", "application/json", "{"},
      {"/body-fault/schema", "application/cbor", "\xa1"},
      {"/body-fault/cbor", "application/cbor", "\xa1"},
      {"/body-fault/schema", "application/cose", "\xd0"},
      {"/body-fault/schema", "application/x-www-form-urlencoded", "a=1"},
      {"/body-fault/params", "application/x-www-form-urlencoded", "a=1"},
      {"/body-fault/params", "application/x-www-form-urlencoded; charset=windows-1252", "a=1"},
      {"/body-fault/schema", "multipart/form-data; boundary=b", "--b\r\n"},
      {"/body-fault/params", "multipart/form-data; boundary=b", "--b\r\nContent-Disposition: form-data; name=a\r\n\r\nx"},
      {"/body-fault/schema", "application/x-body-fault", "x"},
    }.each do |path, content_type, start|
      {nil, 64}.each do |content_length|
        context "#{content_type} at #{path} #{content_length ? "with" : "without"} a Content-Length" do
          {
            IO::Error.new("secret"), IOErrorOfTheApplication.new("secret"), IO::EOFError.new("secret"), IO::TimeoutError.new("secret"),
            broken_tls_connection, Compress::Gzip::Error.new("secret"), GzipErrorOfALibrary.new("secret"),
            Compress::Zlib::Error.new("secret"), broken_deflate_data,
          }.each do |exception|
            it "answers 400 for #{described(exception)}, and logs it with the id" do
              with_parser(->parse_with_a_library_that_wraps(IO)) do
                expect_refusal(content_type.ends_with?("body-fault") ? nil : exception, "The request body could not be read") do
                  answer(path, content_type, BodyThatFails.new(start, exception), content_length)
                end
              end
            end
          end

          {
            ShopStoreError.new("secret"), NilAssertionError.new("secret"), ArgumentError.new("secret"), Exception.new("secret"),
            Amber::Schema::COSE::KeyProviderError.new("secret"),
          }.each do |exception|
            it "answers 500 for #{described(exception)}, and logs it once with the id" do
              with_parser(->(body : IO) : Hash(String, JSON::Any) { {"pet_name" => JSON::Any.new(body.gets_to_end)} }) do
                expect_server_fault(exception, path) { answer(path, content_type, BodyThatFails.new(start, exception), content_length) }
              end
            end
          end
        end
      end
    end
  end

  describe "a compressed body that a pipe inflates" do
    around_each do |example|
      Amber.settings.params.accepts_encoded_request_bodies = true
      example.run
    ensure
      Amber.settings.params.accepts_encoded_request_bodies = false
    end

    {"/body-fault/schema" => "application/json", "/body-fault/json" => "application/json", "/body-fault/params" => "application/x-www-form-urlencoded"}.each do |path, content_type|
      it "answers 200 for valid gzip and 400 with the id for a corrupt one: #{content_type} at #{path}" do
        text = content_type.ends_with?("json") ? %({"pet_name":"Rex"}) : "pet_name=Rex"
        answer(path, content_type, Compress::Gzip::Reader.new(gzip_of(text))).status_code.should eq 200
        expect_refusal(nil, "The request body could not be read") { answer(path, content_type, Compress::Gzip::Reader.new(corrupt_gzip_of(text))) }
      end
    end

    it "answers the same when a registered parser inflates it itself" do
      parser = ->(body : IO) : Hash(String, JSON::Any) { {"pet_name" => JSON::Any.new(Compress::Gzip::Reader.new(body).gets_to_end)} }
      with_parser(parser) do
        answer("/body-fault/schema", "application/x-body-fault", gzip_of("Rex")).status_code.should eq 200
        expect_refusal(nil, "Malformed request body") { answer("/body-fault/schema", "application/x-body-fault", corrupt_gzip_of("Rex")) }
      end
    end
  end

  # Routing looks for `_method` in a body with a Content-Length before the
  # action reads it.
  describe "a malformed multipart body" do
    {"/body-fault/schema", "/body-fault/params"}.each do |path|
      {true, false}.each do |has_a_length|
        it "answers 400 with one log entry at #{path} #{has_a_length ? "with" : "without"} a Content-Length" do
          text = "--b\r\nContent-Disposition: form-data\r\n\r\nx\r\n--b--\r\n"
          expect_refusal(nil, "The multipart body is malformed") do
            answer(path, "multipart/form-data; boundary=b", IO::Memory.new(text), has_a_length ? text.bytesize : nil)
          end
        end
      end
    end
  end

  describe "a multipart body whose end cannot be read" do
    {nil, 200}.each do |content_length|
      it "answers 400 when the read fails after the closing boundary #{content_length ? "with" : "without"} a Content-Length" do
        exception = IO::Error.new("secret")
        files_before = uploaded_file_names
        expect_refusal(exception, "The request body could not be read") do
          answer("/body-fault/params", "multipart/form-data; boundary=b", BodyThatFails.new(multipart_body, exception), content_length)
        end
        uploaded_file_names.should eq files_before
      end

      {
        "the first file"              => "--b\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"pet.txt\"\r\n\r\nhel",
        "the second file"             => multipart_body.sub("--b--\r\n", "--b\r\nContent-Disposition: form-data; name=\"card\"; filename=\"card.txt\"\r\n\r\nwo"),
        "the header of a second file" => multipart_body.sub("--b--\r\n", "--b\r\nContent-Dispo"),
      }.each do |description, start|
        it "answers 400 and leaves no file when the read fails in #{description}, #{content_length ? "with" : "without"} a Content-Length" do
          exception = IO::Error.new("secret")
          files_before = uploaded_file_names
          expect_refusal(exception, "The request body could not be read") do
            answer("/body-fault/params", "multipart/form-data; boundary=b", BodyThatFails.new(start, exception), content_length)
          end
          uploaded_file_names.should eq files_before
        end
      end
    end
  end
end
