require "../../spec_helper"

describe Amber::Schema::CBOR do
  it "round-trips deterministic schema objects" do
    data = {
      "name"   => JSON::Any.new("Amber"),
      "count"  => JSON::Any.new(2_i64),
      "active" => JSON::Any.new(true),
      "tags"   => JSON::Any.new([JSON::Any.new("web"), JSON::Any.new("native")]),
    }

    encoded = Amber::Schema::CBOR.encode(data)
    Amber::Schema::CBOR.decode_object(IO::Memory.new(encoded)).should eq(data)
    Amber::Schema::CBOR.encode(data).should eq(encoded)
  end

  it "rejects duplicate map keys" do
    bytes = Bytes[0xa2, 0x61, 0x61, 0x01, 0x61, 0x61, 0x02]
    expect_raises(Amber::Schema::CBOR::DecodeError, /duplicate map key/) do
      Amber::Schema::CBOR.decode_object(IO::Memory.new(bytes))
    end
  end

  it "rejects indefinite-length documents" do
    expect_raises(Amber::Schema::CBOR::DecodeError, /indefinite-length/) do
      Amber::Schema::CBOR.decode_object(IO::Memory.new(Bytes[0xbf, 0xff]))
    end
  end

  it "rejects trailing data" do
    expect_raises(Amber::Schema::CBOR::DecodeError, /trailing bytes/) do
      Amber::Schema::CBOR.decode_object(IO::Memory.new(Bytes[0xa0, 0x00]))
    end
  end
end

struct CBORFloatingPointRecord
  include Amber::Schema::CBOR::Serializable
  getter value : Float64

  def initialize(@value : Float64)
  end
end

private def cbor_reader(bytes : Bytes) : Amber::Schema::CBOR::Reader
  Amber::Schema::CBOR::Reader.new(IO::Memory.new(bytes))
end

private def expect_cbor_refusal(reason : String, &) : Nil
  error = expect_raises(Amber::Schema::CBOR::DecodeError) { yield }
  error.message.should eq("Invalid CBOR: #{reason}")
  error.code.should eq("invalid_cbor")
  error.http_status.should eq(400)
end

# A definite-length map of *count* pairs (`0xb9` and a two-byte count), keys
# "0", "1", ... each holding 0, so every key is distinct.
private def cbor_map_with_pairs(count : UInt16) : Bytes
  io = IO::Memory.new
  io.write_byte(0xb9_u8)
  io.write_bytes(count, IO::ByteFormat::BigEndian)
  count.times do |index|
    key = index.to_s
    io.write_byte(0x60_u8 | key.bytesize.to_u8)
    io << key
    io.write_byte(0x00_u8)
  end
  io.to_slice
end

# *depth* maps nested under the key "a" (`a1 61 61`), the innermost holding 1.
private def cbor_nested_maps(depth : UInt8) : Bytes
  ("a16161" * depth + "01").hexbytes
end

