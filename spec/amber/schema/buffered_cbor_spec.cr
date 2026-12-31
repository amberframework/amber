require "../../spec_helper"

# Exposes a chosen prefix while keeping the whole stream readable.
private class CBORTransport < IO
  getter wire : IO::Memory
  getter peeks = 0_u8
  getter skips = 0_u8
  getter reads = 0_u8

  def initialize(bytes : Bytes, @visible : UInt32?)
    @wire = IO::Memory.new(bytes, false)
  end

  def peek : Bytes?
    @peeks += 1
    return unless visible = @visible
    @wire.peek[0, visible]
  end

  def read(slice : Bytes) : Int32 # IO#read signature
    @reads += 1
    @wire.read(slice)
  end

  def skip(bytes_count : Int) : Nil # IO#skip accepts any integer width
    @skips += 1
    @wire.skip(bytes_count)
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("read-only")
  end
end

# Loses the connection on the first look at the body, or on the skip after
# it when there are *visible* bytes to show.
private class LostCBORTransport < IO
  getter peeks = 0_u8

  def initialize(@visible : Bytes?)
  end

  def peek : Bytes?
    @peeks += 1
    @visible || raise IO::Error.new("Connection reset by peer")
  end

  def skip(bytes_count : Int) : Nil # IO#skip accepts any integer width
    raise IO::Error.new("Connection reset by peer")
  end

  def read(slice : Bytes) : Int32 # IO#read signature
    raise IO::Error.new("Connection reset by peer")
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("read-only")
  end
end

private def cbor_post(body : IO?, limit : UInt32 = 4_u32) : HTTP::Request
  request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "application/cbor"}, body)
  limits = Amber::Configuration::ParamsConfig.new
  limits.max_document_body_bytes = limit
  request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
  request
end

private def timed_cbor_body(transport : IO) : Amber::Server::RequestBodyWithDeadline
  fixed = HTTP::FixedLengthContent.new(transport, 4)
  deadline = Amber::Server::ConnectionDeadline.new(transport, Amber::Server::ConnectionTimeouts.new, Time.instant)
  deadline.start_handling_request
  Amber::Server::RequestBodyWithDeadline.new(Amber::Server::RetirableRequestBody.new(fixed), deadline)
end

