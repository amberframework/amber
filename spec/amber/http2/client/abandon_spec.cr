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
# holds the same way.
private class HoldingUpstream
  include HTTP::Handler

  getter arrival_channel = Channel(String).new(16)
  getter release_channel = Channel(Nil).new(16)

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
  end
end

# Runs `client.exec` with *abandon* in a fiber; the channel gets the error it
# raised (nil when it returned) and how long it took.
private def exec_in_background(client : Amber::HTTP2::Client, path : String, abandon : Channel(Nil)?) : Channel({Exception?, Time::Span})
  outcome = Channel({Exception?, Time::Span}).new(1)
  spawn do
    started_at = Time.instant
    begin
      if abandon
        client.exec(HTTP::Request.new("GET", path), abandon: abandon)
      else
        client.exec(HTTP::Request.new("GET", path))
      end
      outcome.send({nil, Time.instant - started_at})
    rescue error
      outcome.send({error, Time.instant - started_at})
    end
  end
  outcome
end

describe "Amber::HTTP2::Client abandon" do
  it "ends an HTTP/1.1 request waiting on its upstream at once and gives its place back" do
    upstream = HoldingUpstream.new
    serving_abandon_spec(upstream) do |port|
      client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 1, read_timeout: 30.seconds)
      abandon = Channel(Nil).new
      outcome = exec_in_background(client, "/held", abandon)
      upstream.arrival_channel.receive.should eq "/held"
      abandoned_at = Time.instant
      abandon.close
      error, _took = outcome.receive
      (Time.instant - abandoned_at).should be < 1.second
      error.should be_a(Amber::HTTP2::Client::AbandonedError)
      # Closed, never pooled: no session busy, none idle, no dial counted.
      client.spec_abandon_http1_counts.should eq({0, 0, 0})
      # The one place under the cap is free for the next request at once.
      started_at = Time.instant
      client.get("/quick").body.should eq "quick"
      (Time.instant - started_at).should be < 1.second
      client.close
    end
  end

  it "takes a request waiting in line for an HTTP/1.1 connection out of the line" do
    upstream = HoldingUpstream.new
    serving_abandon_spec(upstream) do |port|
      client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 1, read_timeout: 30.seconds)
      holder = exec_in_background(client, "/held", nil)
      upstream.arrival_channel.receive
      abandon = Channel(Nil).new
      waiter = exec_in_background(client, "/quick", abandon)
      until client.spec_abandon_http1_waiter_count == 1
        sleep 1.millisecond
      end
      abandon.send(nil)
      error, took = waiter.receive
      error.should be_a(Amber::HTTP2::Client::AbandonedError)
      took.should be < 1.second
      client.spec_abandon_http1_waiter_count.should eq 0
      upstream.release_channel.send(nil)
      holder_error, _took = holder.receive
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
      expect_raises(Amber::HTTP2::Client::AbandonedError) do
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
      client.exec(HTTP::Request.new("GET", "/quick"), abandon: abandon).body.should eq "quick"
      abandon.send(nil)
      sleep 20.milliseconds
      # Kept for the next request, and usable.
      client.spec_abandon_http1_counts.should eq({0, 1, 0})
      client.get("/quick").body.should eq "quick"
      client.close
    end
  end

  it "resets an HTTP/2 stream waiting on its response, leaving the connection to others" do
    upstream = HoldingUpstream.new
    serving_abandon_spec(upstream) do |port|
      client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: 30.seconds)
      client.get("/quick").body.should eq "quick"
      abandon = Channel(Nil).new
      outcome = exec_in_background(client, "/held", abandon)
      upstream.arrival_channel.receive
      abandon.close
      error, took = outcome.receive
      error.should be_a(Amber::HTTP2::Client::AbandonedError)
      took.should be < 1.second
      client.get("/quick").body.should eq "quick"
      client.protocol.should eq Amber::HTTP2::Client::Protocol::HTTP2
      client.close
    end
  end
end
