require "../../spec_helper"

# A request body whose read the server's connection deadline has ended: every
# read raises `HTTP::Server::ClientError`, as `RequestBodyWithDeadline` does
# once the connection has expired.
private class BodyCutAtItsDeadline < IO
  def read(slice : Bytes) : Int32
    raise HTTP::Server::ClientError.new("Request body cut short at the connection's deadline")
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("Can't write to a request body")
  end
end

private def request_with_a_cut_body(content_type : String) : HTTP::Request
  HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => content_type}, BodyCutAtItsDeadline.new)
end

# Each schema body parser lets a client error through untouched, so the server
# ends the request quietly; none turns it into a 400 or 500 parse error that
# would be logged for an answer nobody receives.
describe "Schema body parsers and a body cut at its deadline" do
  it "lets the client error through CBOR's map decoder" do
    expect_raises(HTTP::Server::ClientError, "Request body cut short at the connection's deadline") do
      Amber::Schema::CBOR.decode_object(BodyCutAtItsDeadline.new)
    end
  end

  it "lets the client error through CBOR's typed decoder" do
    expect_raises(HTTP::Server::ClientError, "Request body cut short at the connection's deadline") do
      Amber::Schema::CBOR.decode_typed(Int32, BodyCutAtItsDeadline.new)
    end
  end

  it "lets the client error through COSE decryption" do
    provider = Amber::Schema::COSE::KeyProvider.new(Bytes.new(32, 7_u8), "spec-key")
    expect_raises(HTTP::Server::ClientError, "Request body cut short at the connection's deadline") do
      Amber::Schema::COSE.decrypt_object(BodyCutAtItsDeadline.new, provider)
    end
  end

  it "lets the client error through a CBOR schema parse, recording no body rejection" do
    request = request_with_a_cut_body("application/cbor")
    expect_raises(HTTP::Server::ClientError, "Request body cut short at the connection's deadline") do
      Amber::Schema::Parser::ParserRegistry.parse_request(request)
    end
    # No body rejection is remembered: a later read finds none to raise.
    request.raise_body_rejection!
  end

  it "lets the client error through a registered body parser" do
    Amber::Schema::Parser::ParserRegistry.register_body_parser("application/x-amber-cut-body") do |body|
      body.gets_to_end
      {} of String => JSON::Any
    end
    request = request_with_a_cut_body("application/x-amber-cut-body")
    expect_raises(HTTP::Server::ClientError, "Request body cut short at the connection's deadline") do
      Amber::Schema::Parser::ParserRegistry.parse_request(request)
    end
    # No body rejection is remembered: a later read finds none to raise.
    request.raise_body_rejection!
  ensure
    Amber::Schema::Parser::ParserRegistry.request_body_parsers.delete("application/x-amber-cut-body")
  end

  it "lets the client error through the standalone fallback parser" do
    request = request_with_a_cut_body("text/plain")
    expect_raises(HTTP::Server::ClientError, "Request body cut short at the connection's deadline") do
      Amber::Schema::Parser::ParserRegistry.parse_request(request)
    end
  end
end
