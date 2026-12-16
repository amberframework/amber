require "../../spec_helper"

# A request body whose connection fails: every read raises a plain
# `IO::Error`, as a socket does when the peer resets it.
private class BodyOnAFailedConnection < IO
  def read(slice : Bytes) : Int32
    raise IO::Error.new("Connection reset by peer")
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("Can't write to a request body")
  end
end

# A key service that is down: looking up any key raises `IO::Error`.
private class KeyProviderWithItsServiceDown < Amber::Schema::COSE::KeyProvider
  def resolve(key_id : Bytes) : Bytes?
    raise IO::Error.new("key service unavailable")
  end
end

struct ServerFaultSpecFieldsThatFailAfterDecoding
  include Amber::Schema::CBOR::Serializable

  getter name : String

  def after_initialize
    raise ArgumentError.new("after_initialize failed")
  end
end

private SPEC_KEY = Bytes.new(32, 7_u8)

private def float64_document(value : Float64) : Bytes
  io = IO::Memory.new
  io.write_byte(0xfb_u8)
  io.write_bytes(value, IO::ByteFormat::BigEndian)
  io.to_slice
end

private def registered_parser_request(media_type : String, body : IO | String) : HTTP::Request
  HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => media_type}, body)
end

private def with_registered_parser(media_type : String, parser : IO -> Hash(String, JSON::Any), &) : Nil
  Amber::Schema::Parser::ParserRegistry.register_body_parser(media_type, &parser)
  yield
ensure
  Amber::Schema::Parser::ParserRegistry.request_body_parsers.delete(media_type)
end

private def sealed_message : Bytes
  Amber::Schema::COSE.encrypt0(Amber::Schema::CBOR.encode({"a" => JSON::Any.new(1_i64)}), Amber::Schema::COSE::KeyProvider.new(SPEC_KEY, "spec-key"))
end

# Only a fault in the client's bytes is answered as a malformed body (400).
# A failure of the server's own connection, key service or code is raised as
# it is, so `Amber::Pipe::Error` answers it as a server error and logs it
# (decision record 0047).
describe Amber::Schema::CBOR do
  describe "#decode_object" do
    it "decodes a one-entry map" do
      bytes = Amber::Schema::CBOR.encode({"a" => JSON::Any.new(1_i64)})
      Amber::Schema::CBOR.decode_object(IO::Memory.new(bytes)).should eq({"a" => JSON::Any.new(1_i64)})
    end

    it "raises an IO::Error from the connection as it is" do
      error = expect_raises(IO::Error, "Connection reset by peer") do
        Amber::Schema::CBOR.decode_object(BodyOnAFailedConnection.new)
      end
      error.should_not be_a(Amber::Schema::CBOR::DecodeError)
    end

    it "raises an IO::Error from the connection as it is through a schema parse" do
      request = registered_parser_request("application/cbor", BodyOnAFailedConnection.new)
      error = expect_raises(IO::Error, "Connection reset by peer") do
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
      end
      error.should_not be_a(Amber::Schema::RequestParseError)
    end

    context "at the boundary: a document of exactly max_document_body_bytes" do
      it "decodes it" do
        bytes = Amber::Schema::CBOR.encode({"a" => JSON::Any.new(1_i64)})
        Amber::Schema::CBOR.decode_object(IO::Memory.new(bytes), bytes.size).should eq({"a" => JSON::Any.new(1_i64)})
      end
    end

    context "just past the boundary: one byte over max_document_body_bytes" do
      it "refuses it with the limit error, not a decode error" do
        bytes = Amber::Schema::CBOR.encode({"a" => JSON::Any.new(1_i64)})
        limit = bytes.size - 1
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_document_body_bytes limit of #{limit}.") do
          Amber::Schema::CBOR.decode_object(IO::Memory.new(bytes), limit)
        end
      end
    end

    it "still answers a truncated document with its decode error" do
      expect_raises(Amber::Schema::CBOR::DecodeError, "unexpected end of input") do
        Amber::Schema::CBOR.decode_object(IO::Memory.new(Bytes[0xa1, 0x61]))
      end
    end
  end

  describe "#decode_typed" do
    it "raises an IO::Error from the connection as it is" do
      error = expect_raises(IO::Error, "Connection reset by peer") do
        Amber::Schema::CBOR.decode_typed(Int32, BodyOnAFailedConnection.new)
      end
      error.should_not be_a(Amber::Schema::CBOR::DecodeError)
    end

    it "raises an error from the type's after_initialize as it is" do
      bytes = Amber::Schema::CBOR.encode({"name" => JSON::Any.new("Amber")})
      expect_raises(ArgumentError, "after_initialize failed") do
        Amber::Schema::CBOR.decode_typed(ServerFaultSpecFieldsThatFailAfterDecoding, IO::Memory.new(bytes))
      end
    end

    context "at the boundary: a document of exactly max_document_body_bytes" do
      it "decodes it" do
        Amber::Schema::CBOR.decode_typed(Int32, IO::Memory.new(Bytes[0x18, 0x64]), 2).should eq 100
      end
    end

    context "just past the boundary: one byte over max_document_body_bytes" do
      it "refuses it with the limit error, not a decode error" do
        expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_document_body_bytes limit of 1.") do
          Amber::Schema::CBOR.decode_typed(Int32, IO::Memory.new(Bytes[0x18, 0x64]), 1)
        end
      end
    end

    it "still answers a malformed document with its decode error" do
      expect_raises(Amber::Schema::CBOR::DecodeError, "expected map") do
        Amber::Schema::CBOR.decode_typed(Hash(String, Int32), IO::Memory.new(Bytes[0x01]))
      end
    end
  end

  describe "#read_typed" do
    it "reads 1.5 into a Float32 field" do
      Amber::Schema::CBOR.decode_typed(Float32, IO::Memory.new(float64_document(1.5))).should eq 1.5_f32
    end

    context "at the boundary: Float32::MAX and Float32::MIN" do
      it "reads each exactly" do
        Amber::Schema::CBOR.decode_typed(Float32, IO::Memory.new(float64_document(Float32::MAX.to_f64))).should eq Float32::MAX
        Amber::Schema::CBOR.decode_typed(Float32, IO::Memory.new(float64_document(Float32::MIN.to_f64))).should eq Float32::MIN
      end
    end

    context "just past the boundary: the next Float64 past either end" do
      it "refuses it as the client's fault" do
        [Float32::MAX.to_f64.next_float, Float32::MIN.to_f64.prev_float].each do |value|
          expect_raises(Amber::Schema::CBOR::DecodeError, "number exceeds Float32") do
            Amber::Schema::CBOR.decode_typed(Float32, IO::Memory.new(float64_document(value)))
          end
        end
      end
    end
  end
