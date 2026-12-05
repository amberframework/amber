require "../../spec_helper"
require "../../support/http2_test_client"

# Passes reads and writes through to a socket and records the size of each
# slice a read was asked to fill.
private class ReadSizeRecordingIO < IO
  getter list_of_read_sizes = [] of Int32

  def initialize(@socket : TCPSocket)
  end

  def read(slice : Bytes) : Int32
    @list_of_read_sizes << slice.size
    @socket.read(slice)
  end

  def write(slice : Bytes) : Nil
    @socket.write(slice)
  end

  def flush
    @socket.flush
  end

  def close
    @socket.close
  end

  def closed? : Bool
    @socket.closed?
  end
end

# Answers with the size of the request body.
private class BodySizeHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    body = context.request.body
    context.response.print(body ? body.getb_to_end.size : 0)
  end
end

# Serves one connection over the IO *wrap* makes from the accepted socket,
# and yields the client and the accepted socket.
private def serving_one_connection(wrap : TCPSocket -> IO, &)
  listener = TCPServer.new("127.0.0.1", 0)
  begin
    client_socket = TCPSocket.new("127.0.0.1", listener.local_address.port)
    client_socket.tcp_nodelay = true
    accepted = listener.accept
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    connection = Amber::HTTP2::ServeConnection.new(wrap.call(accepted), BodySizeHandler.new, policy)
    has_ended = Channel(Nil).new(1)
    spawn(name: "read buffer spec connection") do
      connection.perform
      has_ended.send(nil)
    end
    client = HTTP2TestClient.new(client_socket)
    yield client, accepted
    client.close
    select
    when has_ended.receive
    when timeout(10.seconds)
      raise "the connection did not end"
    end
  ensure
    listener.close
  end
end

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

  it "grows to hold a whole TLS record and a whole full-size frame once a read fills it" do
    read_buffer = Amber::HTTP2::ReadBuffer.new
    read_buffer.record_read(Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE)
    read_buffer.bytes.size.should eq 24_575
    # A TLS record's largest plaintext, and a frame of the default
    # SETTINGS_MAX_FRAME_SIZE with its 9-byte header.
    read_buffer.bytes.size.should be >= 16_384
    read_buffer.bytes.size.should be >= 9 + 16_384
    # A full large read keeps it at that size.
    read_buffer.record_read(read_buffer.bytes.size)
    read_buffer.bytes.size.should eq 24_575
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

  it "costs the collector no more than the heap its bytes fill" do
    # Boehm adds a byte to each object; a size at a multiple of 4 KiB
    # (8 KiB above 8 KiB) would take a whole extra step.
    (Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE % 4_096).should eq 4_095
    (Amber::HTTP2::ReadBuffer::LARGE_BYTESIZE % 8_192).should eq 8_191
  end

  describe "as a connection reads its socket" do
    it "reads into the small size at rest, the large size after a read fills that, and the small size after 16 small reads" do
      recorder = nil
      serving_one_connection(->(socket : TCPSocket) do
        recording_io = ReadSizeRecordingIO.new(socket)
        recorder = recording_io
        recording_io.as(IO)
      end) do |client, _|
        client.response(client.send_request("GET", "/")).body_text.should eq "0"
        # A 60,000-byte body fills reads of the small size.
        client.response(client.send_request("POST", "/", body: Bytes.new(60_000, 1_u8))).body_text.should eq "60000"
        20.times { client.response(client.send_request("GET", "/")).body_text.should eq "0" }
      end
      # A local copy: the closure above captured *recorder*, so it does not narrow.
      recorded = recorder
      if recorded.is_a?(ReadSizeRecordingIO)
        list_of_sizes = recorded.list_of_read_sizes
        list_of_sizes.first.should eq Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE
        list_of_sizes.uniq.sort.should eq [Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE, Amber::HTTP2::ReadBuffer::LARGE_BYTESIZE]
        list_of_sizes.last.should eq Amber::HTTP2::ReadBuffer::SMALL_BYTESIZE
      else
        fail "the connection was never served"
      end
    end

    it "reads a plaintext socket directly, so its IO::Buffered read buffer is never made" do
      serving_one_connection(->(socket : TCPSocket) do
        socket.sync = false
        socket.as(IO)
      end) do |client, accepted|
        client.response(client.send_request("GET", "/")).body_text.should eq "0"
        client.response(client.send_request("POST", "/", body: Bytes.new(60_000, 1_u8))).body_text.should eq "60000"
        accepted.read_buffering?.should be_false
        accepted.@in_buffer.null?.should be_true
      end
    end
  end
end
