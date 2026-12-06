require "../../spec_helper"

describe Amber::HTTP2::BufferPool do
  it "hands out a small buffer for up to SMALL_BYTESIZE bytes and a large one above it" do
    pool = Amber::HTTP2::BufferPool.new
    pool.take(1).size.should eq Amber::HTTP2::BufferPool::SMALL_BYTESIZE
    pool.take(Amber::HTTP2::BufferPool::SMALL_BYTESIZE).size.should eq Amber::HTTP2::BufferPool::SMALL_BYTESIZE
    pool.take(Amber::HTTP2::BufferPool::SMALL_BYTESIZE + 1).size.should eq Amber::HTTP2::BufferPool::LARGE_BYTESIZE
    pool.take(Amber::HTTP2::BufferPool::LARGE_BYTESIZE + 1).size.should eq Amber::HTTP2::BufferPool::LARGE_BYTESIZE + 1
  end

  it "lends a buffer it was given back again" do
    pool = Amber::HTTP2::BufferPool.new
    small = pool.take(10)
    large = pool.take(20_000)
    pool.give_back(small)
    pool.give_back(large)
    pool.count_of_idle_buffers.should eq({1, 1})
    pool.take(100).to_unsafe.should eq small.to_unsafe
    pool.take(10_000).to_unsafe.should eq large.to_unsafe
    pool.count_of_idle_buffers.should eq({0, 0})
  end

  it "keeps neither a buffer of another size nor more than MAX_IDLE_BUFFERS_PER_SIZE" do
    pool = Amber::HTTP2::BufferPool.new
    pool.give_back(Bytes.new(100))
    pool.give_back(pool.take(Amber::HTTP2::BufferPool::LARGE_BYTESIZE + 1))
    pool.count_of_idle_buffers.should eq({0, 0})
    list_of_buffers = Array.new(Amber::HTTP2::BufferPool::MAX_IDLE_BUFFERS_PER_SIZE + 2) { Bytes.new(Amber::HTTP2::BufferPool::SMALL_BYTESIZE) }
    list_of_buffers.each { |buffer| pool.give_back(buffer) }
    pool.count_of_idle_buffers.should eq({Amber::HTTP2::BufferPool::MAX_IDLE_BUFFERS_PER_SIZE, 0})
  end
end

describe Amber::HTTP2::PlaintextWait do
  it "cannot wait on an IO with no plaintext of its own, so the caller reads into its buffer" do
    Amber::HTTP2::PlaintextWait.wait_for_plaintext(IO::Memory.new("bytes")).should be_nil
  end
end
