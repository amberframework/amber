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

# Only a fault in the client's bytes is answered as a malformed body (400).
# A failure of the server's own connection, key service or code is raised as
# it is, so `Amber::Pipe::Error` answers it as a server error and logs it.
describe "Schema body decoding and a server fault" do
  describe "CBOR" do
    it "raises an IO::Error from the connection as it is" do
      error = expect_raises(IO::Error, "Connection reset by peer") do
        Amber::Schema::CBOR.decode_object(BodyOnAFailedConnection.new)
      end
      error.should_not be_a(Amber::Schema::CBOR::DecodeError)
    end

    it "raises an IO::Error from the connection as it is in a typed decode" do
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

    it "raises an IO::Error from the connection as it is through a schema parse" do
      request = registered_parser_request("application/cbor", BodyOnAFailedConnection.new)
      error = expect_raises(IO::Error, "Connection reset by peer") do
        Amber::Schema::Parser::ParserRegistry.parse_request(request)
      end
      error.should_not be_a(Amber::Schema::RequestParseError)
    end

    it "still answers a truncated document with its decode error" do
      expect_raises(Amber::Schema::CBOR::DecodeError, "unexpected end of input") do
        Amber::Schema::CBOR.decode_object(IO::Memory.new(Bytes[0xa1, 0x61]))
      end
    end

    it "still answers a malformed document with its decode error" do
      expect_raises(Amber::Schema::CBOR::DecodeError, "expected map") do
        Amber::Schema::CBOR.decode_typed(Hash(String, Int32), IO::Memory.new(Bytes[0x01]))
      end
    end

    describe "a Float32 field at the edge of its range" do
      it "accepts Float32::MAX and Float32::MIN" do
        Amber::Schema::CBOR.decode_typed(Float32, IO::Memory.new(float64_document(Float32::MAX.to_f64))).should eq Float32::MAX
        Amber::Schema::CBOR.decode_typed(Float32, IO::Memory.new(float64_document(Float32::MIN.to_f64))).should eq Float32::MIN
      end

      it "refuses the next Float64 past either end as the client's fault" do
        [Float32::MAX.to_f64.next_float, Float32::MIN.to_f64.prev_float].each do |value|
          expect_raises(Amber::Schema::CBOR::DecodeError, "number exceeds Float32") do
            Amber::Schema::CBOR.decode_typed(Float32, IO::Memory.new(float64_document(value)))
          end
        end
      end
    end
  end

  describe "COSE" do
    it "raises an IO::Error from the key provider as it is" do
      message = Amber::Schema::COSE.encrypt0(Amber::Schema::CBOR.encode({"a" => JSON::Any.new(1_i64)}), Amber::Schema::COSE::KeyProvider.new(SPEC_KEY, "spec-key"))
      error = expect_raises(IO::Error, "key service unavailable") do
        Amber::Schema::COSE.decrypt_object(IO::Memory.new(message), KeyProviderWithItsServiceDown.new(SPEC_KEY, "spec-key"))
      end
      error.should_not be_a(Amber::Schema::RequestParseError)
    end

    it "raises an IO::Error from the connection as it is" do
      expect_raises(IO::Error, "Connection reset by peer") do
        Amber::Schema::COSE.decrypt_object(BodyOnAFailedConnection.new, Amber::Schema::COSE::KeyProvider.new(SPEC_KEY, "spec-key"))
      end
    end

    it "decrypts the whole message, and refuses it one byte short as failed authentication" do
      provider = Amber::Schema::COSE::KeyProvider.new(SPEC_KEY, "spec-key")
      message = Amber::Schema::COSE.encrypt0(Amber::Schema::CBOR.encode({"a" => JSON::Any.new(1_i64)}), provider)
      Amber::Schema::COSE.decrypt_object(IO::Memory.new(message), provider).should eq({"a" => JSON::Any.new(1_i64)})

      error = expect_raises(Amber::Schema::COSE::Error, "Encrypted request authentication failed") do
        Amber::Schema::COSE.decrypt_object(IO::Memory.new(message[0, message.size - 1]), provider)
      end
      error.http_status.should eq 400
    end
  end

  describe "a registered body parser" do
    it "raises a NilAssertionError from the parser as it is" do
      parser = ->(_body : IO) : Hash(String, JSON::Any) { nil.as(Hash(String, JSON::Any)?).not_nil! }
      with_registered_parser("application/x-amber-nil-parser", parser) do
        request = registered_parser_request("application/x-amber-nil-parser", "x")
        expect_raises(NilAssertionError) do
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
