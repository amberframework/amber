require "../../spec_helper"

# A request body that counts the calls that reach it. A peek shows at most
# *bytes_per_peek* bytes, as a connection's buffer does.
private class CountedBody < IO
  getter calls = 0_u32

  def initialize(bytes : Bytes, @bytes_per_peek : UInt8 = UInt8::MAX)
    @bytes = IO::Memory.new(bytes)
  end

  def read(slice : Bytes) : Int32
    @calls += 1_u32
    @bytes.read(slice)
  end

  def peek : Bytes
    @calls += 1_u32
    shown = @bytes.peek
    shown[0, Math.min(shown.size, @bytes_per_peek)]
  end

  def skip(bytes_count : Int) : Nil
    @calls += 1_u32
    @bytes.skip(bytes_count)
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("read-only")
  end
end

# A response output that counts the writes that reach it.
private class CountedOutput < IO
  getter writes = 0_u32
  getter written = IO::Memory.new

  def read(slice : Bytes) : NoReturn
    raise IO::Error.new("write-only")
  end

  def write(slice : Bytes) : Nil
    @writes += 1_u32
    @written.write(slice)
  end
end

struct CBORRequestIOLetterCounts
  include Amber::Schema::CBOR::Serializable

  getter a : Int64
  getter b : Int64
  getter c : Int64

  def initialize(@a : Int64, @b : Int64, @c : Int64)
  end
end

# Counts how often a decoded value was handed to its type.
struct CBORHookedLetter
  include Amber::Schema::CBOR::Serializable

  class_property hook_runs = 0_u8

  getter a : Int64

  protected def after_initialize : Nil
    @@hook_runs += 1_u8
  end
end

private class CBORNoteController < Amber::Controller::Base
  def show : Nil
    respond_with({title: "latest", votes: 3, tags: ["mobile", "priority"]}, format: :cbor)
  end

  def no_content : Nil
    respond_with(nil, format: :cbor)
  end

  def validated : Nil
    render_validated({"votes" => JSON::Any.new(3_i64)})
  end
end

