require "../../spec_helper"

# An IO whose bytes `PlaintextWait` can wait on, as a TLS socket's are,
# handing out one queued piece per read.
private class LentReadSpecIO < IO
  def initialize(@list_of_pieces : Array(Bytes))
  end

  def read(slice : Bytes) : Int32
    piece = @list_of_pieces.first?
    return 0 unless piece
    count = Math.min(slice.size, piece.size)
    slice.copy_from(piece[0, count])
    if count == piece.size
      @list_of_pieces.shift
    else
      @list_of_pieces[0] = piece + count
    end
    count
  end

  def write(slice : Bytes) : Nil
  end

  def bytes_waiting : Int32
    @list_of_pieces.first?.try(&.size) || 0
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

class Amber::HTTP2::ServeConnection
  # Reads once, feeds the bytes to the core as the reader does, then
  # raises, as a reader whose `spawn` failed after a lent DATA frame would.
  def read_once_then_raise_for_spec : Nil
    read_socket do |bytes|
      receive(bytes)
      raise LentReadSpecError.new("after a lent DATA frame")
    end
  end

  # Reads once as a reader fiber does: copies what the bodies have not read
  # of the last read's payloads, then reads and feeds the core.
  def read_once_for_spec : Int32
    keep_lent_bytes_before_read
    read_socket { |bytes| receive(bytes) }
  end
end

private def lent_read_spec_headers_frame(stream_id : UInt32, path : String) : Bytes
  list_of_headers = [::Mica::HPACK::Header.new(":method", "POST"), ::Mica::HPACK::Header.new(":scheme", "https"),
                     ::Mica::HPACK::Header.new(":authority", "localhost"), ::Mica::HPACK::Header.new(":path", path)]
  block = ::Mica::HPACK::Encoder.new.encode(list_of_headers)
  ::Mica::HTTP2::HeadersFrame.new(stream_id, block, end_stream: false, end_headers: true).to_slice(max_frame_size: 16_384)
end

private def request_bytes_with_unread_body : Bytes
  io = IO::Memory.new
  io.write(::Mica::HTTP2::PREFACE)
  io.write(::Mica::HTTP2::SettingsFrame.new.to_slice(max_frame_size: 16_384))
  io.write(lent_read_spec_headers_frame(1_u32, "/upload"))
  io.write(::Mica::HTTP2::DataFrame.new(1_u32, "unread body".to_slice).to_slice(max_frame_size: 16_384))
  io.to_slice
end

# A second read as long as the first, so it overwrites every byte the
# first left in the buffer: a DATA frame of "X" on stream 1.
private def overwriting_bytes(bytesize : Int32) : Bytes
  ::Mica::HTTP2::DataFrame.new(1_u32, Bytes.new(bytesize - 9, 'X'.ord.to_u8)).to_slice(max_frame_size: 16_384)
end

private def lent_read_spec_connection(list_of_pieces : Array(Bytes)) : Amber::HTTP2::ServeConnection
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  Amber::HTTP2::ServeConnection.new(LentReadSpecIO.new(list_of_pieces), LentReadSpecHandler.new, policy)
end

private def first_chunk_text(connection : Amber::HTTP2::ServeConnection, stream_id : Int32) : String?
  body = connection.@streams[stream_id]?.try(&.request_body)
  chunk = body.try(&.@first_chunk)
  chunk ? String.new(chunk) : nil
end

describe "Amber::HTTP2::ServeConnection reading into its kept ReadBuffer" do
  it "keeps the bytes a request body has not read when the read's block raised, then the next read overwrote the buffer" do
    first_read = request_bytes_with_unread_body
    connection = lent_read_spec_connection([first_read, overwriting_bytes(first_read.size)])
    expect_raises(LentReadSpecError) { connection.read_once_then_raise_for_spec }
    # The body's lent bytes view the buffer: it is listed for a copy
    # before the next read.
    connection.@list_of_bodies_holding_lent_bytes.size.should eq 1
    connection.read_once_for_spec.should eq first_read.size
    first_chunk_text(connection, 1).should eq "unread body"
  end

  it "reads every read into the one buffer the connection keeps, borrowing none from BufferPool" do
    first_read = request_bytes_with_unread_body
    second_read = overwriting_bytes(first_read.size)
    connection = lent_read_spec_connection([first_read, second_read])
    read_buffer = connection.@read_buffer
    pool = Amber::HTTP2::BufferPool::INSTANCE
    buffers_made_before = pool.count_of_buffers_made
    idle_before = pool.count_of_idle_buffers
    connection.read_once_for_spec.should eq first_read.size
    kept_bytes = read_buffer.bytes
    connection.read_once_for_spec.should eq second_read.size
    connection.@read_buffer.should be(read_buffer)
    read_buffer.bytes.to_unsafe.should eq kept_bytes.to_unsafe
    # The second read went into the kept buffer, over the first.
    read_buffer.bytes[0, second_read.size].should eq second_read
    pool.count_of_buffers_made.should eq buffers_made_before
    pool.count_of_idle_buffers.should eq idle_before
  end
end
