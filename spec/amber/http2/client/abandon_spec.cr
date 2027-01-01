require "../../../spec_helper"

# Lets a spec read the client's HTTP/1.1 pool as the abandon specs check it.
class Amber::HTTP2::Client
  # HTTP/1.1 sessions in use, idle, and dials counted toward the cap.
  def spec_abandon_http1_counts : {Int32, Int32, Int32}
    @connection_lock.synchronize { {@list_of_busy_sessions.size, @list_of_idle_sessions.size, @http1_dial_count} }
  end

  # Requests waiting in line for an HTTP/1.1 connection.
  def spec_abandon_http1_waiter_count : Int32
    @connection_lock.synchronize { @list_of_http1_waiters.size }
  end

  # The HTTP/2 connection requests share, if one is open.
  def spec_abandon_http2_connection : Connection?
    @connection_lock.synchronize { @connection }
  end

  # The idle HTTP/1.1 sessions, oldest first.
  def spec_abandon_idle_sessions : Array(HTTP1Session)
    @connection_lock.synchronize { @list_of_idle_sessions.dup }
  end
end

# Tells the abandon specs when a request's watch on its `abandon:` signal
# has ended, whichever way it ended: the watch's `abandon` channel goes to
# `spec_watch_ended_channel` (dropped when the channel is full, so a watch
# never waits on the spec).
class Amber::HTTP2::Client::RequestAbandonment
  class_getter spec_watch_ended_channel = Channel(Channel(Nil)).new(16)

  private def watch(abandon : Channel(Nil)) : Nil
    previous_def
  ensure
    select
    when RequestAbandonment.spec_watch_ended_channel.send(abandon)
    else
    end
  end
end

# Serves *handler* over plaintext HTTP/1.1 and h2c for the block, which gets
# the port.
private def serving_abandon_spec(handler : HTTP::Handler, &)
  http2_settings = Amber::Configuration::HTTP2Config.new
  http2_settings.serves_h2c = true
  server = Amber::HTTP2::DualProtocolServer.new(handler, http2_settings)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "abandon spec server") { server.listen }
  begin
    yield address.port
  ensure
    server.close unless server.closed?
  end
end

# Answers `/quick` at once. `/held` reports its arrival and holds until
# released (or 10 s); `/partial` sends its head and part of a body, then
# holds the same way. `held_answer_count` counts the requests other than
# `/quick` whose handler has ended (answered, or found the client gone), so a
# spec can tell what ended before the upstream let a request go.
private class HoldingUpstream
  include HTTP::Handler

  getter arrival_channel = Channel(String).new(16)
  getter release_channel = Channel(Nil).new(16)
  @held_answer_count = Atomic(UInt32).new(0_u32)

  def held_answer_count : UInt32
    @held_answer_count.get
  end

  def call(context : HTTP::Server::Context) : Nil
    path = context.request.path
    return context.response.print("quick") if path == "/quick"
    arrival_channel.send(path)
    if path == "/partial"
      context.response.content_length = 1_000
      context.response.print("x" * 100)
      context.response.flush
    end
    select
    when release_channel.receive
    when timeout(10.seconds)
    end
    context.response.print(path == "/partial" ? "x" * 900 : "held")
  rescue IO::Error
    # The client went away while the answer was being written.
  ensure
    @held_answer_count.add(1_u32) unless path == "/quick"
  end
end

# Runs `client.exec` with *abandon* in a fiber; the channel gets the error it
# raised, or nil when it returned.
private def exec_in_background(client : Amber::HTTP2::Client, path : String, abandon : Channel(Nil)?) : Channel(Exception?)
  outcome = Channel(Exception?).new(1)
  spawn do
    if abandon
      client.exec(HTTP::Request.new("GET", path), abandon: abandon)
    else
      client.exec(HTTP::Request.new("GET", path))
    end
    outcome.send(nil)
  rescue error
    outcome.send(error)
  end
  outcome
end

# A client that pauses an abandoned request just before it leaves the
# HTTP/1.1 line, so a spec can grant it a connection first: the race in
# which the abandon wins and a grant is already in its channel.
private class ClientPausedLeavingTheLine < Amber::HTTP2::Client
  getter pause_entered_channel = Channel(Nil).new(1)
  getter pause_released_channel = Channel(Nil).new(1)

  private def before_leaving_http1_line : Nil
    pause_entered_channel.send(nil)
    select
    when pause_released_channel.receive
    when timeout(5.seconds)
      raise "the spec never released the request paused at the exit of the line"
    end
  end