describe "CBOR calls to a request's body and a response's output" do
  it "reads a document with a peek, a skip, a read, and a look and a read for trailing bytes, however many values it holds" do
    {3_u8, 26_u8}.each do |count|
      fields = {} of String => JSON::Any
      count.times { |index| fields[('a' + index).to_s] = JSON::Any.new(1_i64) }
      body = CountedBody.new(Amber::Schema::CBOR.encode(fields))
      Amber::Schema::CBOR.decode_object(body).should eq(fields)
      body.calls.should eq 5_u32
    end

    typed_body = CountedBody.new(CBORRequestIOLetterCounts.new(1, 2, 3).to_cbor)
    CBORRequestIOLetterCounts.from_cbor(typed_body).should eq CBORRequestIOLetterCounts.new(1, 2, 3)
    typed_body.calls.should eq 5_u32
  end

  it "reads an empty map, one byte, with a peek and a read, and the same for trailing bytes" do
    body = CountedBody.new(Bytes[0xa0])
    Amber::Schema::CBOR.decode_object(body).should eq({} of String => JSON::Any)
    body.calls.should eq 4_u32
  end

  it "reads a document spread over two buffers with at most a peek, a skip and a read for each, and a look and a read for trailing bytes" do
    fields = {} of String => JSON::Any
    26_u8.times { |index| fields[('a' + index).to_s] = JSON::Any.new(1_i64) }
    encoded = Amber::Schema::CBOR.encode(fields)
    encoded.size.should eq 80

    # Two halves, then a second buffer of two bytes, then one of a single byte,
    # which leaves nothing to skip.
    { {40_u8, 8_u32}, {78_u8, 8_u32}, {79_u8, 7_u32} }.each do |bytes_per_peek, calls|
      body = CountedBody.new(encoded, bytes_per_peek)
      Amber::Schema::CBOR.decode_object(body).should eq(fields)
      body.calls.should eq calls
    end
  end

  it "hands a short response to its output in one write" do
    context = create_context(HTTP::Request.new("GET", "/notes/latest"))
    output = CountedOutput.new
    context.response.output = output
    controller = CBORNoteController.new(context)
    controller.run_before_filter(:show)
    controller.show

    output.writes.should eq 1_u32
    context.response.headers["Content-Length"].should eq output.written.size.to_s
    Amber::Schema::CBOR.decode_object(output.written.rewind).should eq({
      "title" => JSON::Any.new("latest"),
      "votes" => JSON::Any.new(3_i64),
      "tags"  => JSON::Any.new([JSON::Any.new("mobile"), JSON::Any.new("priority")]),
    })
  end

  it "hands an answer without data and one of render_validated to the output in one write" do
    {"no_content" => Bytes[0xa0], "validated" => Bytes[0xa1, 0x65, 0x76, 0x6f, 0x74, 0x65, 0x73, 0x03]}.each do |action, wire|
      context = create_context(HTTP::Request.new("GET", "/notes/latest", HTTP::Headers{"Accept" => "application/cbor"}))
      output = CountedOutput.new
      context.response.output = output
      controller = CBORNoteController.new(context)
      if action == "validated"
        controller.run_before_filter(:validated)
        controller.validated
      else
        controller.run_before_filter(:no_content)
        controller.no_content
      end

      output.writes.should eq 1_u32
      output.written.to_slice.should eq wire
      context.response.headers["Content-Type"].should eq "application/cbor"
      context.response.headers["Content-Length"].should eq wire.size.to_s
    end
  end

  it "raises the body's own limit before what the byte past that limit means" do
    # A map of one pair whose value, the fourth byte, is a reserved one.
    bytes = Bytes[0xa1, 0x61, 0x61, 0xfc]
    expect_raises(Amber::Schema::CBOR::DecodeError, "Invalid CBOR: unsupported simple or floating-point value") do
      Amber::Schema::CBOR.decode_object(Amber::Router::Parsers::BoundedIO.new(IO::Memory.new(bytes), 4_u64, "max_body"))
    end
    expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_body limit of 3.") do
      Amber::Schema::CBOR.decode_object(Amber::Router::Parsers::BoundedIO.new(IO::Memory.new(bytes), 3_u64, "max_body"))
    end
  end

  it "stops at the body's own limit where the limit stands, before the decoded value is used" do
    reserved_value = IO::Memory.new(Bytes[0xa1, 0x61, 0x61, 0xfc])
    expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_body limit of 3.") do
      Amber::Schema::CBOR.decode_object(Amber::Router::Parsers::BoundedIO.new(reserved_value, 3_u64, "max_body"))
    end
    reserved_value.pos.should eq 4

    CBORHookedLetter.hook_runs = 0_u8
    document = IO::Memory.new(Bytes[0xa1, 0x61, 0x61, 0x01])
    CBORHookedLetter.from_cbor(Amber::Router::Parsers::BoundedIO.new(document, 4_u64, "max_body")).a.should eq 1_i64
    document.pos.should eq 4
    CBORHookedLetter.hook_runs.should eq 1_u8

    document.rewind
    expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_body limit of 3.") do
      CBORHookedLetter.from_cbor(Amber::Router::Parsers::BoundedIO.new(document, 3_u64, "max_body"))
    end
    document.pos.should eq 4
    CBORHookedLetter.hook_runs.should eq 1_u8
  end

  it "reads a document split over the chunks of a chunked body and leaves the next request" do
    wire = Amber::Schema::CBOR.encode({"name" => JSON::Any.new("Amber")})
    chunked = String.build do |io|
      wire.each do |byte|
        io << "1\r\n"
        io.write_byte(byte)
        io << "\r\n"
      end
      io << "0\r\n\r\nNEXT"
    end
    connection = IO::Memory.new(chunked)
    Amber::Schema::CBOR.decode_object(HTTP::ChunkedContent.new(connection)).should eq({"name" => JSON::Any.new("Amber")})
    connection.gets_to_end.should eq "NEXT"
  end
end
