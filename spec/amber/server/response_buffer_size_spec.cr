require "../../spec_helper"

# Every constructor a response buffer size enters through refuses a size
# outside 4096..1048576 by name before it allocates, so the `Int32` that
# `IO::Buffered` gets is always in range (decision 0057).

private class AnsweringOkForBufferSize
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.print "ok"
  end
end

private LARGEST_BUFFER_BYTESIZE   = Amber::Server::RequestSlotPool::MAX_BUFFER_BYTESIZE
private SMALLEST_BUFFER_BYTESIZE  = Amber::Server::RequestSlotPool::MIN_BUFFER_BYTESIZE
private LIST_OF_REFUSED_BYTESIZES = [4_095_u32, 1_048_577_u32, Int32::MAX.to_u32 + 1, UInt32::MAX]

private def refused_buffer_message(value : UInt32) : String
  "Response buffer size must be between 4096 and 1048576, got #{value}"
end

private def spec_reaper : Amber::Server::ConnectionReaper
  Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
end

private def spec_http2_config : Amber::Configuration::HTTP2Config
  Amber::Configuration::HTTP2Config.new
end

describe Amber::Server::RequestSlotPool do
  describe ".buffer_bytesize_within_range" do
    it "returns 32,768" do
      Amber::Server::RequestSlotPool.buffer_bytesize_within_range(32_768_u32).should eq 32_768_u32
    end

    context "at the boundary: 4096 and 1048576" do
      it "returns each" do
        Amber::Server::RequestSlotPool.buffer_bytesize_within_range(SMALLEST_BUFFER_BYTESIZE).should eq 4_096_u32
        Amber::Server::RequestSlotPool.buffer_bytesize_within_range(LARGEST_BUFFER_BYTESIZE).should eq 1_048_576_u32
      end
    end

    context "just past the boundary: 4095, 1048577, Int32::MAX + 1 and UInt32::MAX" do
      it "raises ArgumentError with the whole message" do
        LIST_OF_REFUSED_BYTESIZES.each do |value|
          error = expect_raises(ArgumentError) { Amber::Server::RequestSlotPool.buffer_bytesize_within_range(value) }
          error.message.should eq refused_buffer_message(value)
          error.should_not be_a OverflowError
        end
      end
    end
  end
end

describe Amber::Server::RequestSlotSource do
  describe ".new" do
    it "keeps the size it is given without a pool" do
      Amber::Server::RequestSlotSource.new(nil, 8_192_u32).buffer_bytesize.should eq 8_192_u32
    end

    context "at the boundary: 1048576 without a pool" do
      it "keeps it" do
        Amber::Server::RequestSlotSource.new(nil, LARGEST_BUFFER_BYTESIZE).buffer_bytesize.should eq 1_048_576_u32
      end
    end

    context "just past the boundary: 4095, 1048577, Int32::MAX + 1 and UInt32::MAX without a pool" do
      it "raises ArgumentError with the whole message" do
        LIST_OF_REFUSED_BYTESIZES.each do |value|
          error = expect_raises(ArgumentError) { Amber::Server::RequestSlotSource.new(nil, value) }
          error.message.should eq refused_buffer_message(value)
          error.should_not be_a OverflowError
        end
      end
    end
  end
end

describe Amber::Server::RequestLoop do
  describe ".new" do
    it "keeps the size it is given without a pool" do
      Amber::Server::RequestLoop.new(AnsweringOkForBufferSize.new, nil, 8_192_u32).buffer_bytesize.should eq 8_192_u32
    end

    context "at the boundary: 1048576 without a pool" do
      it "keeps it, through either constructor" do
        Amber::Server::RequestLoop.new(AnsweringOkForBufferSize.new, nil, LARGEST_BUFFER_BYTESIZE).buffer_bytesize.should eq 1_048_576_u32
        Amber::Server::RequestLoop.new(nil, LARGEST_BUFFER_BYTESIZE) { }.buffer_bytesize.should eq 1_048_576_u32
      end
    end

    context "just past the boundary: 4095, 1048577, Int32::MAX + 1 and UInt32::MAX without a pool" do
      it "raises ArgumentError with the whole message, through either constructor" do
        LIST_OF_REFUSED_BYTESIZES.each do |value|
          error = expect_raises(ArgumentError) { Amber::Server::RequestLoop.new(AnsweringOkForBufferSize.new, nil, value) }
          error.message.should eq refused_buffer_message(value)
          error = expect_raises(ArgumentError) { Amber::Server::RequestLoop.new(nil, value) { } }
          error.message.should eq refused_buffer_message(value)
          error.should_not be_a OverflowError
        end
      end
    end
  end
end

describe Amber::Server::RequestProcessorWithDeadlines do
  describe ".new" do
    it "keeps the size it is given without a pool" do
      Amber::Server::RequestProcessorWithDeadlines.new(AnsweringOkForBufferSize.new, spec_reaper, nil, 8_192_u32).@buffer_bytesize.should eq 8_192_u32
    end

    context "at the boundary: 1048576 without a pool" do
      it "keeps it" do
        Amber::Server::RequestProcessorWithDeadlines.new(AnsweringOkForBufferSize.new, spec_reaper, nil, LARGEST_BUFFER_BYTESIZE).@buffer_bytesize.should eq 1_048_576_u32
      end
    end

    context "just past the boundary: 4095, 1048577, Int32::MAX + 1 and UInt32::MAX without a pool" do
      it "raises ArgumentError with the whole message" do
        LIST_OF_REFUSED_BYTESIZES.each do |value|
          error = expect_raises(ArgumentError) { Amber::Server::RequestProcessorWithDeadlines.new(AnsweringOkForBufferSize.new, spec_reaper, nil, value) }
          error.message.should eq refused_buffer_message(value)
          error.should_not be_a OverflowError
        end
      end
    end
  end
