require "../../../spec_helper"
require "mica/xml/fields"

private def xml_request(content_type : String, body : String = %(<user><name>Amber</name></user>)) : HTTP::Request
  request = HTTP::Request.new("POST", "/test")
  request.headers["Content-Type"] = content_type
  request.body = IO::Memory.new(body)
  request
end

describe Amber::Schema::Parser::ParserRegistry do
  describe "XML request bodies" do
    { {"application/xml", "application/xml"}, {"text/xml", "text/xml"}, {"application/xhtml+xml", "application/xhtml+xml"},
     {"application/soap+xml", "application/soap+xml"}, {"Application/XML; charset=utf-8", "application/xml"} }.each do |content_type, media_type|
      it "answers #{content_type} with 415 Unsupported Media Type" do
        error = expect_raises(Amber::Schema::UnsupportedMediaTypeError, "Unsupported request Content-Type '#{media_type}'") do
          Amber::Schema::Parser::ParserRegistry.parse_request(xml_request(content_type))
        end

        error.http_status.should eq(415)
        error.code.should eq("unsupported_media_type")
      end
    end

    it "keeps an XML media type out of the parser registry" do
      Amber::Schema::Parser::ParserRegistry.get("application/xml").should be_nil
      Amber::Schema::Parser::ParserRegistry.get("text/xml").should be_nil
    end

    it "leaves an XML-looking body without a declared media type unparsed" do
      request = HTTP::Request.new("POST", "/test")
      request.body = IO::Memory.new(%(<user><name>Amber</name></user>))

      Amber::Schema::Parser::ParserRegistry.parse_request(request).should be_empty
    end

    it "uses a parser an application registers for an XML media type" do
      Amber::Schema::Parser::ParserRegistry.register_body_parser("application/xml") do |body|
        name = body.gets_to_end[/<name>([^<]*)<\/name>/, 1]? || ""
        {"name" => JSON::Any.new(name)}
      end

      result = Amber::Schema::Parser::ParserRegistry.parse_request(xml_request("application/xml; charset=utf-8"))
      result["name"].as_s.should eq("Amber")

      expect_raises(Amber::Schema::UnsupportedMediaTypeError, "Unsupported request Content-Type 'text/xml'") do
        Amber::Schema::Parser::ParserRegistry.parse_request(xml_request("text/xml"))
      end
    ensure
      Amber::Schema::Parser::ParserRegistry.request_body_parsers.delete("application/xml")
    end

    it "answers a body the registered parser calls malformed with 400 invalid_request_body" do
      Amber::Schema::Parser::ParserRegistry.register_body_parser("application/xml") do |_body|
        raise Amber::Schema::MalformedBodyError.new("unclosed element")
      end

      error = expect_raises(Amber::Schema::RequestParseError, "Malformed request body (request ID ") do
        Amber::Schema::Parser::ParserRegistry.parse_request(xml_request("application/xml"))
      end
      error.http_status.should eq(400)
      error.code.should eq("invalid_request_body")
    ensure
      Amber::Schema::Parser::ParserRegistry.request_body_parsers.delete("application/xml")
    end

    # The parser of docs/guides/schema-api.md, "Opt-in request body parsers".
    context "with the Mica parser of the schema guide" do
      around_each do |example|
        Amber::Schema::Parser::ParserRegistry.register_body_parser("application/xml") do |body|
          Mica::XML::Fields.read(body)
        rescue error : Mica::Error
          raise Amber::Schema::MalformedBodyError.new(error.message, cause: error)
        end
        example.run
      ensure
        Amber::Schema::Parser::ParserRegistry.request_body_parsers.delete("application/xml")
      end

      it "reads a well-formed body" do
        result = Amber::Schema::Parser::ParserRegistry.parse_request(xml_request("application/xml"))
        result["name"].as_s.should eq("Amber")
      end

      { {"an element that is not closed", "<user><name>Amber</user>"},
       {"a document type declaration", "<!DOCTYPE user><user/>"},
       {"an empty body", ""} }.each do |description, body|
        it "answers 400 with Amber's text for #{description}" do
          error = expect_raises(Amber::Schema::RequestParseError) do
            Amber::Schema::Parser::ParserRegistry.parse_request(xml_request("application/xml", body))
          end
          error.http_status.should eq(400)
          error.message.to_s.should match(/\AMalformed request body \(request ID [^ ]+\)\z/)
        end
      end

      it "says that a body with broken chunks could not be read" do
        request = xml_request("application/xml")
        request.body = HTTP::ChunkedContent.new(IO::Memory.new("6\r\n<user>\r\nzz\r\n"))

        error = expect_raises(Amber::Schema::RequestParseError, "The request body could not be read (request ID ") do
          Amber::Schema::Parser::ParserRegistry.parse_request(request)
        end
        error.http_status.should eq(400)
      end
    end

    it "still parses a JSON body" do
      request = xml_request("application/json", %({"name":"Amber"}))

      Amber::Schema::Parser::ParserRegistry.parse_request(request)["name"].as_s.should eq("Amber")
    end
  end
end
