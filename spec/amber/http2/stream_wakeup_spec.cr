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

# Spec-only access to a server stream's wakeups. The connection's reader
# records wakes under the connection's lock; these do the same.
class Amber::HTTP2::Stream
  def spec_wake : Nil
    @connection.synchronize { wake }
  end

  def spec_wake_sender : Nil
    @connection.synchronize { wake_sender }
  end

  def spec_has_wakeup_channel? : Bool
    !@wakeup.nil?
  end

  def spec_open_send_wakeup : Nil
    @connection.synchronize { open_send_wakeup }
  end

  # As a reset, an abort or the end of `#serve` does.
  def spec_close_wakeup : Nil
    @connection.synchronize { close_wakeup }
  end
end

# Runs the block in its own fiber; returns whether it finished within
# *time_limit*.
private def finishes_within?(time_limit : Time::Span, &block : ->) : Bool
  done = Channel(Nil).new(1)
  spawn do
    block.call
    done.send(nil)
  end
  select
  when done.receive
    true
  when timeout(time_limit)
    false
  end
end

private def new_ordinary_server_stream : Amber::HTTP2::Stream
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  connection = Amber::HTTP2::ServeConnection.new(IO::Memory.new, StreamWakeupSpecHandler.new, policy)
  Amber::HTTP2::Stream.new(connection, 1, [] of ::Mica::HPACK::Header, false)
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

  it "keeps a wake sent before an ordinary stream's first wait, for its read wait and its send wait" do
    stream = new_ordinary_server_stream

    stream.spec_wake
    finishes_within?(1.second) { stream.wait_for_wakeup }.should be_true
    stream.spec_has_wakeup_channel?.should be_false

    stream.spec_wake_sender
    woken = nil
    finishes_within?(1.second) { woken = stream.wait_for_send_wakeup(1.second) }.should be_true
    woken.should be_true
    stream.spec_has_wakeup_channel?.should be_false
  end

  it "makes an ordinary stream's second wait with no wake wait for one" do
    stream = new_ordinary_server_stream
    stream.spec_wake
    finishes_within?(1.second) { stream.wait_for_wakeup }.should be_true

    stream.wait_for_send_wakeup(10.milliseconds).should be_false

    reader_done = Channel(Nil).new(1)
    spawn do
      stream.wait_for_wakeup
      reader_done.send(nil)
    end
    select
    when reader_done.receive
      fail "the read wait returned with no wake"
    when timeout(20.milliseconds)
    end
    stream.spec_wake
    select
    when reader_done.receive
    when timeout(1.second)
      fail "the read wait missed the wake sent while it waited"
    end
  end

  # Design AC12, section 3.5: a reset must wake every fiber waiting on the
  # stream, a handler and any fiber it started, so each leaves its count on
  # the output's lease.
  it "wakes a waiting reader and writer of a tunnel stream at the close, and every later wait raises StreamClosedError" do
    stream = new_ordinary_server_stream
    stream.spec_open_send_wakeup
    list_of_outcomes = Channel(String).new(2)
    spawn do
      stream.wait_for_wakeup
      list_of_outcomes.send("reader woke")
    rescue Amber::HTTP2::StreamClosedError
      list_of_outcomes.send("reader closed")
    end
    spawn do
      stream.wait_for_send_wakeup
      list_of_outcomes.send("writer woke")
    rescue Amber::HTTP2::StreamClosedError
      list_of_outcomes.send("writer closed")
    end
    sleep 20.milliseconds
    stream.spec_close_wakeup
    list_of_seen = 2.times.map do
      select
      when outcome = list_of_outcomes.receive
        outcome
      when timeout(1.second)
        "still waiting"
      end
    end.to_a.sort
    list_of_seen.should eq ["reader closed", "writer closed"]

    expect_raises(Amber::HTTP2::StreamClosedError, /\AHTTP\/2 stream 1 is closed\z/) { stream.wait_for_wakeup }
    expect_raises(Amber::HTTP2::StreamClosedError, /\AHTTP\/2 stream 1 is closed\z/) { stream.wait_for_send_wakeup }
    expect_raises(Amber::HTTP2::StreamClosedError, /\AHTTP\/2 stream 1 is closed\z/) { stream.wait_for_send_wakeup(1.second) }
  end

  it "closes an ordinary stream that never waited: a wake left before the close is dropped, a later wake does nothing, and a wait raises" do
    stream = new_ordinary_server_stream
    stream.spec_wake
    stream.spec_close_wakeup
    stream.spec_has_wakeup_channel?.should be_false
    stream.spec_wake
    stream.spec_wake_sender
    expect_raises(Amber::HTTP2::StreamClosedError, /\AHTTP\/2 stream 1 is closed\z/) { stream.wait_for_wakeup }
    expect_raises(Amber::HTTP2::StreamClosedError, /\AHTTP\/2 stream 1 is closed\z/) { stream.wait_for_send_wakeup(1.second) }
  end
end