describe Amber::Schema::CBOR do
  describe "#write_float" do
    it "writes 1.5 in the RFC 8949 section 4.1 preferred form" do
      output = IO::Memory.new
      Amber::Schema::CBOR.write_float(output, 1.5_f32)
      output.to_slice.should eq(Bytes[0xf9, 0x3e, 0x00])
    end

    context "at the boundary: the shortest exact representation in section 4.2.1" do
      it "keeps both zeros, subnormals and finite extrema in typed and tree round trips" do
        {
          {0.0, "f90000"}, {-0.0, "f98000"}, {1.5, "f93e00"},
          {-65504.0, "f9fbff"}, {65504.0, "f97bff"},
          {0.000000059604644775390625, "f90001"},
          {0.000060975551605224609375, "f903ff"},
          {0.00006103515625, "f90400"},
          {0.0000000298023223876953125, "fa33000000"},
          {65536.0, "fa47800000"}, {1.00000011920928955078125, "fa3f800001"},
          {0x00000001_u32.unsafe_as(Float32).to_f64, "fa00000001"},
          {Float32::MAX.to_f64, "fa7f7fffff"},
          {1.0000000000000002, "fb3ff0000000000001"},
          {0x0000000000000001_u64.unsafe_as(Float64), "fb0000000000000001"},
          {Float64::MAX, "fb7fefffffffffffff"},
        }.each do |number, hex|
          expected = ("a16576616c7565" + hex).hexbytes
          record = CBORFloatingPointRecord.new(number)
          record.to_cbor.should eq(expected)
          record.cbor_size.should eq(expected.size)
          tree = {"value" => JSON::Any.new(number)}
          Amber::Schema::CBOR.encode(tree).should eq(expected)
          Amber::Schema::CBOR.encoded_size(JSON::Any.new(tree)).should eq(expected.size)
          actual = Amber::Schema::CBOR.decode_object(expected)["value"].as_f
          actual.unsafe_as(UInt64).should eq(number.unsafe_as(UInt64))
          CBORFloatingPointRecord.from_cbor(expected).value.unsafe_as(UInt64).should eq(number.unsafe_as(UInt64))
        end
      end
    end

    context "just past the boundary: non-finite numbers" do
      it "rejects before writing a head" do
        {Float64::NAN, Float64::INFINITY, -Float64::INFINITY}.each do |number|
          output = IO::Memory.new
          error = expect_raises(ArgumentError) { Amber::Schema::CBOR.write_float(output, number) }
          error.message.should eq("CBOR cannot encode non-finite JSON numbers")
          output.to_slice.should be_empty
        end
      end
    end
  end

  describe "#encoded_size" do
    it "counts the head and two bytes of a half-precision number" do
      Amber::Schema::CBOR.encoded_size(JSON::Any.new(1.5)).should eq(3)
    end

    context "at the boundary: switching to a wider float" do
      it "includes container framing when the value widens" do
        Amber::Schema::CBOR.encoded_size(JSON::Any.new({"v" => JSON::Any.new(65504.0)})).should eq(6)
        Amber::Schema::CBOR.encoded_size(JSON::Any.new({"v" => JSON::Any.new(65505.0)})).should eq(8)
      end
    end

    context "just past the boundary: infinity in a JSON number" do
      it "refuses a non-finite number while sizing" do
        {Float64::NAN, Float64::INFINITY, -Float64::INFINITY}.each do |number|
          error = expect_raises(ArgumentError) { Amber::Schema::CBOR.encoded_size(JSON::Any.new(number)) }
          error.message.should eq("CBOR cannot encode non-finite JSON numbers")
        end
      end
    end
  end

  describe "#float_size" do
    it "counts the initial byte too" do
      Amber::Schema::CBOR.float_size(1.5).should eq(3)
    end

    context "at the boundary: binary16, binary32 and binary64" do
      it "budgets exactly the bytes written at the first wider value" do
        Amber::Schema::CBOR.float_size(65504_f32).should eq(3)
        Amber::Schema::CBOR.float_size(65505_f32).should eq(5)
        Amber::Schema::CBOR.float_size(65505.00000000001).should eq(9)
      end
    end

    context "just past the boundary: a non-finite input" do
      it "refuses infinity during sizing" do
        error = expect_raises(ArgumentError) { Amber::Schema::CBOR.float_size(Float32::INFINITY) }
        error.message.should eq("CBOR cannot encode non-finite JSON numbers")
      end
    end
  end

  context "at the boundary: RFC 8949 sections 3.1 and 4.2.1 integer and head widths" do
    it "uses exact heads and allocates the exact encoded size" do
      {
        {-1_i64, "20"}, {0_i64, "00"}, {23_i64, "17"}, {24_i64, "1818"},
        {255_i64, "18ff"}, {256_i64, "190100"}, {65535_i64, "19ffff"}, {65536_i64, "1a00010000"},
        {4294967295_i64, "1affffffff"}, {4294967296_i64, "1b0000000100000000"},
        {Int64::MIN, "3b7fffffffffffffff"}, {Int64::MAX, "1b7fffffffffffffff"},
      }.each do |number, hex|
        wire = hex.hexbytes
        io = IO::Memory.new
        Amber::Schema::CBOR.write_int(io, number)
        io.to_slice.should eq(wire)
        Amber::Schema::CBOR.encoded_size(JSON::Any.new(number)).should eq(wire.size)
        cbor_reader(wire).read_int.should eq(number)
      end
      reader = cbor_reader("1a7fffffff".hexbytes)
      Amber::Schema::CBOR.read_typed(reader, Int32, reader.read_initial_byte, 0).should eq(Int32::MAX)
      reader = cbor_reader("3a7fffffff".hexbytes)
      Amber::Schema::CBOR.read_typed(reader, Int32, reader.read_initial_byte, 0).should eq(Int32::MIN)
    end
  end

  context "just past the boundary: one integer outside the target" do
    it "reports the exact signed range error" do
      expect_cbor_refusal("negative integer exceeds Int64") { cbor_reader("3b8000000000000000".hexbytes).read_int }
      expect_cbor_refusal("integer exceeds Int64") { cbor_reader("1b8000000000000000".hexbytes).read_int }
      reader = cbor_reader("1a80000000".hexbytes)
      expect_cbor_refusal("integer exceeds Int32") { Amber::Schema::CBOR.read_typed(reader, Int32, reader.read_initial_byte, 0) }
      reader = cbor_reader("3a80000000".hexbytes)
      expect_cbor_refusal("integer exceeds Int32") { Amber::Schema::CBOR.read_typed(reader, Int32, reader.read_initial_byte, 0) }
    end
  end

  context "at the boundary: RFC 8949 sections 3.4 and 10 nesting and collection budgets" do
    it "counts tags and arrays independently and keeps the last legal value" do
      {0_u8, 1_u8, 32_u8}.each do |count|
        wire = ("c0" * count + "01").hexbytes
        cbor_reader(wire).read_json.as_i64.should eq(1)
        reader = cbor_reader(wire)
        Amber::Schema::CBOR.read_typed(reader, Int64, reader.read_initial_byte, 0).should eq(1)
        nested = cbor_reader(("81" * count + "01").hexbytes).read_json
        count.times { nested = nested.as_a.first }
        nested.as_i64.should eq(1)
      end
      cbor_reader(Bytes[0x80]).read_json.as_a.should be_empty
      cbor_reader(("994000" + "00" * 16384).hexbytes).read_json.as_a.size.should eq(16384)
    end
  end

  context "just past the boundary: a 33rd level or item 16385" do
    it "refuses depth and item counts before consuming the rest of the document" do
      tagged = ("c0" * 33 + "01").hexbytes
      expect_cbor_refusal("nesting exceeds 32") { cbor_reader(tagged).read_json }
      reader = cbor_reader(tagged)
      expect_cbor_refusal("nesting exceeds 32") { Amber::Schema::CBOR.read_typed(reader, Int64, reader.read_initial_byte, 0) }
      expect_cbor_refusal("nesting exceeds 32") { cbor_reader(("81" * 33 + "01").hexbytes).read_json }
      expect_cbor_refusal("collection exceeds 16384 items") { cbor_reader(Bytes[0x99, 0x40, 1]).read_json }
    end
  end

  context "at the boundary: a map of 16,384 pairs and maps nested 32 deep" do
    it "reads every pair and the innermost value" do
      cbor_reader(cbor_map_with_pairs(16_384_u16)).read_json.as_h.size.should eq(16_384)
      Amber::Schema::CBOR.decode_typed(Hash(String, Int64), IO::Memory.new(cbor_map_with_pairs(16_384_u16))).size.should eq(16_384)
      nested = cbor_reader(cbor_nested_maps(32_u8)).read_json
      32.times { nested = nested["a"] }
      nested.as_i64.should eq(1)
    end
  end

  context "just past the boundary: a map of 16,385 pairs or maps nested 33 deep" do
    it "refuses the pair count and the depth with their exact messages" do
      expect_cbor_refusal("collection exceeds 16384 items") { cbor_reader(cbor_map_with_pairs(16_385_u16)).read_json }
      expect_cbor_refusal("collection exceeds 16384 items") do
        Amber::Schema::CBOR.decode_typed(Hash(String, Int64), IO::Memory.new(cbor_map_with_pairs(16_385_u16)))
      end
      expect_cbor_refusal("nesting exceeds 32") { cbor_reader(cbor_nested_maps(33_u8)).read_json }
      expect_cbor_refusal("nesting exceeds 32") { Amber::Schema::CBOR.decode_object(cbor_nested_maps(33_u8)) }
    end
  end

  context "at the boundary: length-first map order and key storage under sections 4.2.3 and 5.6" do
    it "sorts both sides of the 32-key threshold and preserves 64- and 65-byte keys" do
      Amber::Schema::CBOR.encode({} of String => JSON::Any).should eq(Bytes[0xa0])
      {1, 32, 33}.each do |count|
        data = {} of String => JSON::Any
        count.times { |i| data[(count - i).to_s] = JSON::Any.new(true) }
        result = Amber::Schema::CBOR.decode_object(Amber::Schema::CBOR.encode(data))
        result.keys.should eq((1..count).map(&.to_s))
        result.should eq(data)
      end
      data = {"" => JSON::Any.new(0_i64), "a" * 64 => JSON::Any.new(1_i64), "a" * 65 => JSON::Any.new(2_i64)}
      Amber::Schema::CBOR.decode_object(Amber::Schema::CBOR.encode(data)).should eq(data)
    end
  end

  context "just past the boundary: non-text map keys" do
    it "rejects integer and byte string keys with the same precise error" do
      {Bytes[0xa1, 1, 1], Bytes[0xa1, 0x41, 0x61, 1]}.each do |bytes|
        expect_cbor_refusal("expected text string") { Amber::Schema::CBOR.decode_object(bytes) }
      end
    end
  end

  context "at the boundary: RFC 8949 section 10 document and text sizes" do
    it "accounts for all seven framing bytes independently of the text limit" do
      Amber::Schema::CBOR.decode_object(Bytes[0xa0]).should be_empty
      cbor_reader(Bytes[0x60]).read_text.should eq("")
      text = "a" * 1_048_569
      wire = Amber::Schema::CBOR.encode({"" => JSON::Any.new(text)})
      wire.size.should eq(1_048_576)
      Amber::Schema::CBOR.decode_object(wire, 1_048_578)[""].as_s.should eq(text)
      io = IO::Memory.new
      Amber::Schema::CBOR.write_text(io, "x" * 1_048_576)
      reader = Amber::Schema::CBOR::Reader.new(IO::Memory.new(io.to_slice), 1_048_581)
      reader.read_text.bytesize.should eq(1_048_576)
    end
  end

  context "just past the boundary: an empty body or one extra byte" do
    it "rejects document and text sizes independently" do
      expect_cbor_refusal("unexpected end of input") { Amber::Schema::CBOR.decode_object(Bytes.empty) }
      wire = Amber::Schema::CBOR.encode({"" => JSON::Any.new("a" * 1_048_570)})
      wire.size.should eq(1_048_577)
      expect_cbor_refusal("body exceeds 1048576 bytes") { Amber::Schema::CBOR.decode_object(wire, 1_048_578) }
      reader = Amber::Schema::CBOR::Reader.new(IO::Memory.new(Bytes[0x7a, 0, 0x10, 0, 1]), 1_048_582)
      expect_cbor_refusal("text string exceeds 1048576 bytes") { reader.read_text }
    end
  end
