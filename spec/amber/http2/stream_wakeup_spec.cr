require "../../spec_helper"

# An ordinary request stream has one fiber, which waits in one place at a
# time, so it carries one wakeup; only a tunnel (a WebSocket, RFC 8441),
# with a fiber reading while another sends, gets a second one. A server
# stream makes its one wakeup at its first wait, which most never reach.

private class StreamWakeupSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
  end
end

private STREAM_WAKEUP_SPEC_COUNT = 10_000

# The bytes allocated per call of the block, over `STREAM_WAKEUP_SPEC_COUNT`
# calls.
private def allocated_bytes_per_call(&) : Int64
  GC.collect
  before = GC.stats.total_bytes
  STREAM_WAKEUP_SPEC_COUNT.times { |index| yield index }
  (GC.stats.total_bytes - before).to_i64 // STREAM_WAKEUP_SPEC_COUNT
end

private def channel_bytesize : Int64
  allocated_bytes_per_call { Channel(Nil).new(1) }
end

describe "the wakeups of an HTTP/2 stream" do
  it "allocates no wakeup Channel for an ordinary server request stream that never waits" do
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    connection = Amber::HTTP2::ServeConnection.new(IO::Memory.new, StreamWakeupSpecHandler.new, policy)
    list_of_headers = [] of ::Mica::HPACK::Header
    per_channel = channel_bytesize
    per_stream = allocated_bytes_per_call do |index|
      Amber::HTTP2::Stream.new(connection, index * 2 + 1, list_of_headers, false)
    end
    # The instance alone; a Channel would add a whole one.
    per_stream.should be < instance_sizeof(Amber::HTTP2::Stream) + per_channel // 2
  end

  it "allocates one wakeup Channel for an ordinary client request stream" do
    per_channel = channel_bytesize
    per_stream = allocated_bytes_per_call { |index| Amber::HTTP2::Client::Stream.new(index * 2 + 1) }
    # The instance, its chunk Deque, and one Channel.
    bound = instance_sizeof(Amber::HTTP2::Client::Stream) + instance_sizeof(Deque(Bytes)) + per_channel + per_channel // 2
    per_stream.should be < bound
  end

  it "gives a client stream that carries a tunnel a second wakeup Channel" do
    per_channel = channel_bytesize
    per_ordinary_stream = allocated_bytes_per_call { |index| Amber::HTTP2::Client::Stream.new(index * 2 + 1) }
    per_tunnel_stream = allocated_bytes_per_call { |index| Amber::HTTP2::Client::Stream.new(index * 2 + 1, carries_tunnel: true) }
    (per_tunnel_stream - per_ordinary_stream).should be >= per_channel // 2
  end
end
