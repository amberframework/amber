require "../../spec_helper"
require "../../../src/amber/http2/replayed_io"

describe Amber::HTTP2::ReplayedIO do
  describe "#peek" do
    it "keeps the prefix available across repeated peeks" do
      tail = IO::Memory.new("/ HTTP/1.1\r\n")
      reader = Amber::HTTP2::ReplayedIO.new("GET ".to_slice, tail)
      reader.peek.should eq "GET ".to_slice
      reader.peek.should eq "GET ".to_slice
      tail.pos.should eq 0_u8
    end

    context "at the boundary: the last replayed byte" do
      it "exposes LF only after the last replayed byte is consumed" do
        tail = IO::Memory.new("\nHost: x\r\n\r\n")
        reader = Amber::HTTP2::ReplayedIO.new("1\r".to_slice, tail)
        reader.peek.should eq "1\r".to_slice
        reader.read_byte.should eq 49_u8
        reader.peek.should eq "\r".to_slice
        tail.pos.should eq 0_u8
        reader.read_byte.should eq 13_u8
        reader.peek.should eq "\nHost: x\r\n\r\n".to_slice
        tail.pos.should eq 0_u8
        reader.read_byte.should eq 10_u8
        tail.pos.should eq 1_u8
        reader.peek.should eq "Host: x\r\n\r\n".to_slice
      end
    end

    context "just past the boundary: no bytes left to replay" do
      it "reports EOF with an empty prefix and an empty connection" do
        reader = Amber::HTTP2::ReplayedIO.new("".to_slice, IO::Memory.new)
        reader.peek.should eq "".to_slice
        reader.read_byte.should be_nil
      end

      it "exposes the connection after consuming the only byte" do
        tail = IO::Memory.new("b")
        reader = Amber::HTTP2::ReplayedIO.new("a".to_slice, tail)
        reader.read_byte.should eq 97_u8
        reader.peek.should eq "b".to_slice
        reader.read_byte.should eq 98_u8
        reader.peek.should eq "".to_slice
        reader.read_byte.should be_nil
      end
    end
  end
end