end

describe "Amber::Schema::CBOR byte string cap (RFC 8949 sections 3.1 and 10)" do
  it "reads 1,048,576 bytes and refuses a declared 1,048,577 with read_bytes and read_bytes_into" do
    wire = IO::Memory.new
    wire.write(Bytes[0x5a, 0x00, 0x10, 0x00, 0x00])
    wire.write(Bytes.new(1_048_576, 0x61_u8))
    one_past = Bytes[0x5a, 0x00, 0x10, 0x00, 0x01]
    buffer = Bytes.new(16)

    Amber::Schema::CBOR::Reader.new(IO::Memory.new(wire.to_slice), 1_048_581).read_bytes.size.should eq(1_048_576)
    Amber::Schema::CBOR::Reader.new(IO::Memory.new(wire.to_slice), 1_048_581).read_bytes_into(buffer).size.should eq(1_048_576)
    expect_cbor_refusal("byte string exceeds 1048576 bytes") do
      Amber::Schema::CBOR::Reader.new(IO::Memory.new(one_past), 1_048_582).read_bytes
    end
    expect_cbor_refusal("byte string exceeds 1048576 bytes") do
      Amber::Schema::CBOR::Reader.new(IO::Memory.new(one_past), 1_048_582).read_bytes_into(buffer)
    end
  end
