require "../../spec_helper"
require "log/spec"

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

# Named as an error of a database library is.
module PQ
  class ErrorOfTheBodyFaultSpec < Exception
  end
end

private class ErrorOfAParserLibrary < Exception
end

private class BodyFaultSchema < Amber::Schema::Definition
  content_type "application/json", "multipart/form-data", "application/x-www-form-urlencoded", "application/cbor", "application/x-body-fault"
  field :pet_name, String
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
    params.json(Hash(String, String)).size.to_s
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
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build(:body_fault) { plug Amber::Pipe::Error.new }
  pipeline.prepare_pipelines
  request = HTTP::Request.new("POST", path, HTTP::Headers{"Content-Type" => content_type, "Accept" => "application/json"}, body)
  request.headers.delete("Content-Length")
  request.headers["Content-Length"] = content_length.to_s if content_length
  create_request_and_return_io(pipeline, request)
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

describe "a request body that cannot be stored, read or parsed" do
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

      it "leaves the answer at #{path} to the HTTP server for a body with a Content-Length, which routing reads before any pipe" do
        expect_raises(::File::Error, MISSING_DIRECTORY) do
          answer(path, "multipart/form-data; boundary=b", IO::Memory.new(multipart_body), multipart_body.bytesize)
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

  describe "a body with broken chunks, which is the client's fault" do
    {
      "application/json", "multipart/form-data; boundary=b", "application/x-www-form-urlencoded",
      "application/x-www-form-urlencoded; charset=windows-1252", "application/cbor",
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

  describe "a registered parser that raises" do
    {
      "an error of its library"             => ErrorOfAParserLibrary.new("secret at /srv/app/parser.cr"),
      "an error without a message"          => ErrorOfAParserLibrary.new,
      "a body that ends early"              => IO::EOFError.new,
      "an ArgumentError"                    => ArgumentError.new("secret"),
      "a library error with a cause of its" => ErrorOfAParserLibrary.new("secret", cause: ArgumentError.new("secret")),
    }.each do |description, exception|
      it "answers 400 with Amber's text for #{description}, and logs it with the id" do
        with_parser(->(_body : IO) : Hash(String, JSON::Any) { raise exception }) do
          ::Log.capture("error", :debug) do |logs|
            response = answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("x"))
            response.status_code.should eq 400
            id = request_id_in(response.body)
            JSON.parse(response.body)["errors"][0]["message"].as_s.should eq "Malformed request body (request ID #{id})"
            logs.check(:warn, "Malformed request body - Request ID: #{id}")
            logs.entry.exception.should be exception
          end
        end
      end
    end

    {
      "an I/O error of its own"                  => IO::Error.new("secret"),
      "a socket error"                           => Socket::ConnectError.new("secret"),
      "a file error"                             => ::File::NotFoundError.new("secret", file: "secret"),
      "a database error"                         => PQ::ErrorOfTheBodyFaultSpec.new("secret"),
      "a library error caused by an I/O error"   => ErrorOfAParserLibrary.new("secret", cause: IO::Error.new("secret")),
      "a library error caused by a database one" => ErrorOfAParserLibrary.new("secret", cause: PQ::ErrorOfTheBodyFaultSpec.new("secret")),
    }.each do |description, exception|
      it "answers 500 with the fixed text for #{description}, and logs it with the id" do
        with_parser(->(_body : IO) : Hash(String, JSON::Any) { raise exception }) do
          ::Log.capture("error", :debug) do |logs|
            response = answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("x"))
            response.status_code.should eq 500
            id = request_id_in(response.body)
            response.body.should eq %({"error":"#{PUBLIC_MESSAGE}","request_id":"#{id}"})
            logs.check(:error, "Error 500 - POST /body-fault/schema - Request ID: #{id}")
            logs.entry.exception.should be exception
          end
        end
      end
    end

    it "answers 400 when the library wraps the failure to read the client's body" do
      parser = ->(body : IO) : Hash(String, JSON::Any) do
        begin
          body.gets_to_end
        rescue ex : IO::Error
          raise ErrorOfAParserLibrary.new("secret", cause: ex)
        end
        {} of String => JSON::Any
      end
      with_parser(parser) do
        response = answer("/body-fault/schema", "application/x-body-fault", bad_chunks)
        response.status_code.should eq 400
        response.body.should_not contain("secret")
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
      with_parser(->(_body : IO) : Hash(String, JSON::Any) { raise ErrorOfAParserLibrary.new("no such tag") }) do
        ::Log.capture("error", :debug) do |logs|
          answer("/body-fault/schema", "application/x-body-fault", IO::Memory.new("x")).body.should contain("Malformed request body: no such tag")
          logs.check(:warn, /\AMalformed request body - Request ID: [0-9a-f]{32}\z/)
        end
      end
    ensure
      Amber.env = :test
    end
  end
end