end

# Waits up to 5 s for *channel*; fails the spec with *failure_message* when
# nothing comes.
private def receive_within_spec_limit(channel : Channel(T), failure_message : String) : T forall T
  select
  when value = channel.receive
    value
  when timeout(5.seconds)
    fail failure_message
  end
end

# Waits up to 5 s until the abandon watch on *abandon* has ended. Notices of
# other watches that end meanwhile are dropped.
private def wait_for_watch_to_end(abandon : Channel(Nil)) : Nil
  deadline = Time.instant + 5.seconds
  loop do
    select
    when ended = Amber::HTTP2::Client::RequestAbandonment.spec_watch_ended_channel.receive
      return if ended.same?(abandon)
    when timeout(deadline - Time.instant)
      fail "the abandon watch never ended"
    end
  end
end

# Drops the notices of abandon watches that have already ended.
private def forget_ended_watches : Nil
  loop do
    select
    when Amber::HTTP2::Client::RequestAbandonment.spec_watch_ended_channel.receive
    else
      return
    end
  end
end

# Waits up to 5 s until *client* has *count* requests in line for an
# HTTP/1.1 connection.
private def wait_for_waiter_count(client : Amber::HTTP2::Client, count : Int32) : Nil
  deadline = Time.instant + 5.seconds
  until client.spec_abandon_http1_waiter_count == count
    fail "#{count} requests never stood in line" if Time.instant >= deadline
    sleep 1.millisecond
  end
end