end

describe Amber::Schema::CBOR::Reader do
  describe "#read_json" do
    it "opens a half float from its initial byte" do
      cbor_reader(Bytes[0xf9, 0xbe, 0x00]).read_json.as_f.should eq(-1.5)
    end

    context "at the boundary: finite binary16 values" do
      it "decodes both signed extrema" do
        cbor_reader(Bytes[0xf9, 0x7b, 0xff]).read_json.as_f.should eq(65504.0)
        cbor_reader(Bytes[0xf9, 0xfb, 0xff]).read_json.as_f.should eq(-65504.0)
      end
    end

    context "just past the boundary: positive infinity" do
      it "rejects the exponent after the largest finite half" do
        error = expect_raises(Amber::Schema::CBOR::DecodeError) { cbor_reader(Bytes[0xf9, 0x7c, 0]).read_json }
        error.message.should eq("Invalid CBOR: non-finite float")
        error.http_status.should eq(400)
      end
    end
  end

  describe "#read_float_after" do
    it "decodes a half-precision value" do
      cbor_reader(Bytes[0x3e, 0]).read_float_after(0xf9_u8).should eq(1.5)
    end

    context "at the boundary: every finite half precision bit pattern" do
      it "round-trips the sign and significand including both signed zeros" do
        65536.times do |bits|
          next if bits & 0x7c00 == 0x7c00
          wire = Bytes[0xf9, (bits >> 8).to_u8, (bits & 0xff).to_u8]
          value = cbor_reader(wire).read_json.as_f
          io = IO::Memory.new
          Amber::Schema::CBOR.write_float(io, value)
          io.to_slice.should eq(wire)
        end
      end
    end

    context "just past the boundary: truncated and non-finite binary16" do
      it "refuses a missing octet, infinities and NaN in both readers" do
        error = expect_raises(Amber::Schema::CBOR::DecodeError) do
          cbor_reader(Bytes[0]).read_float_after(0xf9_u8)
        end
        error.message.should eq("Invalid CBOR: unexpected end of input")
        error.http_status.should eq(400)
        expect_cbor_refusal("unexpected end of input") { cbor_reader(Bytes[0xf9, 0]).read_json }
        {Bytes[0x7c, 0], Bytes[0xfc, 0], Bytes[0x7e, 0]}.each do |payload|
          expect_cbor_refusal("non-finite float") { cbor_reader(payload).read_float_after(0xf9_u8) }
          expect_cbor_refusal("non-finite float") { cbor_reader(Bytes[0xf9, payload[0], payload[1]]).read_json }
        end
      end
    end
  end