describe Amber::Schema::Parser::ParserRegistry do
  describe ".get" do
    it "finds the declared CBOR parser" do
      Amber::Schema::Parser::ParserRegistry.get("Application/CBOR").should eq("cbor")
    end

    context "at the boundary: a bare type" do
      it "recognizes CBOR with and without parameters" do
        Amber::Schema::Parser::ParserRegistry.get("application/cbor").should eq("cbor")
        Amber::Schema::Parser::ParserRegistry.get("application/cbor;v=1").should eq("cbor")
      end
    end

    context "just past the boundary: unknown, empty or missing" do
      it "selects no parser" do
        {"application/cborx", "", nil}.each { |type| Amber::Schema::Parser::ParserRegistry.get(type).should be_nil }
      end
    end
  end

  describe ".parse_request" do
    it "reads a chunked map through its framing" do
      wire = IO::Memory.new("2\r\n\xA1a\r\n2\r\na\xF6\r\n0\r\n\r\n")
      request = cbor_post(HTTP::ChunkedContent.new(wire))
      Amber::Schema::Parser::ParserRegistry.parse_request(request).should eq({"a" => JSON::Any.new(nil)})
    end

    it "keeps the body deadline even when all bytes are available" do
      transport = CBORTransport.new(Bytes[0xa0], 1_u32)
      timeouts = Amber::Server::ConnectionTimeouts.new(request_body: Time::Span.zero)
      deadline = Amber::Server::ConnectionDeadline.new(transport, timeouts, Time.instant)
      deadline.start_handling_request
      body = Amber::Server::RequestBodyWithDeadline.new(HTTP::FixedLengthContent.new(transport, 1), deadline)
      expect_raises(HTTP::Server::ClientError, "Request body not received within #{Time::Span.zero}") do
        Amber::Schema::Parser::ParserRegistry.parse_request(cbor_post(body))
      end
      body.read_failed?.should be_true
      transport.wire.pos.should eq(0)
    end

    context "at the boundary: the entire fixed-length map fits" do
      it "consumes one view through the deadline reader and leaves the next request intact" do
        # A one-key map followed by the G of the next GET.
        transport = CBORTransport.new(Bytes[0xa1, 0x61, 0x61, 0x01, 0x47], 5_u32)
        request = cbor_post(timed_cbor_body(transport))
        transport.wire.pos.should eq(0)
        Amber::Schema::Parser::ParserRegistry.parse_request(request).should eq({"a" => JSON::Any.new(1_i64)})
        {transport.peeks, transport.skips, transport.reads}.should eq({1_u8, 1_u8, 0_u8})
        transport.wire.pos.should eq(4)
        Amber::Schema::Parser::ParserRegistry.parse_request(request).should eq({"a" => JSON::Any.new(1_i64)})
        transport.wire.read_byte.should eq(0x47_u8)
      end

      it "reads the one-byte empty map with bounded allocation" do
        bytes_allocated_per_call(256) do
          fixed = HTTP::FixedLengthContent.new(IO::Memory.new(Bytes[0xa0]), 1)
          Amber::Schema::Parser::ParserRegistry.parse_request(cbor_post(fixed, 1_u32)).empty?.should be_true
        end.should be < 8_192_u64
      end
    end

    context "just past the boundary: incomplete, absent or over the limit" do
      it "streams at every split before the end and takes a complete view only at the end" do
        # The last byte of the map holds null, false or zero.
        {0xf6_u8 => JSON::Any.new(nil), 0xf4_u8 => JSON::Any.new(false), 0x00_u8 => JSON::Any.new(0_i64)}.each do |last_byte, value|
          {nil, 0_u32, 1_u32, 2_u32, 3_u32, 4_u32}.each do |visible|
            transport = CBORTransport.new(Bytes[0xa1, 0x61, 0x61, last_byte], visible)
            request = cbor_post(timed_cbor_body(transport))
            Amber::Schema::Parser::ParserRegistry.parse_request(request).should eq({"a" => value})
            transport.wire.pos.should eq(4)
            transport.skips.should eq(visible == 4 ? 1_u8 : 0_u8)
            (transport.reads > 0).should eq(visible != 4)
          end
        end
      end

      it "keeps a document one byte over the limit on the bounded reader" do
        transport = CBORTransport.new(Bytes[0xa1, 0x61, 0x61, 0x01], 4_u32)
        request = cbor_post(timed_cbor_body(transport), 3_u32)
        error = expect_raises(Amber::Schema::RequestParseError, "Request parameters exceed the max_document_body_bytes limit of 3.") do
          Amber::Schema::Parser::ParserRegistry.parse_request(request)
        end
        error.http_status.should eq(400)
        error.code.should eq("parameter_limit_exceeded")
        transport.peeks.should eq(0_u8)
      end

      it "refuses a missing or empty map" do
        {nil, HTTP::FixedLengthContent.new(IO::Memory.new, 0)}.each do |body|
          expect_raises(Amber::Schema::CBOR::DecodeError, "Invalid CBOR: unexpected end of input") do
            Amber::Schema::Parser::ParserRegistry.parse_request(cbor_post(body))
          end
        end
      end

      it "advances only through the first trailing byte and keeps the same rejection" do
        transport = CBORTransport.new(Bytes[0xa0, 0x01, 0x02, 0x03], 4_u32)
        request = cbor_post(timed_cbor_body(transport))
        message = "Invalid CBOR: trailing bytes after document"
        first = expect_raises(Amber::Schema::CBOR::DecodeError, message) do
          Amber::Schema::Parser::ParserRegistry.parse_request(request)
        end
        transport.wire.pos.should eq(2)
        expect_raises(Amber::Schema::CBOR::DecodeError, message) do
          Amber::Schema::Parser::ParserRegistry.parse_request(request)
        end.should be(first)
        transport.wire.pos.should eq(2)
      end

      it "leaves the decoder's own cap to refuse a complete view one byte over it" do
        {1_048_576_u32, 1_048_577_u32}.each do |size|
          document = {"" => JSON::Any.new("a" * (size - 7))}
          wire = Amber::Schema::CBOR.encode(document)
          wire.size.should eq(size)
          transport = CBORTransport.new(wire, size)
          request = cbor_post(HTTP::FixedLengthContent.new(transport, size), 1_048_578_u32)
          if size == 1_048_576
            (Amber::Schema::Parser::ParserRegistry.parse_request(request) == document).should be_true
          else
            expect_raises(Amber::Schema::CBOR::DecodeError, "Invalid CBOR: body exceeds 1048576 bytes") do
              Amber::Schema::Parser::ParserRegistry.parse_request(request)
            end
          end
          {transport.peeks, transport.skips, transport.reads}.should eq({1_u8, 1_u8, 0_u8})
        end
      end

      it "answers a connection lost during the view or its skip with 400 and marks the body as failed" do
        {nil, Bytes[0xa1, 0x61, 0x61, 0x01]}.each do |visible|
          transport = LostCBORTransport.new(visible)
          body = timed_cbor_body(transport)
          body.read_failed?.should be_false
          error = expect_raises(Amber::Schema::CBOR::DecodeError, Amber::Support::RefusedBody::UNREADABLE) do
            Amber::Schema::Parser::ParserRegistry.parse_request(cbor_post(body))
          end
          error.http_status.should eq(400)
          transport.peeks.should eq(1_u8)
          body.read_failed?.should be_true
        end
      end

      it "raises the failed read of a file on this server as it is" do
        file = File.tempfile("cbor")
        file.close
        begin
          expect_raises(IO::Error, "Closed stream") do
            Amber::Schema::Parser::ParserRegistry.parse_request(cbor_post(file))
          end
        ensure
          file.delete
        end
      end
    end
  end
end