describe "Amber::HTTP2::Client abandon" do
  it "ends an HTTP/1.1 request waiting on its upstream at once and gives its place back" do
    upstream = HoldingUpstream.new
    serving_abandon_spec(upstream) do |port|
      client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 1, read_timeout: 30.seconds)
      abandon = Channel(Nil).new
      outcome = exec_in_background(client, "/held", abandon)
      receive_within_spec_limit(upstream.arrival_channel, "the held request never reached the upstream").should eq "/held"
      abandon.close
      error = receive_within_spec_limit(outcome, "the abandoned request never ended")
      error.should be_a(Amber::HTTP2::Client::AbandonedError)
      # Ended by the abandon: the upstream still holds the request (for 10 s,
      # twice the spec's 5 s limit) and has answered nothing.
      upstream.held_answer_count.should eq 0
      # Closed, never pooled: no session busy, none idle, no dial counted.
      client.spec_abandon_http1_counts.should eq({0, 0, 0})
      # The one place under the cap is free for the next request before the
      # upstream lets the abandoned one go.
      next_request = Channel(String).new(1)
      spawn { next_request.send(client.get("/quick").body) }
      receive_within_spec_limit(next_request, "the next request never got the place the abandoned one gave back").should eq "quick"
      upstream.held_answer_count.should eq 0
      client.close
    end
  end

  it "takes a request waiting in line for an HTTP/1.1 connection out of the line" do
    upstream = HoldingUpstream.new
    serving_abandon_spec(upstream) do |port|
      client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 1, read_timeout: 30.seconds)
      holder = exec_in_background(client, "/held", nil)
      receive_within_spec_limit(upstream.arrival_channel, "the holder never reached the upstream")
      abandon = Channel(Nil).new
      waiter = exec_in_background(client, "/quick", abandon)
      wait_for_waiter_count(client, 1)
      abandon.send(nil)
      error = receive_within_spec_limit(waiter, "the abandoned waiter never ended")
      error.should be_a(Amber::HTTP2::Client::AbandonedError)
      # Out of the line while the holder still has the only connection.
      upstream.held_answer_count.should eq 0
      client.spec_abandon_http1_waiter_count.should eq 0
      upstream.release_channel.send(nil)
      holder_error = receive_within_spec_limit(holder, "the holder never finished")
      holder_error.should be_nil
      client.spec_abandon_http1_counts.should eq({0, 1, 0})
      client.close
    end
  end

  it "ends a request whose block is reading the body, and closes its connection" do
    upstream = HoldingUpstream.new
    serving_abandon_spec(upstream) do |port|
      client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 1, read_timeout: 30.seconds)
      abandon = Channel(Nil).new
      read_count = 0
      expect_raises(Amber::HTTP2::Client::AbandonedError, "GET /partial was abandoned by its caller") do
        client.exec(HTTP::Request.new("GET", "/partial"), abandon: abandon) do |response|
          body_io = response.body_io
          read_count += body_io.read(Bytes.new(100))
          abandon.close
          IO.copy(body_io, IO::Memory.new)
        end
      end
      read_count.should be > 0
      client.spec_abandon_http1_counts.should eq({0, 0, 0})
      client.close
    end
  end

  it "changes nothing once the request has finished" do
    upstream = HoldingUpstream.new
    serving_abandon_spec(upstream) do |port|
      client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 1)
      abandon = Channel(Nil).new(1)
      forget_ended_watches
      client.exec(HTTP::Request.new("GET", "/quick"), abandon: abandon).body.should eq "quick"
      kept_sessions = client.spec_abandon_idle_sessions
      kept_sessions.size.should eq 1
      abandon.send(nil)
      wait_for_watch_to_end(abandon)
      # Kept for the next request, and usable: the same session, untouched.
      client.spec_abandon_http1_counts.should eq({0, 1, 0})
      client.spec_abandon_idle_sessions.first.same?(kept_sessions.first).should be_true
      kept_sessions.first.usable?.should be_true
      client.get("/quick").body.should eq "quick"
      client.close
    end
  end

  it "never blocks a caller that closes an unbuffered signal after the request finished" do
    upstream = HoldingUpstream.new
    serving_abandon_spec(upstream) do |port|
      client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 1)
      abandon = Channel(Nil).new
      client.exec(HTTP::Request.new("GET", "/quick"), abandon: abandon).body.should eq "quick"
      signaled = Channel(Nil).new(1)
      spawn do
        abandon.close
        signaled.send(nil)
      end
      receive_within_spec_limit(signaled, "closing the abandon signal blocked its caller")
      client.spec_abandon_http1_counts.should eq({0, 1, 0})
      client.get("/quick").body.should eq "quick"
      client.close
    end
  end

  it "gives a session handed over as the abandon won the race to the next request in line" do
    upstream = HoldingUpstream.new
    serving_abandon_spec(upstream) do |port|
      client = ClientPausedLeavingTheLine.new("127.0.0.1", port, max_http1_connections: 1, read_timeout: 30.seconds)
      holder = exec_in_background(client, "/held", nil)
      receive_within_spec_limit(upstream.arrival_channel, "the held request never reached the upstream")
      abandon = Channel(Nil).new
      abandoned_waiter = exec_in_background(client, "/quick", abandon)
      wait_for_waiter_count(client, 1)
      next_waiter = exec_in_background(client, "/quick", nil)
      wait_for_waiter_count(client, 2)
      abandon.close
      receive_within_spec_limit(client.pause_entered_channel, "the abandoned request never reached the exit of the line")
      # The holder finishes and hands its session to the abandoned request,
      # still first in line.
      upstream.release_channel.send(nil)
      holder_error = receive_within_spec_limit(holder, "the holder never finished")
      holder_error.should be_nil
      client.spec_abandon_http1_waiter_count.should eq 1
      client.spec_abandon_http1_counts.should eq({1, 0, 0})
      client.pause_released_channel.send(nil)
      error = receive_within_spec_limit(abandoned_waiter, "the abandoned request never ended")
      error.should be_a(Amber::HTTP2::Client::AbandonedError)
      next_error = receive_within_spec_limit(next_waiter, "the next request in line was never served")
      next_error.should be_nil
      client.spec_abandon_http1_waiter_count.should eq 0
      client.spec_abandon_http1_counts.should eq({0, 1, 0})
      client.close
    end
  end

  it "gives a place counted as the abandon won the race to the next request in line" do
    upstream = HoldingUpstream.new
    serving_abandon_spec(upstream) do |port|
      client = ClientPausedLeavingTheLine.new("127.0.0.1", port, max_http1_connections: 1, read_timeout: 30.seconds)
      holder_abandon = Channel(Nil).new
      holder = exec_in_background(client, "/held", holder_abandon)
      receive_within_spec_limit(upstream.arrival_channel, "the held request never reached the upstream")
      abandon = Channel(Nil).new
      abandoned_waiter = exec_in_background(client, "/quick", abandon)
      wait_for_waiter_count(client, 1)
      next_waiter = exec_in_background(client, "/quick", nil)
      wait_for_waiter_count(client, 2)
      abandon.close
      receive_within_spec_limit(client.pause_entered_channel, "the abandoned request never reached the exit of the line")
      # The holder is abandoned too: its connection closes, and its place
      # under the cap is counted for the abandoned request, still first in
      # line.
      holder_abandon.close
      holder_error = receive_within_spec_limit(holder, "the holder never finished")
      holder_error.should be_a(Amber::HTTP2::Client::AbandonedError)
      client.spec_abandon_http1_waiter_count.should eq 1
      client.spec_abandon_http1_counts.should eq({0, 0, 1})
      client.pause_released_channel.send(nil)
      error = receive_within_spec_limit(abandoned_waiter, "the abandoned request never ended")
      error.should be_a(Amber::HTTP2::Client::AbandonedError)
      next_error = receive_within_spec_limit(next_waiter, "the next request in line was never served")
      next_error.should be_nil
      client.spec_abandon_http1_waiter_count.should eq 0
      client.spec_abandon_http1_counts.should eq({0, 1, 0})
      client.close
    end
  end

  it "resets an HTTP/2 stream waiting on its response, leaving the connection to others" do
    upstream = HoldingUpstream.new
    serving_abandon_spec(upstream) do |port|
      client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 30.seconds)
      client.get("/quick").body.should eq "quick"
      shared_connection = client.spec_abandon_http2_connection
      shared_connection.should_not be_nil
      abandon = Channel(Nil).new
      outcome = exec_in_background(client, "/held", abandon)
      receive_within_spec_limit(upstream.arrival_channel, "the held request never reached the upstream")
      abandon.close
      error = receive_within_spec_limit(outcome, "the abandoned request never ended")
      error.should be_a(Amber::HTTP2::Client::AbandonedError)
      # Reset while the upstream still holds the stream.
      upstream.held_answer_count.should eq 0
      # The next request runs on the same HTTP/2 connection: only the
      # abandoned stream was reset, the connection was neither closed nor
      # replaced.
      client.get("/quick").body.should eq "quick"
      client.protocol.should eq Amber::HTTP2::Client::Protocol::HTTP2
      client.spec_abandon_http2_connection.same?(shared_connection).should be_true
      client.close
    end
  end