end

describe "CBOR serializable key size" do
  it "compiles a 999-byte key and diagnoses the next byte" do
    source = File.expand_path("../../fixtures/cbor_key_limit.cr", __DIR__)
    output = IO::Memory.new
    accepted = Process.run(FixtureCompiler.executable, ["build", "--no-codegen", source], output: output, error: output)
    accepted.success?.should be_true, output.to_s
    refused = Process.run(FixtureCompiler.executable, ["build", "--no-codegen", "-Doversize_cbor_key", source], output: output, error: output)
    refused.success?.should be_false
    output.to_s.should contain("Amber::Schema::CBOR::Serializable keys are at most 999 bytes")
  end
end

describe "Amber::Schema::CBOR::Reader arguments (RFC 8949 section 3)" do
  context "at the boundary: additional information 27 and its eight bytes" do
    {
      {"1b0000000000000001", 1_i64},
      {"1b0000000100000000", 4_294_967_296_i64},
      {"3b0000000100000000", -4_294_967_297_i64},
    }.each do |hex, number|
      it "reads #{hex} as #{number}" do
        cbor_reader(hex.hexbytes).read_int.should eq(number)
        cbor_reader(hex.hexbytes).read_json.as_i64.should eq(number)
      end
    end
  end

  context "just past the boundary: an argument that ends early" do
    {"1b", "1b00", "1b00000001000000"}.each do |hex|
      it "refuses #{hex} because its eight-byte argument is incomplete" do
        expect_cbor_refusal("unexpected end of input") { cbor_reader(hex.hexbytes).read_int }
        expect_cbor_refusal("unexpected end of input") { cbor_reader(hex.hexbytes).read_json }
      end
    end
  end

  context "just past the boundary: additional information 28 to 31" do
    {0x1c_u8, 0x1d_u8, 0x1e_u8, 0x1f_u8}.each do |initial|
      it "refuses the initial byte 0x#{initial.to_s(16)}, whose additional information is #{initial & 0x1f}" do
        # Eight more bytes follow, so the refusal comes from the initial byte.
        wire = Bytes.new(9)
        wire[0] = initial
        reason = "indefinite-length and reserved items are unsupported"
        expect_cbor_refusal(reason) { cbor_reader(wire).read_int }
        expect_cbor_refusal(reason) { cbor_reader(wire).read_json }
      end
    end
  end
