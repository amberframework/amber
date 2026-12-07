require "../../spec_helper"

# An IO whose bytes `PlaintextWait` can wait on, as a TLS socket's are, so
# a connection reads it into buffers borrowed from `BufferPool`.
private class LentReadSpecIO < IO
  def initialize(@input : Bytes)
  end

  def read(slice : Bytes) : Int32
    count = Math.min(slice.size, @input.size)
    slice.copy_from(@input[0, count])
    @input += count
    count
  end

  def write(slice : Bytes) : Nil
  end

  def bytes_waiting : Int32
    @input.size
  end
end

module Amber::HTTP2::PlaintextWait
  def self.wait_for_plaintext(io : LentReadSpecIO) : Int32?
    io.bytes_waiting
  end
end

private class LentReadSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
  end
end

private class LentReadSpecError < Exception
end

# Reads once, feeds the bytes to the core as the reader does, then raises,
# as a reader whose `spawn` failed after a lent DATA frame would.
class Amber::HTTP2::ServeConnection
  def read_once_then_raise_for_spec : Nil
    read_socket do |bytes|
      receive(bytes)
      raise LentReadSpecError.new("after a lent DATA frame")
    end
  end
end

private def request_bytes_with_unread_body : Bytes
  io = IO::Memory.new
  io.write(::Mica::HTTP2::PREFACE)
  io.write(::Mica::HTTP2::SettingsFrame.new.to_slice(max_frame_size: 16_384))
  list_of_headers = [::Mica::HPACK::Header.new(":method", "POST"), ::Mica::HPACK::Header.new(":scheme", "https"),
                     ::Mica::HPACK::Header.new(":authority", "localhost"), ::Mica::HPACK::Header.new(":path", "/upload")]
  block = ::Mica::HPACK::Encoder.new.encode(list_of_headers)
  io.write(::Mica::HTTP2::HeadersFrame.new(1_u32, block, end_stream: false, end_headers: true).to_slice(max_frame_size: 16_384))
  io.write(::Mica::HTTP2::DataFrame.new(1_u32, "unread body".to_slice).to_slice(max_frame_size: 16_384))
  io.to_slice
end

describe "Amber::HTTP2::ServeConnection reading into pooled buffers" do
  it "holds a read buffer a request body still views when the read's block raises" do
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    connection = Amber::HTTP2::ServeConnection.new(LentReadSpecIO.new(request_bytes_with_unread_body), LentReadSpecHandler.new, policy)
    pool = Amber::HTTP2::BufferPool::INSTANCE
    small_idle_before, _ = pool.count_of_idle_buffers
    expect_raises(LentReadSpecError) { connection.read_once_then_raise_for_spec }
    # The body's lent bytes view the buffer, so it stays with the
    # connection instead of going back to the pool.
    small_idle_after, _ = pool.count_of_idle_buffers
    small_idle_after.should eq Math.max(small_idle_before - 1, 0)
    connection.@lent_read_buffer.should_not be_nil
    connection.@list_of_bodies_holding_lent_bytes.size.should eq 1
  end
end
