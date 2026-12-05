require "../../spec_helper"

describe Amber::HTTP2::ReadBuffer do
  it "starts at the small size, which holds what a client sends at rest" do
    Amber::HTTP2::ReadBuffer.new.bytes.size.should eq Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE
    Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE.should eq 4_095
  end

  it "keeps the small size while reads fit in it" do
    read_buffer = Amber::HTTP2::ReadBuffer.new
    100.times { read_buffer.record_read(Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE - 1) }
    read_buffer.bytes.size.should eq Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE
  end

  it "grows to about one TLS record once a read fills it" do
    read_buffer = Amber::HTTP2::ReadBuffer.new
    read_buffer.record_read(Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE)
    read_buffer.bytes.size.should eq 16_383
    # A full large read keeps it at that size.
    read_buffer.record_read(read_buffer.bytes.size)
    read_buffer.bytes.size.should eq 16_383
  end

  it "goes back to the small size after SMALL_READS_BEFORE_SHRINKING small reads in a row, and not before" do
    read_buffer = Amber::HTTP2::ReadBuffer.new
    read_buffer.record_read(Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE)
    (Amber::HTTP2::ReadBuffer::SMALL_READS_BEFORE_SHRINKING - 1).times { read_buffer.record_read(100) }
    # A read over the small size starts the count again.
    read_buffer.record_read(Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE + 1)
    (Amber::HTTP2::ReadBuffer::SMALL_READS_BEFORE_SHRINKING - 1).times { read_buffer.record_read(100) }
    read_buffer.bytes.size.should eq Amber::HTTP2::ReadBuffer::LARGE_BYTESIZE
    read_buffer.record_read(100)
    read_buffer.bytes.size.should eq Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE
  end
end

it "costs the collector no more than the pages its bytes fill" do
  # Boehm adds a byte to each object; a size on a page boundary would
  # take a whole extra page.
  {Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE, Amber::HTTP2::ReadBuffer::LARGE_BYTESIZE}.each do |bytesize|
    (bytesize % 4_096).should eq 4_095
  end
end
