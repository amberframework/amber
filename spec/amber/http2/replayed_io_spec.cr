require "../../spec_helper"
require "../../support/fragmented_request"

describe Amber::HTTP2::ReplayedIO do
  # RFC 9112 §2.2 requires parsing "as a sequence of octets".
  describe "#peek" do
    it "reports EOF immediately with an empty prefix and empty transport" do
      input = Amber::HTTP2::ReplayedIO.new("".to_slice, IO::Memory.new)
      input.peek.should eq "".to_slice
      input.read_byte.should be_nil
    end

    context "at the boundary: the last byte of the replayed prefix" do
      it "exposes the remaining prefix through its last byte, then the underlying stream" do
        inner = IO::Memory.new("/ HTTP/1.1\r\n")
        input = Amber::HTTP2::ReplayedIO.new("HEAD ".to_slice, inner)
        input.peek.should eq "HEAD ".to_slice
        input.skip(4)
        input.peek.should eq " ".to_slice
        inner.pos.should eq 0
        input.read_byte.should eq ' '.ord.to_u8
        input.peek.should eq "/ HTTP/1.1\r\n".to_slice
        inner.pos.should eq 0
        input.read_byte.should eq '/'.ord.to_u8
        inner.pos.should eq 1
        input.peek.should eq " HTTP/1.1\r\n".to_slice
      end
    end

    context "just past the boundary: the underlying stream has no peek" do
      it "returns to a non-peekable transport after the last replayed byte" do
        inner = FragmentedRequest.new("E", 1_u8, can_peek: false)
        input = Amber::HTTP2::ReplayedIO.new("H".to_slice, inner)
        input.peek.should eq "H".to_slice
        input.read_byte.should eq 'H'.ord.to_u8
        input.peek.should be_nil
        input.read_byte.should eq 'E'.ord.to_u8
        input.read_byte.should be_nil
      end
    end
  end
end