end

require "../../../support/held_connection_stories"
require "../../../support/http2_test_client"

# A held HTTP/1.1 dial counts toward the cap and serves one request.
# Other requests can join a held HTTP/2 dial.
private def held_connection_state(protocol : String) : String
  if protocol == "HTTP/1.1"
    "dials=1 callers=1 counted=1 joinable=false open_sockets=1 busy=0 idle=0"
  else
    "dials=1 callers=1 counted=0 joinable=true open_sockets=1 busy=0 idle=0"
  end
end

# What the client holds while *count* requests share the first dial.
private def shared_connection_state(count : UInt8) : String
  "dials=1 callers=#{count} counted=0 joinable=true open_sockets=1 busy=0 idle=0"
end

# What the client holds once its first dial was given up.
private def given_up_connection_state : String
  "dials=1 callers=0 counted=0 joinable=false open_sockets=0 busy=0 idle=0"
end

# What the client holds after *count* dials, the last of which answered.
private def answered_connection_state(protocol : String, count : UInt8) : String
  "dials=#{count} callers=0 counted=0 joinable=false open_sockets=1 busy=0 idle=#{protocol == "HTTP/1.1" ? 1 : 0}"
end

# A socket that another fiber closes as it is shut down or closed.
private class SocketClosedMeanwhile < Amber::HTTP2::Client::UpstreamSocket
  def close_write : Nil
    raise IO::Error.new("Closed stream")
  end

  def close : Nil
    super
    raise IO::Error.new("Closed stream")
  end
end

describe Amber::HTTP2::Client::PendingDial do
  it "closes the socket of a connect that failed and lets go of it before another address is tried" do
    listener = TCPServer.new("127.0.0.1", 0)
    port = listener.local_address.port
    listener.close
    dial = Amber::HTTP2::Client::PendingDial.new(0, is_counted_toward_http1_cap: false)
    expect_raises(Socket::ConnectError, "Error connecting to '127.0.0.1:#{port}': Connection refused") { Amber::HTTP2::Client::UpstreamSocket.new("127.0.0.1", port, 5.seconds, dial) }
    dial.spec_has_a_socket?.should be_true
    dial.spec_has_an_open_socket?.should be_false
    dial.spec_holds_a_socket?.should be_false
  end

  it "stops and closes without an error when the socket is closed meanwhile" do
    listener = TCPServer.new("127.0.0.1", 0)
    dial = Amber::HTTP2::Client::PendingDial.new(0, is_counted_toward_http1_cap: false)
    dial.hold(SocketClosedMeanwhile.new("127.0.0.1", listener.local_address.port, 5.seconds))
    dial.stop_opening
    dial.close_socket
    dial.spec_has_an_open_socket?.should be_false
  ensure
    listener.try &.close
  end