end

describe Amber::HTTP2::DualProtocolServer do
  describe ".new" do
    it "gives its HTTP/2 output pool the size it is given" do
      server = Amber::HTTP2::DualProtocolServer.new(AnsweringOkForBufferSize.new, spec_http2_config, nil, 8_192_u32)
      server.@response_pool.buffer_bytesize.should eq 8_192_u32
    end

    context "at the boundary: 1048576 without a pool" do
      it "keeps it" do
        server = Amber::HTTP2::DualProtocolServer.new(AnsweringOkForBufferSize.new, spec_http2_config, nil, LARGEST_BUFFER_BYTESIZE)
        server.@response_pool.buffer_bytesize.should eq 1_048_576_u32
      end
    end

    context "just past the boundary: 4095, 1048577, Int32::MAX + 1 and UInt32::MAX without a pool" do
      it "raises ArgumentError with the whole message" do
        LIST_OF_REFUSED_BYTESIZES.each do |value|
          error = expect_raises(ArgumentError) { Amber::HTTP2::DualProtocolServer.new(AnsweringOkForBufferSize.new, spec_http2_config, nil, value) }
          error.message.should eq refused_buffer_message(value)
          error.should_not be_a OverflowError
        end
      end
    end
  end
end

describe Amber::Server::HTTPServerWithConnectionLimits do
  describe ".new" do
    it "gives its HTTP/2 output pool the size it is given" do
      server = Amber::Server::HTTPServerWithConnectionLimits.new(AnsweringOkForBufferSize.new, spec_http2_config, nil, buffer_bytesize: 8_192_u32)
      server.@response_pool.buffer_bytesize.should eq 8_192_u32
    end

    context "at the boundary: 1048576 without a pool" do
      it "keeps it" do
        server = Amber::Server::HTTPServerWithConnectionLimits.new(AnsweringOkForBufferSize.new, spec_http2_config, nil, buffer_bytesize: LARGEST_BUFFER_BYTESIZE)
        server.@response_pool.buffer_bytesize.should eq 1_048_576_u32
      end
    end

    context "just past the boundary: 4095, 1048577, Int32::MAX + 1 and UInt32::MAX without a pool" do
      it "raises ArgumentError with the whole message" do
        LIST_OF_REFUSED_BYTESIZES.each do |value|
          error = expect_raises(ArgumentError) { Amber::Server::HTTPServerWithConnectionLimits.new(AnsweringOkForBufferSize.new, spec_http2_config, nil, buffer_bytesize: value) }
          error.message.should eq refused_buffer_message(value)
          error.should_not be_a OverflowError
        end
      end
    end
  end
end

describe Amber::HTTP2::ResponsePool do
  describe ".new" do
    it "keeps the size and capacity it is given" do
      pool = Amber::HTTP2::ResponsePool.new(capacity: 8_u16, buffer_bytesize: 8_192_u32)
      pool.buffer_bytesize.should eq 8_192_u32
      pool.capacity.should eq 8_u16
    end

    context "at the boundary: buffer 1048576, and capacity 65535 (UInt16::MAX)" do
      it "keeps each" do
        Amber::HTTP2::ResponsePool.new(buffer_bytesize: LARGEST_BUFFER_BYTESIZE).buffer_bytesize.should eq 1_048_576_u32
        Amber::HTTP2::ResponsePool.new(capacity: UInt16::MAX).capacity.should eq 65_535_u16
      end
    end

    context "just past the boundary: buffer 4095, 1048577, Int32::MAX + 1 and UInt32::MAX" do
      it "raises ArgumentError with the whole message" do
        LIST_OF_REFUSED_BYTESIZES.each do |value|
          error = expect_raises(ArgumentError) { Amber::HTTP2::ResponsePool.new(buffer_bytesize: value) }
          error.message.should eq refused_buffer_message(value)
          error.should_not be_a OverflowError
        end
      end
    end

    context "just past the boundary: capacity 65536 held in a wider integer" do
      it "is refused where it is narrowed to the capacity's UInt16" do
        wider_capacity = UInt16::MAX.to_u32 + 1
        error = expect_raises(OverflowError) { Amber::HTTP2::ResponsePool.new(capacity: wider_capacity.to_u16) }
        error.message.should eq "Arithmetic overflow"
      end
    end
  end
end

describe Amber::HTTP2::StreamResponse::PooledStreamOutput do
  describe ".new" do
    it "allocates a lease of the size it is given" do
      Amber::HTTP2::StreamResponse::PooledStreamOutput.new(nil, 8_192_u32).lease.bytesize.should eq 8_192_u32
    end

    context "at the boundary: 1048576" do
      it "allocates a lease of 1048576 bytes" do
        Amber::HTTP2::StreamResponse::PooledStreamOutput.new(nil, LARGEST_BUFFER_BYTESIZE).lease.bytesize.should eq 1_048_576_u32
      end
    end

    context "just past the boundary: 4095, 1048577, Int32::MAX + 1 and UInt32::MAX" do
      it "raises ArgumentError with the whole message before it allocates" do
        LIST_OF_REFUSED_BYTESIZES.each do |value|
          error = expect_raises(ArgumentError) { Amber::HTTP2::StreamResponse::PooledStreamOutput.new(nil, value) }
          error.message.should eq refused_buffer_message(value)
          error.should_not be_a OverflowError
        end
      end
    end
  end
end
