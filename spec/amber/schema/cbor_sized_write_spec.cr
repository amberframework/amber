require "../../spec_helper"

# An output that counts the writes that reach it.
private class CountedWrites < IO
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

# A string value whose encoding, with its three-byte head, is *size* bytes.
private def text_of_encoded_size(size : UInt16) : JSON::Any
  JSON::Any.new("a" * (size - 3))
end

describe Amber::Schema::CBOR do
  describe "#write_sized_json" do
    it "writes the bytes of the value" do
      output = CountedWrites.new
      Amber::Schema::CBOR.write_sized_json(output, JSON.parse(%({"a": 1})), 4_u32)
      output.written.to_slice.should eq Bytes[0xa1, 0x61, 0x61, 0x01]
    end

    context "at the boundary: a value of 1 encoded byte, the shortest" do
      it "reaches the response in one write" do
        output = CountedWrites.new
        Amber::Schema::CBOR.write_sized_json(output, JSON::Any.new(1_i64), 1_u32)
        output.writes.should eq 1_u32
        output.written.to_slice.should eq Bytes[0x01]
      end
    end

    context "at the boundary: a value of 1,024 encoded bytes" do
      it "reaches the response in one write" do
        {1_023_u16, 1_024_u16}.each do |size|
          value = text_of_encoded_size(size)
          output = CountedWrites.new
          Amber::Schema::CBOR.write_sized_json(output, value, Amber::Schema::CBOR.encoded_size(value).to_u32)
          output.writes.should eq 1_u32
          output.written.size.should eq size
          Amber::Schema::CBOR::Reader.new(output.written.rewind).read_json.should eq value
        end
      end
    end

    context "just past the boundary: a value of 1,025 encoded bytes" do
      it "is written piece by piece with the same bytes" do
        value = text_of_encoded_size(1_025_u16)
        output = CountedWrites.new
        Amber::Schema::CBOR.write_sized_json(output, value, 1_025_u32)
        output.writes.should_not eq 1_u32
        Amber::Schema::CBOR::Reader.new(output.written.rewind).read_json.should eq value
      end
    end

    context "just past the boundary: a size one byte shorter than the value" do
      it "raises and writes nothing" do
        { {1_i64, 0_u32}, {100_i64, 1_u32} }.each do |number, size|
          output = CountedWrites.new
          expect_raises(IO::Error, "CBOR output passed its sized buffer") do
            Amber::Schema::CBOR.write_sized_json(output, JSON::Any.new(number), size)
          end
          output.writes.should eq 0_u32
        end
      end
    end

    context "at the boundary: a size of 1,024 bytes, the largest that is compared with the value" do
      it "raises and writes nothing when the value has 1,023 or 1,025" do
        { {1_023_u16, "CBOR output did not fill its sized buffer"}, {1_025_u16, "CBOR output passed its sized buffer"} }.each do |value_size, message|
          output = CountedWrites.new
          expect_raises(IO::Error, message) do
            Amber::Schema::CBOR.write_sized_json(output, text_of_encoded_size(value_size), 1_024_u32)
          end
          output.writes.should eq 0_u32
        end
      end
    end

    context "just past the boundary: a size of 1,025 bytes" do
      it "writes the whole value, also one of 1,024 or 1,026" do
        {1_024_u16, 1_026_u16}.each do |value_size|
          value = text_of_encoded_size(value_size)
          output = CountedWrites.new
          Amber::Schema::CBOR.write_sized_json(output, value, 1_025_u32)
          plain = IO::Memory.new
          Amber::Schema::CBOR.write_json(plain, value)
          plain.size.should eq value_size
          output.written.to_slice.should eq plain.to_slice
        end
      end
    end

    context "just past the boundary: a size one byte longer than the value" do
      it "raises and writes nothing" do
        output = CountedWrites.new
        expect_raises(IO::Error, "CBOR output did not fill its sized buffer") do
          Amber::Schema::CBOR.write_sized_json(output, JSON::Any.new(1_i64), 2_u32)
        end
        output.writes.should eq 0_u32
      end
    end
  end
end