end

describe Amber::Schema::COSE do
  describe "#decrypt_object" do
    it "decrypts a sealed map" do
      provider = Amber::Schema::COSE::KeyProvider.new(SPEC_KEY, "spec-key")
      Amber::Schema::COSE.decrypt_object(IO::Memory.new(sealed_message), provider).should eq({"a" => JSON::Any.new(1_i64)})
    end

    context "at the boundary: every byte of the message" do
      it "decrypts it" do
        message = sealed_message
        provider = Amber::Schema::COSE::KeyProvider.new(SPEC_KEY, "spec-key")
        Amber::Schema::COSE.decrypt_object(IO::Memory.new(message[0, message.size]), provider).should eq({"a" => JSON::Any.new(1_i64)})
      end
    end

    context "just past the boundary: one byte short" do
      it "refuses it as failed authentication, a 400" do
        message = sealed_message
        provider = Amber::Schema::COSE::KeyProvider.new(SPEC_KEY, "spec-key")
        error = expect_raises(Amber::Schema::COSE::Error, "Encrypted request authentication failed") do
          Amber::Schema::COSE.decrypt_object(IO::Memory.new(message[0, message.size - 1]), provider)
        end
        error.http_status.should eq 400
      end
    end

    it "raises an IO::Error from the key provider as it is" do
      error = expect_raises(IO::Error, "key service unavailable") do
        Amber::Schema::COSE.decrypt_object(IO::Memory.new(sealed_message), KeyProviderWithItsServiceDown.new(SPEC_KEY, "spec-key"))
      end
      error.should_not be_a(Amber::Schema::RequestParseError)
    end

    it "raises an IO::Error from the connection as it is" do
      expect_raises(IO::Error, "Connection reset by peer") do
        Amber::Schema::COSE.decrypt_object(BodyOnAFailedConnection.new, Amber::Schema::COSE::KeyProvider.new(SPEC_KEY, "spec-key"))
      end
    end
  end

  describe "#decrypt0" do
    it "opens a sealed plaintext" do
      plaintext = Amber::Schema::CBOR.encode({"a" => JSON::Any.new(1_i64)})
      provider = Amber::Schema::COSE::KeyProvider.new(SPEC_KEY, "spec-key")
      Amber::Schema::COSE.decrypt0(IO::Memory.new(sealed_message), provider).should eq plaintext
    end

    context "at the boundary: every byte of the message" do
      it "opens it" do
        message = sealed_message
        provider = Amber::Schema::COSE::KeyProvider.new(SPEC_KEY, "spec-key")
        Amber::Schema::COSE.decrypt0(IO::Memory.new(message[0, message.size]), provider).size.should be > 0
      end
    end

    context "just past the boundary: one byte short" do
      it "refuses it as failed authentication" do
        message = sealed_message
        provider = Amber::Schema::COSE::KeyProvider.new(SPEC_KEY, "spec-key")
        expect_raises(Amber::Schema::COSE::Error, "Encrypted request authentication failed") do
          Amber::Schema::COSE.decrypt0(IO::Memory.new(message[0, message.size - 1]), provider)
        end
      end
    end

    it "raises an IO::Error from the key provider as it is" do
      expect_raises(IO::Error, "key service unavailable") do
        Amber::Schema::COSE.decrypt0(IO::Memory.new(sealed_message), KeyProviderWithItsServiceDown.new(SPEC_KEY, "spec-key"))
      end
    end
  end