end

describe "Amber::HTTP2::Client abandon while connecting" do
  {"TCP", "TLS"}.each do |setup|
    {"HTTP/1.1", "HTTP/2"}.each do |protocol|
      context "with #{setup} setup held, over #{protocol}" do
        it "gives the connection up when the request is abandoned" do
          HeldConnectionStories.tell(setup, protocol, "abandoned").should eq <<-STEPS
            before: dials=0 callers=0 counted=0 joinable=false open_sockets=0 busy=0 idle=0
            held: #{held_connection_state(protocol)}
            GET: Amber::HTTP2::Client::AbandonedError: GET / was abandoned by its caller
            everyone left: #{given_up_connection_state.sub(" open_sockets=0", "")}
            the dial ended: #{given_up_connection_state}
            its socket was closed by: HTTP/2 client dial
            next GET: 200 ok
            at the end: #{answered_connection_state(protocol, 2_u8)}
            STEPS
        end

        it "ends a dial that is abandoned before it has a socket" do
          HeldConnectionStories.tell(setup, protocol, "abandoned before its socket").should eq <<-STEPS
            no socket yet: #{held_connection_state(protocol).sub("open_sockets=1", "open_sockets=0")}
            GET: Amber::HTTP2::Client::AbandonedError: GET / was abandoned by its caller
            everyone left: #{given_up_connection_state.sub(" open_sockets=0", "")}
            the dial ended: #{given_up_connection_state}
            its socket was closed by: HTTP/2 client dial
            next GET: 200 ok
            at the end: #{answered_connection_state(protocol, 2_u8)}
            STEPS
        end

        {"", ", from another thread"}.each do |thread|
          it "ends an abandoned request at once while the connect starts#{thread}, and the dial's fiber closes the socket" do
            HeldConnectionStories.tell(setup, protocol, "abandoned as its connect starts#{thread}").should eq <<-STEPS
              held: #{held_connection_state(protocol)}
              GET: Amber::HTTP2::Client::AbandonedError: GET / was abandoned by its caller
              the connect goes on: #{given_up_connection_state.sub("open_sockets=0", "open_sockets=1")}
              everyone left: #{given_up_connection_state.sub(" open_sockets=0", "")}
              the dial ended: #{given_up_connection_state}
              its socket was closed by: HTTP/2 client dial
              next GET: 200 ok
              at the end: #{answered_connection_state(protocol, 2_u8)}
              STEPS
          end
        end

        it "gives a dial that fails as the request is abandoned back once" do
          HeldConnectionStories.tell(setup, protocol, "failed as it is abandoned").should eq <<-STEPS
            held: #{held_connection_state(protocol)}
            GET: Amber::HTTP2::Client::AbandonedError: GET / was abandoned by its caller
            everyone left: #{given_up_connection_state.sub(" open_sockets=0", "")}
            the dial ended: #{given_up_connection_state}
            next GET: 200 ok
            at the end: #{answered_connection_state(protocol, 2_u8)}
            STEPS
        end

        it "closes a connection that opens as the request is abandoned" do
          HeldConnectionStories.tell(setup, protocol, "opened as it is abandoned").should eq <<-STEPS
            held: #{held_connection_state(protocol)}
            GET: Amber::HTTP2::Client::AbandonedError: GET / was abandoned by its caller
            everyone left: #{given_up_connection_state.sub(" open_sockets=0", "")}
            the dial ended: #{given_up_connection_state}
            next GET: 200 ok
            at the end: #{answered_connection_state(protocol, 2_u8)}
            the late connection takes requests: false
            STEPS
        end

        it "keeps the answer and the connection when the signal closes after the response" do
          HeldConnectionStories.tell(setup, protocol, "abandoned after the answer").should eq <<-STEPS
            held: #{held_connection_state(protocol)}
            GET: 200 ok
            after the signal: #{answered_connection_state(protocol, 1_u8)}
            next GET: 200 ok
            at the end: #{answered_connection_state(protocol, 1_u8)}
            STEPS
        end

        {"starter", "joiner"}.each do |leaving|
          it "answers the other request on the single dial when the #{leaving} is abandoned" do
            HeldConnectionStories.tell(setup, protocol, "shared, #{leaving} abandons").should eq <<-STEPS
              held: #{shared_connection_state(1_u8)}
              joined: #{shared_connection_state(2_u8)}
              the one that leaves: Amber::HTTP2::Client::AbandonedError: GET / was abandoned by its caller
              one left: #{shared_connection_state(1_u8)}
              the one that stays: 200 ok
              after: #{answered_connection_state(protocol, 1_u8)}
              next GET: 200 ok
              at the end: #{answered_connection_state(protocol, 1_u8)}
              STEPS
          end
        end

        it "leaves the connection to the request that took it when the joiner is abandoned at that moment" do
          HeldConnectionStories.tell(setup, protocol, "shared, joiner abandons late").should eq <<-STEPS
            held: #{shared_connection_state(1_u8)}
            joined: #{shared_connection_state(2_u8)}
            the one that leaves: Amber::HTTP2::Client::AbandonedError: GET / was abandoned by its caller
            the one that stays: 200 ok
            after: #{answered_connection_state(protocol, 1_u8)}
            next GET: 200 ok
            at the end: #{answered_connection_state(protocol, 1_u8)}
            STEPS
        end

        it "gives a shared connection up once both requests are abandoned" do
          HeldConnectionStories.tell(setup, protocol, "shared, both abandon").should eq <<-STEPS
            held: #{shared_connection_state(1_u8)}
            joined: #{shared_connection_state(2_u8)}
            the first: Amber::HTTP2::Client::AbandonedError: GET / was abandoned by its caller
            one left: #{shared_connection_state(1_u8)}
            the second: Amber::HTTP2::Client::AbandonedError: GET / was abandoned by its caller
            everyone left: #{given_up_connection_state.sub(" open_sockets=0", "")}
            the dial ended: #{given_up_connection_state}
            its socket was closed by: HTTP/2 client dial
            next GET: 200 ok
            at the end: #{answered_connection_state(protocol, 2_u8)}
            STEPS
        end
      end
    end
  end

  it "ends a connect that the kernel keeps waiting" do
    steps = begin
      HeldConnectionStories.tell_over_tcp("HTTP/1.1", "abandoned", HeldConnectionDoor::HoldPoint::AcceptQueue)
    rescue error : AcceptQueueHoldsNoConnect
      pending! "this kernel holds no connect: #{error.message}"
    end
    steps.should eq <<-STEPS
      before: dials=0 callers=0 counted=0 joinable=false open_sockets=0 busy=0 idle=0
      held: #{held_connection_state("HTTP/1.1")}
      GET: Amber::HTTP2::Client::AbandonedError: GET / was abandoned by its caller
      everyone left: #{given_up_connection_state.sub(" open_sockets=0", "")}
      the dial ended: #{given_up_connection_state}
      its socket was closed by: HTTP/2 client dial
      next GET: 200 ok
      at the end: #{answered_connection_state("HTTP/1.1", 2_u8)}
      STEPS
  end