end

describe "Amber::Schema::CBOR map keys (RFC 8949 section 5.6)" do
  context "at the boundary: a text key of no bytes" do
    it "reads an empty key beside a key of one letter" do
      Amber::Schema::CBOR.decode_object("a26001616102".hexbytes)
        .should eq({"" => JSON::Any.new(1_i64), "a" => JSON::Any.new(2_i64)})
    end
  end

  context "just past the boundary: a key that is no text string" do
    {
      {"an empty byte string", "a14001"},
      {"the byte string a", "a1416101"},
      {"an empty array", "a18001"},
    }.each do |name, hex|
      it "refuses #{name} as a key" do
        expect_cbor_refusal("expected text string") { Amber::Schema::CBOR.decode_object(hex.hexbytes) }
      end
    end
  end

  context "just past the boundary: a map that ends before a key it declares" do
    {"a1", "a2616101"}.each do |hex|
      it "refuses #{hex} because a declared key is absent" do
        expect_cbor_refusal("unexpected end of input") { Amber::Schema::CBOR.decode_object(hex.hexbytes) }
      end
    end
  end
end

describe "Amber::Schema::CBOR::Reader simple values and floats (RFC 8949 section 3.3)" do
  context "at the boundary: simple values 20, 21 and 22" do
    { {0xf4_u8, false}, {0xf5_u8, true}, {0xf6_u8, nil} }.each do |initial, expected|
      it "reads 0x#{initial.to_s(16)} as #{expected.inspect}" do
        cbor_reader(Bytes[initial]).read_json.raw.should eq(expected)
      end
    end
  end

  context "just past the boundary: simple values 19 and 23, and the others that JSON has no value for" do
    {"f3", "f7", "e0", "f2", "f820", "f8ff", "fc", "ff"}.each do |hex|
      it "refuses #{hex}" do
        expect_cbor_refusal("unsupported simple or floating-point value") { cbor_reader(hex.hexbytes).read_json }
      end
    end
  end

  context "at the boundary: the largest finite float of each width" do
    {
      {"f97bff", 65504.0},
      {"fa7f7fffff", Float32::MAX.to_f64},
      {"fb7fefffffffffffff", Float64::MAX},
    }.each do |hex, number|
      it "reads #{hex}" do
        cbor_reader(hex.hexbytes).read_json.as_f.should eq(number)
      end
    end
  end

  context "just past the boundary: a float without its last byte" do
    {"f97b", "fa7f7fff", "fb7fefffffffffff"}.each do |hex|
      it "refuses #{hex}" do
        expect_cbor_refusal("unexpected end of input") { cbor_reader(hex.hexbytes).read_json }
      end
    end
  end

  context "just past the boundary: infinity and NaN in each width" do
    {
      "f97c00", "f9fc00", "f97e00",
      "fa7f800000", "faff800000", "fa7fc00000",
      "fb7ff0000000000000", "fbfff0000000000000", "fb7ff8000000000000",
    }.each do |hex|
      it "refuses #{hex}" do
        expect_cbor_refusal("non-finite float") { cbor_reader(hex.hexbytes).read_json }
      end
    end
  end
end

describe "Amber::Schema::CBOR.write_head for a text length (RFC 8949 section 4.2.1)" do
  context "at the boundary: the last length of each head width" do
    {
      {0_u64, "60"},
      {23_u64, "77"},
      {255_u64, "78ff"},
      {65_535_u64, "79ffff"},
      {4_294_967_295_u64, "7affffffff"},
      {UInt64::MAX, "7bffffffffffffffff"},
    }.each do |length, hex|
      it "writes #{length} as #{hex}" do
        io = IO::Memory.new
        Amber::Schema::CBOR.write_head(io, 3_u8, length)
        io.to_slice.should eq(hex.hexbytes)
      end
    end
  end

  context "just past the boundary: the first length of each wider head" do
    {
      {24_u64, "7818"},
      {256_u64, "790100"},
      {65_536_u64, "7a00010000"},
      {4_294_967_296_u64, "7b0000000100000000"},
    }.each do |length, hex|
      it "writes #{length} as #{hex}" do
        io = IO::Memory.new
        Amber::Schema::CBOR.write_head(io, 3_u8, length)
        io.to_slice.should eq(hex.hexbytes)
      end
    end
  end
end