end

describe Amber::Schema::Parser::ParserRegistry do
  describe ".parse_request with a registered body parser" do
    it "raises a NilAssertionError from the parser as it is" do
      parser = ->(_body : IO) : Hash(String, JSON::Any) { nil.as(Hash(String, JSON::Any)?).not_nil! }
      with_registered_parser("application/x-amber-nil-parser", parser) do
        request = registered_parser_request("application/x-amber-nil-parser", "x")
        expect_raises(NilAssertionError, "Nil assertion failed") do
          Amber::Schema::Parser::ParserRegistry.parse_request(request)
        end
      end
    end

    it "raises an IO::Error from the body as it is" do
      parser = ->(body : IO) : Hash(String, JSON::Any) { {"body" => JSON::Any.new(body.gets_to_end)} }
      with_registered_parser("application/x-amber-reading-parser", parser) do
        request = registered_parser_request("application/x-amber-reading-parser", BodyOnAFailedConnection.new)
        error = expect_raises(IO::Error, "Connection reset by peer") do
          Amber::Schema::Parser::ParserRegistry.parse_request(request)
        end
        error.should_not be_a(Amber::Schema::RequestParseError)
      end
    end

    it "answers a body that ends early with 400" do
      parser = ->(body : IO) : Hash(String, JSON::Any) do
        body.read_fully(Bytes.new(4))
        {} of String => JSON::Any
      end
      with_registered_parser("application/x-amber-eof-parser", parser) do
        request = registered_parser_request("application/x-amber-eof-parser", "abc")
        error = expect_raises(Amber::Schema::RequestParseError, "Malformed request body: End of file reached") do
          Amber::Schema::Parser::ParserRegistry.parse_request(request)
        end
        error.http_status.should eq 400
      end
    end

    context "at the boundary: a body of exactly max_document_body_bytes" do
      it "hands the parser every byte" do
        parser = ->(body : IO) : Hash(String, JSON::Any) { {"body" => JSON::Any.new(body.gets_to_end)} }
        with_registered_parser("application/x-amber-bounded-parser", parser) do
          config = Amber::Configuration::ParamsConfig.new
          config.max_document_body_bytes = 16
          request = registered_parser_request("application/x-amber-bounded-parser", "x" * 16)
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(config)
          Amber::Schema::Parser::ParserRegistry.parse_request(request)["body"].as_s.bytesize.should eq 16
        end
      end
    end

    context "just past the boundary: one byte over max_document_body_bytes" do
      it "answers 400 parameter_limit_exceeded, not a server error" do
        parser = ->(body : IO) : Hash(String, JSON::Any) { {"body" => JSON::Any.new(body.gets_to_end)} }
        with_registered_parser("application/x-amber-bounded-parser", parser) do
          config = Amber::Configuration::ParamsConfig.new
          config.max_document_body_bytes = 16
          request = registered_parser_request("application/x-amber-bounded-parser", "x" * 17)
          request.param_budget = Amber::Router::Parsers::ParamBudget.new(config)
          error = expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_document_body_bytes limit of 16.") do
            Amber::Schema::Parser::ParserRegistry.parse_request(request)
          end
          error.code.should eq "parameter_limit_exceeded"
        end
      end
    end

    it "answers the parser's own parse error with 400 and its message" do
      parser = ->(_body : IO) : Hash(String, JSON::Any) { raise Exception.new("unexpected '<' at 1:1") }
      with_registered_parser("application/x-amber-strict-parser", parser) do
        request = registered_parser_request("application/x-amber-strict-parser", "<")
        error = expect_raises(Amber::Schema::RequestParseError, "Malformed request body: unexpected '<' at 1:1") do
          Amber::Schema::Parser::ParserRegistry.parse_request(request)
        end
        error.http_status.should eq 400
        error.code.should eq "invalid_request_body"
      end
    end
  end
end