end

# Queues both clients before the listener can start either relay. Opening
# the door also releases this wait if an example exits early.
private class QueuedConnectionDoor < HeldConnectionDoor
  private def accept_connections : Nil
    @opened_signal.receive?
    super
  end
end

describe HeldConnectionDoor do
  it "relays both HTTP/2 requests whole when two connections are queued before the first relay starts" do
    upstream = HoldingUpstream.new
    upstream.release_channel.send(nil)
    serving_abandon_spec(upstream) do |port|
      door = QueuedConnectionDoor.new(port, hold_point: :handshake)
      begin
        first = HTTP2TestClient.new(TCPSocket.new("127.0.0.1", door.port, connect_timeout: 5.seconds))
        second = HTTP2TestClient.new(TCPSocket.new("127.0.0.1", door.port, connect_timeout: 5.seconds))
        first_stream = first.send_request("GET", "/quick")
        second_stream = second.send_request("GET", "/held")

        door.open
        SpecSignal.receive_or_fail(first.settings_received, "the first connection's HTTP/2 settings")
        SpecSignal.receive_or_fail(second.settings_received, "the second connection's HTTP/2 settings")
        first_reply = first.response(first_stream, 5.seconds)
        second_reply = second.response(second_stream, 5.seconds)
        {first_reply.status, first_reply.body_text, first_reply.has_ended?}.should eq({200, "quick", true})
        {second_reply.status, second_reply.body_text, second_reply.has_ended?}.should eq({200, "held", true})
      ensure
        first.try &.close
        second.try &.close
        door.close
      end
    end
  end
end
