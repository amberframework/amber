require "../../../spec_helper"
require "../../../support/http2_hostile_server"

private alias H2 = ::Mica::HTTP2
private alias HPACK = ::Mica::HPACK

# Lets a spec read the client's HTTP/2 connection.
class Amber::HTTP2::Client
  def spec_connection : Connection?
    @connection_lock.synchronize { @connection }
  end
end

# Lets a spec land a `close` between creating a dial and opening it, and
# read the count of HTTP/1.1 dials in flight.
class Amber::HTTP2::Client
  property? spec_closes_before_dial = false

  # HTTP/1.1 sessions a request is using.
  def spec_http1_busy_count : Int32
    @connection_lock.synchronize { @list_of_busy_sessions.size }
  end

  def spec_http1_dial_count : Int32
    @connection_lock.synchronize { @http1_dial_count }
  end

  # HTTP/1.1 sessions in use plus dials counted toward the cap.
  def spec_http1_counted_in_use : Int32
    @connection_lock.synchronize { @list_of_busy_sessions.size + @http1_dial_count }
  end

  # HTTP/1.1 sessions kept idle for later requests.
  def spec_idle_http1_session_count : Int32
    @connection_lock.synchronize { @list_of_idle_sessions.size }
  end

  private def start_dial(dial : PendingDial, settings : SettingsSnapshot) : Nil
    if spec_closes_before_dial?
      self.spec_closes_before_dial = false
      close
    end
    previous_def
  end
end

# Lets a spec move a connection's stream ids near their end, as about a
# billion earlier requests would.
class Amber::HTTP2::Client::Connection
  def spec_use_stream_ids_up_to(stream_id : Int32) : Nil
    @lock.synchronize { @core.spec_use_stream_ids_up_to(stream_id) }
  end
end

class ::Mica::HTTP2::Connection
  def spec_use_stream_ids_up_to(stream_id : Int32) : Nil
    @highest_local_stream_id = stream_id
  end
end

private def h2c_client(port : Int32) : Amber::HTTP2::Client
  Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true)
end

# Answers every request on *peer* with *body*, until the client closes.
private def answer_every_request(peer : HTTP2HostileServer::Peer, body : String = "ok") : Nil
  while request = peer.next_request
    peer.respond(request.stream_id, body: body)
  end
end

# Serves *handler* over plaintext HTTP/1.1 with stdlib's server for the
# block, which gets the port.
private def serving_http1(handler : HTTP::Handler | HTTP::Handler::HandlerProc, &)
  server = HTTP::Server.new(handler)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "http1 client spec server") { server.listen }
  begin
    yield address.port
  ensure
    server.close
  end
end

# A raw TCP server whose one connection *script* drives byte by byte.
private def serving_raw_http1(&script : TCPSocket -> Nil)
  server = TCPServer.new("127.0.0.1", 0)
  spawn(name: "raw http1 client spec server") do
    while socket = server.accept?
      spawn_raw_script(socket, script)
    end
  rescue IO::Error
    # The spec closed the server.
  end
  server
end

private def spawn_raw_script(socket : TCPSocket, script : TCPSocket -> Nil) : Nil
  spawn(name: "raw http1 client spec connection") do
    script.call(socket)
  rescue IO::Error
  ensure
    socket.close
  end
end

# Reads one request head from *socket*.
private def read_request_head(socket : TCPSocket) : Nil
  while line = socket.gets
    break if line.chomp.empty?
  end
end

# `ioctl(2)`, to ask how many received bytes a socket holds unread.
lib LibRequestLifecycleSpecSocket
  # `_IOR('f', 127, int)` in `<sys/filio.h>` on Apple platforms (macOS, iOS,
  # watchOS), FreeBSD, OpenBSD, NetBSD, DragonFly and Solaris; `flag?(:bsd)`
  # covers the BSDs but not Apple platforms or Solaris.
  # Linux: `<asm-generic/ioctls.h>`. Any other target stops the build here.
  {% if flag?(:darwin) || flag?(:bsd) || flag?(:solaris) %}
    FIONREAD = 0x4004667f
  {% elsif flag?(:linux) %}
    FIONREAD = 0x541b
  {% else %}
    {% raise "spec/amber/http2/client/request_lifecycle_spec.cr: FIONREAD has no value for this target; add it from the target's headers" %}
  {% end %}
  # Solaris and Android declare `ioctl` in the standard library with an `Int`
  # request, and a second binding of the same C function must match it.
  {% if flag?(:solaris) || flag?(:android) %}
    fun ioctl(fd : LibC::Int, request : LibC::Int, ...) : LibC::Int
  {% else %}
    fun ioctl(fd : LibC::Int, request : LibC::ULong, ...) : LibC::Int
  {% end %}
end

# Bytes the kernel has received on *socket* that nobody has read yet.
private def unread_bytesize(socket : TCPSocket) : UInt32
  unread = 0_i32
  if LibRequestLifecycleSpecSocket.ioctl(socket.fd, LibRequestLifecycleSpecSocket::FIONREAD, pointerof(unread)) != 0
    raise IO::Error.from_errno("ioctl FIONREAD")
  end
  unread.to_u32
end

# Waits until *client* has *count* HTTP/1.1 sessions in use; fails the
# example after 5 seconds.
private def wait_for_http1_busy_count(client : Amber::HTTP2::Client, count : Int32) : Nil
  deadline = Time.instant + 5.seconds
  until client.spec_http1_busy_count == count
    fail "#{count} HTTP/1.1 sessions never came into use" if Time.instant >= deadline
    sleep 1.millisecond
  end
end

# Waits until the peer writing to *socket* is blocked: bytes are waiting
# unread and their count has stopped growing for 20 polls in a row, which
# happens only once the receive buffer (and the writer's send buffer) is
# full. Fails the example after 5 seconds.
private def wait_until_writer_blocks(socket : TCPSocket) : Nil
  deadline = Time.instant + 5.seconds
  last_unread = 0_u32
  unchanged_polls = 0_u8
  until unchanged_polls >= 20_u8
    fail "the body write never blocked: #{last_unread} bytes unread" if Time.instant >= deadline
    sleep 5.milliseconds
    unread = unread_bytesize(socket)
    unchanged_polls = (unread > 0_u32 && unread == last_unread) ? unchanged_polls + 1_u8 : 0_u8
    last_unread = unread
  end
end

describe "Amber::HTTP2::Client request lifecycle" do
  describe "#exec retries" do
    it "runs the block once when a GOAWAY cuts off a response that has begun" do
      server = HTTP2HostileServer.new do |peer, index|
        peer.send_settings
        while request = peer.next_request
          if index == 0
            block = HPACK::Encoder.new.encode([HPACK::Header.new(":status", "200")])
            peer.write_frame(H2::HeadersFrame.new(request.stream_id.to_u32, block, end_stream: false, end_headers: true))
            peer.write_frame(H2::DataFrame.new(request.stream_id.to_u32, "first-".to_slice, end_stream: false))
            sleep 100.milliseconds
            peer.send_goaway(0)
          else
            peer.respond(request.stream_id, body: "second")
          end
        end
      end
      client = h2c_client(server.port)
      block_runs = 0
      expect_raises(Amber::HTTP2::Client::ConnectionLostError, "The server went away after its response on stream 1 began") do
        client.post("/charge", body: "amount=100") do |response|
          block_runs += 1
          response.body_io.gets_to_end
        end
      end
      block_runs.should eq 1
      server.connection_count.get.should eq 1
      client.close
      server.close
    end

    it "opens a new connection once the stream ids of the old one are used up" do
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        answer_every_request(peer)
      end
      client = h2c_client(server.port)
      client.get("/").body.should eq "ok"
      connection = client.spec_connection
      connection.should_not be_nil
      connection.try &.spec_use_stream_ids_up_to(Int32::MAX - 2)
      # Stream 2^31-1, the last one.
      client.get("/").body.should eq "ok"
      connection.try(&.accepting_streams?).should be_false
      3.times { client.get("/").body.should eq "ok" }
      server.connection_count.get.should eq 2
      client.close
      server.close
    end
  end

  describe "#max_response_body_bytesize" do
    it "bounds the bodies the non-block forms read, plain and decoded, over HTTP/2" do
      large_text = "z" * 5_000
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        while request = peer.next_request
          if request.path == "/gzip"
            coded = String.new(::Mica::Gzip.encode(large_text.to_slice))
            peer.respond(request.stream_id, body: coded, list_of_fields: [{"content-encoding", "gzip"}])
          else
            peer.respond(request.stream_id, body: large_text)
          end
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true, max_response_body_bytesize: 1_000_i64)
      expect_raises(Amber::HTTP2::Client::ResponseTooLargeError, "The response body is larger than max_response_body_bytesize (1000 bytes)") { client.get("/plain") }
      expect_raises(Amber::HTTP2::Client::ResponseTooLargeError, "The response body is larger than max_response_body_bytesize (1000 bytes)") { client.get("/gzip") }
      # The block form streams, so the bound does not apply.
      client.get("/plain") { |response| response.body_io.gets_to_end.bytesize }.should eq 5_000
      client.max_response_body_bytesize = 10_000_i64
      client.get("/gzip").body.should eq large_text
      client.close
      server.close
    end

    it "bounds the bodies the non-block forms read over HTTP/1.1" do
      serving_http1(->(context : HTTP::Server::Context) { context.response.print "y" * 5_000 }) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port, max_response_body_bytesize: 1_000_i64)
        expect_raises(Amber::HTTP2::Client::ResponseTooLargeError, "The response body is larger than max_response_body_bytesize (1000 bytes)") { client.get("/") }
        client.close
      end
    end
  end

  describe "#post with a body" do
    it "returns the response that arrived when the server answers early and closes" do
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        while frame = peer.next_frame
          peer.take_request(frame)
          if frame.is_a?(H2::HeadersFrame)
            peer.respond(frame.stream_id.to_i, status: 413, body: "")
            sleep 200.milliseconds
            peer.close
            break
          end
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true, read_timeout: 3.seconds)
      started_at = Time.instant
      response = client.post("/upload", body: "x" * 1_000_000)
      response.status_code.should eq 413
      (Time.instant - started_at).should be < 2.seconds
      client.close
      server.close
    end

    it "sends an IO::Memory body from its position over HTTP/1.1" do
      echo = ->(context : HTTP::Server::Context) { context.response.print(context.request.body.try(&.gets_to_end)) }
      serving_http1(echo) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port)
        body = IO::Memory.new("skipXYZ")
        body.pos = 4
        client.post("/", body: body).body.should eq "XYZ"
        client.close
      end
    end
  end

  describe "HTTP/1.1 connections" do
    it "serves a request made inside another request's block" do
      handler = ->(context : HTTP::Server::Context) { context.response.print "hi #{context.request.path}" }
      serving_http1(handler) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port)
        inner_body = client.get("/outer") do |response|
          response.body_io.gets_to_end.should eq "hi /outer"
          client.get("/inner").body
        end
        inner_body.should eq "hi /inner"
        client.close
      end
    end

    it "lets an error from the caller's block through unchanged" do
      serving_http1(->(context : HTTP::Server::Context) { context.response.print "hi" }) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port)
        error = expect_raises(IO::Error, "the caller's own disk write failed") do
          client.get("/") { raise IO::Error.new("the caller's own disk write failed") }
        end
        error.class.should eq IO::Error
        client.get("/").body.should eq "hi"
        client.close
      end
    end

    it "raises TimeoutError when the body stalls past the read timeout" do
      server = serving_raw_http1 do |socket|
        read_request_head(socket)
        socket << "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\npartial"
        socket.flush
        sleep 2.seconds
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.local_address.port, read_timeout: 300.milliseconds)
      expect_raises(Amber::HTTP2::Client::TimeoutError, "No HTTP/1.1 response bytes arrived within the read timeout of 00:00:00.300000000") { client.get("/") }
      client.close
      server.close
    end

    it "closes without waiting for a request in flight, which then fails" do
      server = serving_raw_http1 do |socket|
        read_request_head(socket)
        socket << "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\npartial"
        socket.flush
        sleep 2.seconds
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.local_address.port)
      outcome = Channel(String).new(1)
      spawn do
        begin
          client.get("/") { |response| response.body_io.gets_to_end }
          outcome.send("finished")
        rescue error : Amber::HTTP2::Client::Error
          outcome.send(error.class.name)
        end
      end
      sleep 200.milliseconds
      started_at = Time.instant
      client.close
      # The server holds the body for 2 s: a close that waited would take
      # about that long.
      (Time.instant - started_at).should be < 500.milliseconds
      select
      when result = outcome.receive
        result.should eq "Amber::HTTP2::Client::ConnectionLostError"
      when timeout(1.second)
        fail "the request in flight did not end after close"
      end
      server.close
    end
  end

  describe "HTTP/1.1 connections after the block" do
    it "returns as the block does when a large rest of the body trickles in" do
      server = serving_raw_http1 do |socket|
        read_request_head(socket)
        socket << "HTTP/1.1 200 OK\r\nContent-Length: 1000000\r\n\r\nfirst"
        socket.flush
        20.times do
          sleep 300.milliseconds
          socket << "x"
          socket.flush
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.local_address.port, read_timeout: 1.second,
        request_timeout: 2.seconds)
      started_at = Time.instant
      client.get("/big") { |response| response.body_io.read(Bytes.new(5)) }
      (Time.instant - started_at).should be < 500.milliseconds
      client.close
      server.close
    end

    it "closes the connection, unread, when the block leaves part of the body, so each request opens its own" do
      accepted_count = Atomic(Int32).new(0)
      server = serving_raw_http1 do |socket|
        accepted_count.add(1)
        3.times do
          read_request_head(socket)
          socket << "HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\n" << ("r" * 1000)
          socket.flush
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.local_address.port)
      3.times do
        client.get("/") { |response| response.body_io.read(Bytes.new(10)) }
      end
      accepted_count.get.should eq 3
      client.close
      server.close
    end
  end

  describe "HTTP/1.1 request timeout" do
    it "bounds a response head the server trickles byte by byte" do
      server = serving_raw_http1 do |socket|
        read_request_head(socket)
        "HTTP/1.1 200 OK\r\nX-Slow: ssssssssssssssssssssssssssssssssssssssss\r\nContent-Length: 0\r\n\r\n".each_char do |char|
          socket << char
          socket.flush
          sleep 50.milliseconds
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.local_address.port, read_timeout: 1.second,
        request_timeout: 500.milliseconds)
      started_at = Time.instant
      expect_raises(Amber::HTTP2::Client::TimeoutError, /request timeout/) { client.get("/") }
      (Time.instant - started_at).should be < 1.second
      client.close
      server.close
    end
  end

  describe "#max_http1_connections" do
    it "caps the HTTP/1.1 connections, and the requests over it wait for one" do
      running = Atomic(Int32).new(0)
      most_running = Atomic(Int32).new(0)
      handler = ->(context : HTTP::Server::Context) do
        now_running = running.add(1) + 1
        most_running.max(now_running)
        sleep 100.milliseconds
        running.sub(1)
        context.response.print "done"
      end
      serving_http1(handler) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 2)
        client.get("/").body.should eq "done"
        results = Channel(String).new(6)
        6.times { spawn { results.send(client.get("/").body) } }
        Array.new(6) { results.receive }.should eq ["done"] * 6
        most_running.get.should be <= 2
        client.close
      end
    end

    it "keeps every connection a burst used, so the next burst opens none" do
      burst_size = 16
      arrived_count = Atomic(Int32).new(0)
      collection_of_remote_addresses = Set(String).new
      # Handler fibers may run on several threads (-Dpreview_mt): the Set
      # is shared, so every access takes the lock.
      remote_addresses_lock = Mutex.new
      handler = ->(context : HTTP::Server::Context) do
        remote_address = context.request.remote_address.to_s
        remote_addresses_lock.synchronize { collection_of_remote_addresses << remote_address }
        # Each request waits for the rest of its burst, so the burst holds
        # burst_size connections open at once.
        arrival_number = arrived_count.add(1) + 1
        burst_end = ((arrival_number - 1) // burst_size + 1) * burst_size
        until arrived_count.get >= burst_end
          sleep 1.millisecond
        end
        context.response.print "done"
      end
      serving_http1(handler) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 64, read_timeout: 5.seconds)
        2.times do
          results = Channel(String).new(burst_size)
          burst_size.times { spawn { results.send(client.get("/").body) } }
          Array.new(burst_size) { results.receive }.should eq ["done"] * burst_size
          client.spec_idle_http1_session_count.should eq burst_size
        end
        # A client that closed the connections over a fixed idle count
        # (8 before) opened 24 here; under load that churn exhausted the
        # ephemeral ports and connects failed with EADDRNOTAVAIL.
        remote_addresses_lock.synchronize { collection_of_remote_addresses.size }.should eq burst_size
        client.close
      end
    end

    it "closes idle connections past http1_idle_timeout as others are released" do
      burst_size = 3
      arrived_count = Atomic(Int32).new(0)
      handler = ->(context : HTTP::Server::Context) do
        arrival_number = arrived_count.add(1) + 1
        if arrival_number <= burst_size
          until arrived_count.get >= burst_size
            sleep 1.millisecond
          end
        end
        context.response.print "done"
      end
      serving_http1(handler) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 8)
        client.http1_idle_timeout = 100.milliseconds
        results = Channel(String).new(burst_size)
        burst_size.times { spawn { results.send(client.get("/").body) } }
        Array.new(burst_size) { results.receive }.should eq ["done"] * burst_size
        client.spec_idle_http1_session_count.should eq burst_size
        # One request at a time reuses the newest idle connection and leaves
        # the two older ones unused until they expire.
        started_at = Time.instant
        while Time.instant - started_at < 250.milliseconds
          client.get("/").body.should eq "done"
          sleep 10.milliseconds
        end
        client.spec_idle_http1_session_count.should eq 1
        client.close
      end
    end

    it "closes idle connections past http1_idle_timeout at checkout, not only at release" do
      burst_size = 3
      arrived_count = Atomic(Int32).new(0)
      probe_arrived = Channel(Nil).new(1)
      probe_released = Channel(Nil).new(1)
      handler = ->(context : HTTP::Server::Context) do
        if context.request.path == "/probe"
          # The probe holds its connection until the spec has looked at
          # what checkout left idle, before anything is released.
          probe_arrived.send(nil)
          probe_released.receive
        else
          arrival_number = arrived_count.add(1) + 1
          if arrival_number <= burst_size
            until arrived_count.get >= burst_size
              sleep 1.millisecond
            end
          end
        end
        context.response.print "done"
      end
      serving_http1(handler) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 8)
        client.http1_idle_timeout = 100.milliseconds
        results = Channel(String).new(burst_size)
        burst_size.times { spawn { results.send(client.get("/").body) } }
        Array.new(burst_size) { results.receive }.should eq ["done"] * burst_size
        client.spec_idle_http1_session_count.should eq burst_size
        # One request refreshes the newest connection; the two older ones
        # stay idle from the burst.
        sleep 60.milliseconds
        client.get("/").body.should eq "done"
        # Past the timeout for the two older ones, not for the newest: the
        # probe reuses the newest, and its checkout closes the two expired
        # ones while nothing has been released.
        sleep 60.milliseconds
        probe_body = Channel(String).new(1)
        spawn { probe_body.send(client.get("/probe").body) }
        probe_arrived.receive
        client.spec_idle_http1_session_count.should eq 0
        probe_released.send(nil)
        probe_body.receive.should eq "done"
        client.close
      end
    end

    it "raises TimeoutError when no connection frees up within the clock" do
      handler = ->(context : HTTP::Server::Context) do
        sleep 1.second
        context.response.print "slow"
      end
      serving_http1(handler) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port, max_http1_connections: 1, read_timeout: 300.milliseconds)
        client.read_timeout = 3.seconds
        client.get("/").body.should eq "slow"
        client.spec_http1_busy_count.should eq 0
        spawn { client.get("/") rescue nil }
        # The second request holds the only connection before the clock is
        # shortened, so the shorter clock applies to the third alone, which
        # waits for it.
        wait_for_http1_busy_count(client, 1)
        client.read_timeout = 200.milliseconds
        expect_raises(Amber::HTTP2::Client::TimeoutError, /HTTP\/1.1 connection became free/) { client.get("/") }
        client.close
      end
    end
  end

  describe "#close" do
    it "returns at once while a request is blocked writing its body, which then fails" do
      head_read = Channel(TCPSocket).new(1)
      server_released = Channel(Nil).new(1)
      server = serving_raw_http1 do |socket|
        read_request_head(socket)
        head_read.send(socket)
        # Reads nothing more and holds the socket until the spec lets go, so
        # the client's body write blocks. The 60 s bound only ends a run
        # whose spec stopped early; it is far above every wait below
        # (three 5 s failure bounds), so nothing the client does
        # within them can be rescued by the server letting go on its own.
        select
        when server_released.receive
        when timeout(60.seconds)
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.local_address.port)
      outcome = Channel(String).new(1)
      spawn do
        client.post("/", body: "u" * 64_000_000)
        outcome.send("finished")
      rescue error : Amber::HTTP2::Client::Error
        outcome.send(error.class.name)
      end
      server_socket = select
      when socket = head_read.receive
        socket
      when timeout(5.seconds)
        fail "the request head never reached the server"
      end
      # The 64 MB body fills the socket buffers, so the write is blocked
      # when `close` runs.
      wait_until_writer_blocks(server_socket)
      close_returned = Channel(Nil).new(1)
      spawn do
        client.close
        close_returned.send(nil)
      end
      # Both must happen while the server still holds the socket: a close
      # that waited for the blocked write would return only once the server
      # lets go, which it does only after these checks.
      select
      when close_returned.receive
      when timeout(5.seconds)
        fail "close waited for the blocked write"
      end
      select
      when result = outcome.receive
        result.should eq "Amber::HTTP2::Client::ConnectionLostError"
      when timeout(5.seconds)
        fail "the blocked request did not end after close"
      end
      server_released.send(nil)
      server.close
    end
  end

  describe "a shared dial that fails" do
    it "gives each waiting request an error object of its own" do
      client = Amber::HTTP2::Client.new("10.255.255.1", 81, connect_timeout: 500.milliseconds)
      errors = Channel(Exception?).new(20)
      20.times do
        spawn do
          client.get("/")
          errors.send(nil)
        rescue error
          errors.send(error)
        end
      end
      list_of_errors = Array.new(20) { errors.receive }.compact
      list_of_errors.size.should eq 20
      list_of_errors.all?(Amber::HTTP2::Client::Error).should be_true
      list_of_errors.map(&.object_id).uniq.size.should eq 20
    end
  end

  describe "round 3" do
    it "fails a request whose body runs to the end of input when close cuts it off" do
      server = serving_raw_http1 do |socket|
        read_request_head(socket)
        socket << "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\npart-one;"
        socket.flush
        sleep 3.seconds
        socket << "part-two"
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.local_address.port)
      spawn do
        sleep 300.milliseconds
        client.close
      end
      expect_raises(Amber::HTTP2::Client::ConnectionLostError, "The HTTP/1.1 client was closed while the response body was read") { client.get("/stream") }
      server.close
    end

    it "serves a request waiting for the only HTTP/1.1 connection in turn, within its read timeout" do
      handler = ->(context : HTTP::Server::Context) do
        sleep 20.milliseconds
        context.response.print "ok"
      end
      serving_http1(handler) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port, read_timeout: 1.second, max_http1_connections: 1)
        client.get("/warm").body.should eq "ok"
        busy_until = Time.instant + 3.seconds
        spawn do
          while Time.instant < busy_until
            begin
              client.get("/busy")
            rescue Amber::HTTP2::Client::Error
              break
            end
          end
        end
        Fiber.yield
        started_at = Time.instant
        begin
          client.get("/waiter").body.should eq "ok"
        rescue error : Amber::HTTP2::Client::TimeoutError
          # Failing is allowed only at the read timeout.
        end
        (Time.instant - started_at).should be < 1.5.seconds
        client.close
      end
    end

    it "keeps the HTTP/1.1 dial count at zero when close lands between creating a dial and opening it" do
      serving_http1(->(context : HTTP::Server::Context) { context.response.print "ok" }) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port)
        client.spec_closes_before_dial = true
        expect_raises(Amber::HTTP2::Client::ConnectionLostError, "The HTTP/2 client was closed while it connected") { client.get("/") }
        client.spec_http1_dial_count.should eq 0
        client.get("/").body.should eq "ok"
        client.spec_http1_dial_count.should eq 0
        client.close
      end
    end
  end

  describe "an HTTP/1.1 waiter whose wait runs out as a connection is handed to it" do
    it "takes what it was handed, so the cap counts return to zero" do
      serving_http1(->(context : HTTP::Server::Context) { context.response.print "ok" }) do |port|
        wait = 20.milliseconds
        client = Amber::HTTP2::Client.new("127.0.0.1", port, read_timeout: wait, max_http1_connections: 1)
        client.get("/warm").body.should eq "ok"
        timed_out_count = 0
        400.times do |trial|
          # The holder lets go within 1 ms either side of the waiter's
          # deadline, so some trials hand over just as the wait runs out.
          offset = (((trial % 21) - 10) * 100).microseconds
          holder_done = Channel(Nil).new
          spawn do
            client.get("/hold") { |_| sleep wait + offset }
          rescue Amber::HTTP2::Client::Error
          ensure
            holder_done.send(nil)
          end
          Fiber.yield
          begin
            client.get("/wait")
          rescue Amber::HTTP2::Client::TimeoutError
            timed_out_count += 1
          end
          holder_done.receive
          client.spec_http1_counted_in_use.should eq 0
        end
        timed_out_count.should be > 0
        client.read_timeout = 1.second
        client.get("/after").body.should eq "ok"
        client.close
      end
    end
  end

  describe "GOAWAY with an error code" do
    it "lets the streams at or below its last stream id finish" do
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        if request = peer.next_request
          peer.send_goaway(request.stream_id, H2::ErrorCode::InternalError)
          sleep 50.milliseconds
          peer.respond(request.stream_id, body: "finished anyway")
          sleep 100.milliseconds
        end
      end
      client = h2c_client(server.port)
      client.get("/").body.should eq "finished anyway"
      client.close
      server.close
    end
  end

  describe "#request_timeout" do
    it "bounds the whole request while each read stays within the read timeout" do
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        if request = peer.next_request
          block = HPACK::Encoder.new.encode([HPACK::Header.new(":status", "200")])
          peer.write_frame(H2::HeadersFrame.new(request.stream_id.to_u32, block, end_stream: false, end_headers: true))
          20.times do
            sleep 100.milliseconds
            peer.write_frame(H2::DataFrame.new(request.stream_id.to_u32, "tick".to_slice, end_stream: false))
          end
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true, read_timeout: 1.second,
        request_timeout: 500.milliseconds)
      started_at = Time.instant
      expect_raises(Amber::HTTP2::Client::TimeoutError, /request timeout/) { client.get("/trickle") }
      (Time.instant - started_at).should be < 1.second
      client.close
      server.close
    end
  end

  describe "settings" do
    it "keeps the read timeout a request started with, and gives the next request the new one" do
      body_is_awaited = Channel(Nil).new(8)
      list_of_resets = Channel({UInt32, H2::ErrorCode?}).new(1)
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        block = HPACK::Encoder.new.encode([HPACK::Header.new(":status", "200")])
        if request = peer.next_request
          peer.write_frame(H2::HeadersFrame.new(request.stream_id.to_u32, block, end_stream: false, end_headers: true))
          body_is_awaited.receive
          peer.write_frame(H2::DataFrame.new(request.stream_id.to_u32, "late".to_slice, end_stream: true))
        end
        # The second response has a head and no body.
        if request = peer.next_request
          peer.write_frame(H2::HeadersFrame.new(request.stream_id.to_u32, block, end_stream: false, end_headers: true))
          while frame = peer.next_frame
            if frame.is_a?(H2::RstStreamFrame)
              list_of_resets.send({frame.stream_id, frame.error_code})
              break
            end
          end
        end
      end
      list_of_body_waits = [] of Time::Span
      Amber::HTTP2::Client::RequestClock.spec_as_it_chooses_a_wait = ->(phase : Amber::HTTP2::Client::RequestClock::Phase, wait : Time::Span) do
        if phase.reading_body?
          list_of_body_waits << wait
          body_is_awaited.send(nil)
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true, read_timeout: 2.seconds)
      begin
        # While the clock is held, each socket wait lasts at least 5 s of
        # real time, so a slow machine gets the same result.
        Amber::HTTP2::Client::RequestClock.spec_instant = Time.instant
        body = client.get("/first") do |response|
          client.read_timeout.should eq 2.seconds
          client.read_timeout = 100.milliseconds
          client.read_timeout.should eq 100.milliseconds
          response.body_io.gets_to_end
        end
        body.should eq "late"
        client.read_timeout.should eq 100.milliseconds
        list_of_body_waits.uniq.should eq [2.seconds]

        list_of_body_waits.clear
        error = expect_raises(Amber::HTTP2::Client::TimeoutError) do
          client.get("/second") do |response|
            # The head has arrived: the body read waits in real time.
            Amber::HTTP2::Client::RequestClock.spec_instant = nil
            response.body_io.gets_to_end
          end
        end
        error.message.should eq "No HTTP/2 response bytes arrived on stream 3 within the read timeout of 00:00:00.100000000"
        list_of_body_waits.should eq [100.milliseconds]
        select
        when reset = list_of_resets.receive
          reset.should eq({3_u32, H2::ErrorCode::Cancel})
        when timeout(5.seconds)
          fail "the client did not reset stream 3"
        end
      ensure
        Amber::HTTP2::Client::RequestClock.spec_instant = nil
        Amber::HTTP2::Client::RequestClock.spec_as_it_chooses_a_wait = nil
        client.close
        server.close
      end

      fresh_client = h2c_client(server.port)
      fresh_client.read_timeout.should eq Amber::HTTP2::Client::DEFAULT_READ_TIMEOUT
      fresh_client.close
    end
  end

  describe "a decoded body" do
    it "cuts off coded bytes that follow the end of the coded stream past the body limit" do
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        while request = peer.next_request
          coded = String.new(::Mica::Zlib.encode("short".to_slice)) + ("j" * 5_000)
          peer.respond(request.stream_id, body: coded, list_of_fields: [{"content-encoding", "deflate"}])
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true, max_response_body_bytesize: 1_000_i64)
      expect_raises(Amber::HTTP2::Client::DecodingError, "The response body could not be decoded: Trailing data after the end of the stream (byte 13)") do
        client.get("/") { |response| response.body_io.gets_to_end }
      end
      client.close
      server.close
    end
  end

  describe "#deflate_decode_limits" do
    it "decodes under the limits given to the constructor" do
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        while request = peer.next_request
          coded = String.new(::Mica::Gzip.encode(("q" * 8_000).to_slice))
          peer.respond(request.stream_id, body: coded, list_of_fields: [{"content-encoding", "gzip"}])
        end
      end
      limits = ::Mica::Deflate::DecodeLimits.custom(max_output_bytes: 1_000_i64)
      client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true, deflate_decode_limits: limits)
      client.deflate_decode_limits.max_output_bytes.should eq 1_000
      expect_raises(Amber::HTTP2::Client::DecodingError, "The response body could not be decoded: Output would pass max_output_bytes (1000) (byte 26)") { client.get("/gzip") }
      client.close
      server.close
    end
  end

  describe "Response#was_retried?" do
    it "is true when the server refused the first attempt with REFUSED_STREAM (reports_a_retry_after_refused_stream)" do
      request_count = Atomic(Int32).new(0)
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        while request = peer.next_request
          if request_count.add(1) == 0
            peer.reset(request.stream_id, H2::ErrorCode::RefusedStream)
          else
            peer.respond(request.stream_id, body: "ok #{request.path}")
          end
        end
      end
      client = h2c_client(server.port)
      response = client.get("/refused_once")
      response.body.should eq "ok /refused_once"
      response.was_retried?.should be_true
      client.get("/answered") { |streamed| streamed.was_retried? }.should be_false
      request_count.get.should eq 3
      client.close
      server.close
    end

    it "is false when the first attempt is answered (reports_no_retry_when_first_attempt_answered)" do
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        answer_every_request(peer)
      end
      client = h2c_client(server.port)
      response = client.get("/")
      response.body.should eq "ok"
      response.was_retried?.should be_false
      client.close
      server.close
    end
  end

  describe "#response_head_timeout and #body_read_timeout" do
    it "times a stalled HTTP/1.1 head out at the response head timeout (times_out_a_stalled_http1_head_at_the_head_bound)" do
      server = serving_raw_http1 do |socket|
        read_request_head(socket)
        sleep 3.seconds
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.local_address.port, read_timeout: 5.seconds,
        response_head_timeout: 200.milliseconds, body_read_timeout: 5.seconds)
      started_at = Time.instant
      expect_raises(Amber::HTTP2::Client::TimeoutError, /response head timeout of/) { client.get("/") }
      (Time.instant - started_at).should be < 2.seconds
      client.close
      server.close
    end

    it "times a trickled HTTP/1.1 head out at the response head timeout (times_out_a_trickled_http1_head_at_the_head_bound)" do
      head_bound = 500.milliseconds
      server = serving_raw_http1 do |socket|
        read_request_head(socket)
        # One byte of the head every 0.6 x the bound: each read is within
        # the bound, the head as a whole is not.
        "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".each_char do |char|
          sleep head_bound * 0.6
          socket << char
          socket.flush
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.local_address.port, read_timeout: 5.seconds,
        response_head_timeout: head_bound, body_read_timeout: 5.seconds)
      started_at = Time.instant
      expect_raises(Amber::HTTP2::Client::TimeoutError, /response head timeout of/) { client.get("/") }
      elapsed = Time.instant - started_at
      elapsed.should be >= head_bound * 0.9
      # Three times the bound: more than twice the time waited, while a bound
      # applied at three times its value or more, or not at all (the whole
      # head takes about 13 s), still fails.
      elapsed.should be < head_bound * 3
      client.close
      server.close
    end

    it "times a stalled HTTP/1.1 body out at the body read timeout, not the head bound (times_out_a_stalled_http1_body_at_the_body_bound)" do
      server = serving_raw_http1 do |socket|
        read_request_head(socket)
        # The head arrives after longer than the body bound: the head bound
        # applies to it, not the body bound.
        sleep 400.milliseconds
        socket << "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\npartial"
        socket.flush
        sleep 3.seconds
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.local_address.port, read_timeout: 5.seconds,
        response_head_timeout: 2.seconds, body_read_timeout: 200.milliseconds)
      started_at = Time.instant
      expect_raises(Amber::HTTP2::Client::TimeoutError, /body read timeout of/) { client.get("/") }
      (Time.instant - started_at).should be < 2.seconds
      client.close
      server.close
    end

    it "times a stalled HTTP/2 head out at the response head timeout (times_out_a_stalled_http2_head_at_the_head_bound)" do
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        while peer.next_request
          # Never answers.
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true, read_timeout: 5.seconds,
        response_head_timeout: 200.milliseconds, body_read_timeout: 5.seconds)
      started_at = Time.instant
      expect_raises(Amber::HTTP2::Client::TimeoutError, /response head timeout of/) { client.get("/") }
      (Time.instant - started_at).should be < 2.seconds
      client.close
      server.close
    end

    it "times a stalled HTTP/2 body out at the body read timeout, not the head bound (times_out_a_stalled_http2_body_at_the_body_bound)" do
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        if request = peer.next_request
          sleep 400.milliseconds
          block = HPACK::Encoder.new.encode([HPACK::Header.new(":status", "200")])
          peer.write_frame(H2::HeadersFrame.new(request.stream_id.to_u32, block, end_stream: false, end_headers: true))
          peer.write_frame(H2::DataFrame.new(request.stream_id.to_u32, "partial".to_slice, end_stream: false))
          sleep 3.seconds
        end
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true, read_timeout: 5.seconds,
        response_head_timeout: 2.seconds, body_read_timeout: 200.milliseconds)
      started_at = Time.instant
      expect_raises(Amber::HTTP2::Client::TimeoutError, /body read timeout of/) { client.get("/") }
      (Time.instant - started_at).should be < 2.seconds
      client.close
      server.close
    end

    it "lets the read timeout govern head and body when neither is set (read_timeout_governs_both_when_neither_is_set)" do
      server = serving_raw_http1 do |socket|
        request_line = socket.gets
        read_request_head(socket)
        if request_line.try(&.includes?("/stalled_body"))
          socket << "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\npartial"
          socket.flush
        end
        sleep 3.seconds
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", server.local_address.port, read_timeout: 200.milliseconds)
      client.response_head_timeout.should be_nil
      client.body_read_timeout.should be_nil
      started_at = Time.instant
      expect_raises(Amber::HTTP2::Client::TimeoutError, /within the read timeout of/) { client.get("/stalled_head") }
      expect_raises(Amber::HTTP2::Client::TimeoutError, /within the read timeout of/) { client.get("/stalled_body") }
      (Time.instant - started_at).should be < 3.seconds
      client.close
      server.close
    end
  end
end

require "../../../support/held_connection_stories"

# What the client holds while one request waits for the connection it
# started. Over HTTP/1.1 the dial counts toward the cap and serves only that
# request; over HTTP/2 others may join it.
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

describe "Amber::HTTP2::Client request timeout while connecting" do
  {"TCP", "TLS"}.each do |setup|
    {"HTTP/1.1", "HTTP/2"}.each do |protocol|
      context "with #{setup} setup held, over #{protocol}" do
        it "answers a request without a limit" do
          HeldConnectionStories.tell(setup, protocol, "no limits").should eq <<-STEPS
            before: dials=0 callers=0 counted=0 joinable=false open_sockets=0 busy=0 idle=0
            held: #{held_connection_state(protocol)}
            GET: 200 ok
            after: #{answered_connection_state(protocol, 1_u8)}
            STEPS
        end

        it "answers a request whose response is complete 1 ns before its request timeout" do
          HeldConnectionStories.tell(setup, protocol, "answered just inside the limit").should eq <<-STEPS
            held: #{held_connection_state(protocol)}
            GET: 200 ok
            after: #{answered_connection_state(protocol, 1_u8)}
            STEPS
        end

        {"at the limit", "just past the limit"}.each do |instant|
          it "gives the connection up #{instant}, and 1 ns before the limit still waits" do
            HeldConnectionStories.tell(setup, protocol, instant).should eq <<-STEPS
              before: dials=0 callers=0 counted=0 joinable=false open_sockets=0 busy=0 idle=0
              held: #{held_connection_state(protocol)}
              1 ns before the limit: #{held_connection_state(protocol)}
              GET: Amber::HTTP2::Client::TimeoutError: Connecting to 127.0.0.1:PORT: the request took longer than its request timeout of 00:00:00.100000000
              everyone left: #{given_up_connection_state.sub(" open_sockets=0", "")}
              the dial ended: #{given_up_connection_state}
              its socket was closed by: HTTP/2 client dial
              next GET: 200 ok
              at the end: #{answered_connection_state(protocol, 2_u8)}
              STEPS
          end
        end

        it "gives the connection of a WebSocket up at the limit, and 1 ns before the limit still waits" do
          HeldConnectionStories.tell(setup, protocol, "WebSocket at the limit").should eq <<-STEPS
            held: #{held_connection_state(protocol)}
            1 ns before the limit: #{held_connection_state(protocol)}
            WebSocket: Amber::HTTP2::Client::TimeoutError: Connecting to 127.0.0.1:PORT: the request took longer than its request timeout of 00:00:00.100000000
            everyone left: #{given_up_connection_state.sub(" open_sockets=0", "")}
            the dial ended: #{given_up_connection_state}
            its socket was closed by: HTTP/2 client dial
            next GET: 200 ok
            at the end: #{answered_connection_state(protocol, 2_u8)}
            STEPS
        end

        it "closes a connection that opens as the request timeout passes" do
          HeldConnectionStories.tell(setup, protocol, "opened as the limit passes").should eq <<-STEPS
            held: #{held_connection_state(protocol)}
            GET: Amber::HTTP2::Client::TimeoutError: Connecting to 127.0.0.1:PORT: the request took longer than its request timeout of 00:00:00.100000000
            everyone left: #{given_up_connection_state.sub(" open_sockets=0", "")}
            the dial ended: #{given_up_connection_state}
            next GET: 200 ok
            at the end: #{answered_connection_state(protocol, 2_u8)}
            STEPS
        end

        it "raises a dial's own error when it fails as the request timeout passes" do
          HeldConnectionStories.tell(setup, protocol, "failed as the limit passes").should eq <<-STEPS
            held: #{held_connection_state(protocol)}
            GET: Amber::HTTP2::Client::ConnectionFailedError: the dial failed by itself
            everyone left: #{given_up_connection_state.sub(" open_sockets=0", "")}
            the dial ended: #{given_up_connection_state}
            next GET: 200 ok
            at the end: #{answered_connection_state(protocol, 2_u8)}
            STEPS
        end

        {"starter", "joiner"}.each do |leaving|
          it "answers the other request on the single dial when the #{leaving} times out" do
            HeldConnectionStories.tell(setup, protocol, "shared, #{leaving} times out").should eq <<-STEPS
              held: #{shared_connection_state(1_u8)}
              joined: #{shared_connection_state(2_u8)}
              the one that leaves: Amber::HTTP2::Client::TimeoutError: Connecting to 127.0.0.1:PORT: the request took longer than its request timeout of 00:00:00.100000000
              one left: #{shared_connection_state(1_u8)}
              the one that stays: 200 ok
              after: #{answered_connection_state(protocol, 1_u8)}
              next GET: 200 ok
              at the end: #{answered_connection_state(protocol, 1_u8)}
              STEPS
          end
        end

        it "gives a shared connection up once both requests timed out" do
          HeldConnectionStories.tell(setup, protocol, "shared, both time out").should eq <<-STEPS
            held: #{shared_connection_state(1_u8)}
            joined: #{shared_connection_state(2_u8)}
            the first: Amber::HTTP2::Client::TimeoutError: Connecting to 127.0.0.1:PORT: the request took longer than its request timeout of 00:00:00.100000000
            the second: Amber::HTTP2::Client::TimeoutError: Connecting to 127.0.0.1:PORT: the request took longer than its request timeout of 00:00:00.100000000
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

  it "raises a failed dial's own error in the request that started it and names it in the one that joined" do
    closed_listener = TCPServer.new("127.0.0.1", 0)
    port = closed_listener.local_address.port
    closed_listener.close
    client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, request_timeout: 5.seconds)
    list_of_outcomes = Array.new(2) { Channel(Exception?).new(1) }
    list_of_outcomes.each do |outcome|
      spawn do
        client.get("/")
        outcome.send(nil)
      rescue error
        outcome.send(error)
      end
    end
    starter_error, joiner_error = list_of_outcomes.map { |outcome| HeldConnectionDoor.receive(outcome, "a GET never ended") }
    starter_error.should be_a(Amber::HTTP2::Client::ConnectionFailedError)
    joiner_error.should be_a(Amber::HTTP2::Client::ConnectionFailedError)
    cause = "Error connecting to '127.0.0.1:#{port}': Connection refused"
    starter_error.try(&.message).should eq "Connecting to 127.0.0.1:#{port} failed: #{cause}"
    joiner_error.try(&.message).should eq "The connection another request opened failed: " \
                                          "Connecting to 127.0.0.1:#{port} failed: #{cause}"
    client.spec_connection_state.should eq given_up_connection_state
    client.close
  end
end

describe "Amber::HTTP2::Client connect timeout" do
  {false, true}.each do |uses_h2c|
    it "gives up a server that never answers the connect, and connects once it does (h2c: #{uses_h2c})" do
      server = HTTP::Server.new { |context| context.response.print "ok" } unless uses_h2c
      hostile_server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        answer_every_request(peer)
      end
      port = hostile_server.port
      if server
        port = server.bind_tcp("127.0.0.1", 0).port
        spawn { server.listen }
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: uses_h2c, connect_timeout: 200.milliseconds)
      begin
        Amber::HTTP2::Client::UpstreamSocket.spec_silent_port = port.to_u16
        started_at = Time.instant
        error = expect_raises(Amber::HTTP2::Client::TimeoutError) { client.get("/") }
        elapsed = Time.instant - started_at
        error.message.should eq "Connecting to 127.0.0.1:#{port} took longer than 00:00:00.200000000"
        elapsed.should be >= 200.milliseconds
        # `connect_timeout` is 200 ms here. Its default is 10 s, so the bound shows that the setting is used.
        elapsed.should be < 5.seconds # 25 times `connect_timeout` (200 ms), half its default (10 s)
        client.spec_connection_state.should eq given_up_connection_state
        Amber::HTTP2::Client::UpstreamSocket.spec_silent_port = nil
        client.get("/").body.should eq "ok"
      ensure
        Amber::HTTP2::Client::UpstreamSocket.spec_silent_port = nil
        client.close
        hostile_server.close
        server.try(&.close)
      end
    end
  end
end

# Lets a spec see how far a stream has come, under the lock that guards it.
class Amber::HTTP2::Client::Connection
  # The one stream the connection has open.
  def spec_only_stream : Stream
    @lock.synchronize { @streams.values.first }
  end

  def spec_has_ended?(stream : Stream) : Bool
    @lock.synchronize { stream.has_ended? }
  end

  def spec_was_released?(stream : Stream) : Bool
    @lock.synchronize { stream.was_released? }
  end
end

class Amber::HTTP2::Client::WebSocketSession
  def spec_tunnel : StreamTunnel
    @tunnel
  end
end

# A client that calls the spec once the response's head has arrived and before
# the form without a block reads the first byte of the body.
private class ClientStoppedBeforeTheBody < Amber::HTTP2::Client
  property before_the_body : Proc(Nil) = -> { }

  private def read_whole_body(body_io : IO, max_bytesize : UInt64) : String
    before_the_body.call
    super
  end
end

private REPORT_BODY = "hello world"

# The request timeout of the examples whose clock the spec holds.
private HELD_REQUEST_TIMEOUT = 100.milliseconds

# Waits until the block returns true; fails the example after 5 seconds.
private def wait_until(failure_message : String, & : -> Bool) : Nil
  deadline = Time.instant + 5.seconds
  until yield
    fail failure_message if Time.instant >= deadline
    sleep 1.millisecond
  end
end

private def open_connection(client : Amber::HTTP2::Client) : Amber::HTTP2::Client::Connection
  client.spec_connection || fail "the client has no HTTP/2 connection"
end

# Waits until the server's whole response has arrived on the only stream of
# *client*, and returns that stream.
private def wait_for_whole_response(client : Amber::HTTP2::Client) : Amber::HTTP2::Client::Stream
  connection = open_connection(client)
  stream = connection.spec_only_stream
  wait_until("the response never ended") { connection.spec_has_ended?(stream) }
  stream
end

# Fires *abandon* once the whole response has arrived, and returns when the
# client has released the stream.
private def abandon_whole_response(client : Amber::HTTP2::Client, abandon : Channel(Nil)) : Nil
  connection = open_connection(client)
  stream = wait_for_whole_response(client)
  abandon.close
  wait_until("the abandoned stream was never released") { connection.spec_was_released?(stream) }
end

# Yields a client and a server that answers every request with *body*. With
# *trailer* the response ends with that `x-checksum` field.
private def with_report_server(body : String = REPORT_BODY, trailer : String? = nil, request_timeout : Time::Span? = nil, &)
  server = HTTP2HostileServer.new do |peer, _index|
    peer.send_settings
    while request = peer.next_request
      peer.respond(request.stream_id, body: body, list_of_trailers: trailer ? [{"x-checksum", trailer}] : nil)
    end
  end
  client = ClientStoppedBeforeTheBody.new("127.0.0.1", server.port, h2c: true, request_timeout: request_timeout)
  begin
    yield client
  ensure
    client.close
    server.close
  end
end

# Holds every request clock at one instant and yields it.
private def holding_the_request_clock(& : Time::Instant ->) : Nil
  started_at = Time.instant
  Amber::HTTP2::Client::RequestClock.spec_instant = started_at
  yield started_at
ensure
  Amber::HTTP2::Client::RequestClock.spec_instant = nil
end

# Checks the whole error of a request abandoned on stream 1.
private def should_be_abandoned(error : Amber::HTTP2::Client::AbandonedError) : Nil
  error.message.should eq "GET /report was abandoned by its caller"
  cause = error.cause.should be_a(Amber::HTTP2::Client::StreamClosedError)
  cause.message.should eq "HTTP/2 stream 1 was released by the client"
end

private REQUEST_TIMEOUT_MESSAGE = "The HTTP/2 response body on stream 1 was not read in time: " \
                                  "the request took longer than its request timeout of 00:00:00.100000000"

describe "Amber::HTTP2::Client request that ends between the head and the body" do
  report_request = -> { HTTP::Request.new("GET", "/report") }

  context "the signal fires after the head of a finished response and before its body is read" do
    it "raises AbandonedError, and the connection answers the next request" do
      with_report_server do |client|
        abandon = Channel(Nil).new
        client.before_the_body = -> { abandon_whole_response(client, abandon) }
        error = expect_raises(Amber::HTTP2::Client::AbandonedError) { client.exec(report_request.call, abandon: abandon) }
        should_be_abandoned(error)
        connection = client.spec_connection
        client.before_the_body = -> { }
        client.get("/report").body.should eq REPORT_BODY
        client.spec_connection.should be(connection)
      end
    end

    it "raises AbandonedError in the block form" do
      with_report_server do |client|
        abandon = Channel(Nil).new
        error = expect_raises(Amber::HTTP2::Client::AbandonedError) do
          client.exec(report_request.call, abandon: abandon) do |response|
            abandon_whole_response(client, abandon)
            response.body_io.gets_to_end
          end
        end
        should_be_abandoned(error)
      end
    end

    it "raises AbandonedError when the server has closed the connection after its response" do
      has_arrived = Channel(Nil).new
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        if request = peer.next_request
          peer.respond(request.stream_id, body: REPORT_BODY)
          has_arrived.receive?
        end
      end
      client = h2c_client(server.port)
      begin
        abandon = Channel(Nil).new
        error = expect_raises(Amber::HTTP2::Client::AbandonedError) do
          client.exec(report_request.call, abandon: abandon) do |response|
            connection = open_connection(client)
            wait_for_whole_response(client)
            has_arrived.close
            wait_until("the connection never ended") { connection.over? }
            abandon_whole_response(client, abandon)
            response.body_io.gets_to_end
          end
        end
        should_be_abandoned(error)
      ensure
        has_arrived.close
        client.close
        server.close
      end
    end

    it "gives the dropped bytes back to the connection's window, so a second long response fits" do
      # Three DATA frames of 16,000 bytes; two such responses pass 65,535.
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        while request = peer.next_request
          stream_id = request.stream_id.to_u32
          block = HPACK::Encoder.new.encode([HPACK::Header.new(":status", "200")])
          peer.write_frame(H2::HeadersFrame.new(stream_id, block, end_stream: false, end_headers: true))
          3.times { |index| peer.write_frame(H2::DataFrame.new(stream_id, Bytes.new(16_000, 0x61_u8), end_stream: index == 2)) }
        end
      end
      client = ClientStoppedBeforeTheBody.new("127.0.0.1", server.port, h2c: true,
        limits: H2::ConnectionLimits.custom(connection_window_size: 65_535, initial_window_size: 65_535))
      begin
        abandon = Channel(Nil).new
        client.before_the_body = -> { abandon_whole_response(client, abandon) }
        error = expect_raises(Amber::HTTP2::Client::AbandonedError) { client.exec(report_request.call, abandon: abandon) }
        should_be_abandoned(error)
        connection = client.spec_connection
        client.before_the_body = -> { }
        client.get("/report").body.bytesize.should eq 48_000
        client.spec_connection.should be(connection)
      ensure
        client.close
        server.close
      end
    end
  end

  context "the request timeout ends the request at the same moment" do
    {"at the limit" => 0.nanoseconds, "1 ns past the limit" => 1.nanosecond}.each do |instant, excess|
      it "raises TimeoutError #{instant}" do
        with_report_server(request_timeout: HELD_REQUEST_TIMEOUT) do |client|
          holding_the_request_clock do |started_at|
            client.before_the_body = -> do
              wait_for_whole_response(client)
              Amber::HTTP2::Client::RequestClock.spec_instant = started_at + HELD_REQUEST_TIMEOUT + excess
              nil
            end
            error = expect_raises(Amber::HTTP2::Client::TimeoutError) { client.exec(report_request.call) }
            error.message.should eq REQUEST_TIMEOUT_MESSAGE
          end
        end
      end
    end

    it "returns the whole body 1 ns before the limit" do
      with_report_server(request_timeout: HELD_REQUEST_TIMEOUT) do |client|
        holding_the_request_clock do |started_at|
          client.before_the_body = -> do
            wait_for_whole_response(client)
            Amber::HTTP2::Client::RequestClock.spec_instant = started_at + HELD_REQUEST_TIMEOUT - 1.nanosecond
            nil
          end
          client.exec(report_request.call).body.should eq REPORT_BODY
        end
      end
    end
  end

  context "part of the body was read before the signal" do
    {1, REPORT_BODY.bytesize - 1}.each do |read_bytesize|
      it "raises AbandonedError on the next read after #{read_bytesize} of #{REPORT_BODY.bytesize} bytes" do
        with_report_server do |client|
          abandon = Channel(Nil).new
          first_part = ""
          has_read_on = false
          error = expect_raises(Amber::HTTP2::Client::AbandonedError) do
            client.exec(report_request.call, abandon: abandon) do |response|
              first_part = response.body_io.read_string(read_bytesize)
              abandon_whole_response(client, abandon)
              response.body_io.read(Bytes.new(REPORT_BODY.bytesize))
              has_read_on = true
            end
          end
          should_be_abandoned(error)
          first_part.should eq REPORT_BODY[0, read_bytesize]
          has_read_on.should be_false
        end
      end
    end

    it "raises TimeoutError on the next read once the request timeout has passed" do
      with_report_server(request_timeout: HELD_REQUEST_TIMEOUT) do |client|
        holding_the_request_clock do |started_at|
          first_part = ""
          error = expect_raises(Amber::HTTP2::Client::TimeoutError) do
            client.exec(report_request.call) do |response|
              first_part = response.body_io.read_string(5)
              wait_for_whole_response(client)
              Amber::HTTP2::Client::RequestClock.spec_instant = started_at + HELD_REQUEST_TIMEOUT
              response.body_io.gets_to_end
            ensure
              # The failed read gave the stream back.
              response.body_io.closed?.should be_true if response
            end
          end
          error.message.should eq REQUEST_TIMEOUT_MESSAGE
          first_part.should eq "hello"
        end
      end
    end
  end

  context "a response whose body is empty, and one read to its end" do
    it "ends an empty body cleanly when the signal fires before it is read" do
      with_report_server(body: "") do |client|
        abandon = Channel(Nil).new
        client.before_the_body = -> { abandon_whole_response(client, abandon) }
        response = client.exec(report_request.call, abandon: abandon)
        response.status_code.should eq 200
        response.body.should eq ""
      end
    end

    it "ends an empty body cleanly when the request timeout passes before it is read" do
      with_report_server(body: "", request_timeout: HELD_REQUEST_TIMEOUT) do |client|
        holding_the_request_clock do |started_at|
          client.before_the_body = -> do
            wait_for_whole_response(client)
            Amber::HTTP2::Client::RequestClock.spec_instant = started_at + HELD_REQUEST_TIMEOUT
            nil
          end
          client.exec(report_request.call).body.should eq ""
        end
      end
    end

    it "ends a body cleanly, with its trailers, when the signal fires after its last byte was read" do
      with_report_server(trailer: "abc") do |client|
        abandon = Channel(Nil).new
        client.exec(report_request.call, abandon: abandon) do |response|
          response.body_io.read_string(REPORT_BODY.bytesize).should eq REPORT_BODY
          abandon_whole_response(client, abandon)
          2.times { response.body_io.read(Bytes.new(1)).should eq 0 }
          response.headers["x-checksum"].should eq "abc"
        end
      end
    end

    it "ends a body cleanly when the request timeout passes after its last byte was read" do
      with_report_server(request_timeout: HELD_REQUEST_TIMEOUT) do |client|
        holding_the_request_clock do |started_at|
          client.exec(report_request.call) do |response|
            response.body_io.read_string(REPORT_BODY.bytesize).should eq REPORT_BODY
            wait_for_whole_response(client)
            Amber::HTTP2::Client::RequestClock.spec_instant = started_at + HELD_REQUEST_TIMEOUT
            2.times { response.body_io.read(Bytes.new(1)).should eq 0 }
          end
        end
      end
    end
  end
end

describe "Amber::HTTP2::Client WebSocket whose stream is released with bytes unread" do
  # Yields a session whose server sent the text message "bye" and ended its
  # side, and a channel that makes the server close the connection.
  with_ended_session = ->(example : Proc(Amber::HTTP2::Client, Amber::HTTP2::Client::WebSocketSession, Channel(Nil), Nil)) do
    must_close = Channel(Nil).new
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings([H2::Setting.new(H2::SettingId::EnableConnectProtocol, 1_u32)])
      while frame = peer.next_frame
        peer.take_request(frame)
        next unless frame.is_a?(H2::HeadersFrame)
        peer.respond(frame.stream_id.to_i, body: "\x81\x03bye")
        must_close.receive?
        break
      end
    end
    client = h2c_client(server.port)
    begin
      session = client.open_websocket("/ws")
      wait_for_whole_response(client)
      example.call(client, session, must_close)
    ensure
      must_close.close
      client.close
      server.close
    end
  end

  it "raises StreamClosedError from the tunnel's next read" do
    with_ended_session.call(->(client : Amber::HTTP2::Client, session : Amber::HTTP2::Client::WebSocketSession, _must_close : Channel(Nil)) do
      connection = open_connection(client)
      connection.release(connection.spec_only_stream)
      error = expect_raises(Amber::HTTP2::Client::StreamClosedError) { session.spec_tunnel.read(Bytes.new(8)) }
      error.message.should eq "HTTP/2 stream 1 was released by the client"
      nil
    end)
  end

  it "still reads the message that had arrived when the connection ended before its close" do
    with_ended_session.call(->(client : Amber::HTTP2::Client, session : Amber::HTTP2::Client::WebSocketSession, must_close : Channel(Nil)) do
      connection = open_connection(client)
      must_close.close
      wait_until("the connection never ended") { connection.over? }
      expect_raises(Amber::HTTP2::Client::ConnectionLostError, "The server ended HTTP/2 stream 1; nothing more can be sent") { session.close }
      session.receive?.should eq "bye"
      session.receive?.should be_nil
      nil
    end)
  end
end

# Exposes protected stream transitions to the in-memory proof walk.
class Amber::HTTP2::Client::Stream
  def spec_append(data : Bytes) : Nil
    append(data)
  end

  def spec_mark_ended : Nil
    mark_ended
  end

  def spec_mark_released : Nil
    mark_released
  end

  def spec_fail(error : Amber::HTTP2::Client::Error) : Nil
    fail(error)
  end

  def spec_take_into(slice : Bytes) : Int32
    take_into(slice)
  end

  def spec_discard : Int32
    discard
  end

  def spec_buffered_bytesize : UInt32
    buffered_bytesize
  end

  def spec_read_facts(
    *,
    is_connection_over : Bool,
    bytes_waiting : UInt32 = buffered_bytesize,
    has_abandon_signal_fired : Bool = false,
    time_left_of_request : Time::Span? = nil,
  ) : BodyReadRule::Facts
    read_facts(
      is_connection_over: is_connection_over,
      bytes_waiting: bytes_waiting,
      has_abandon_signal_fired: has_abandon_signal_fired,
      time_left_of_request: time_left_of_request,
    )
  end
end

# Moves walked in every reachable order by the in-memory response body proof.
private enum BodyProofMove : UInt8
  BytesArrive
  ResponseEnds
  BodyIsRead
  SignalFires
  TimePasses
  StreamIsReleased
  ConnectionEnds
end

# Plain-word rules from issue #2452 checked after every step of the walk.
private enum BodyProofRuleId : UInt8
  AbandonedWithUnreadOrUnfinished
  TimeoutWithUnreadOrUnfinished
  UnreadBytesBeforeTimeout
  EmptyOrFullyReadCleanEnd
  ReleasedWithoutSignal
  TunnelAfterConnectionEnded
  ConnectionFailedBeforeEnd
  LiveStreamWaits

  def description : String
    case self
    in .abandoned_with_unread_or_unfinished?
      "An abandoned request whose server sent unread body bytes or had not ended the response raises AbandonedError and never ends cleanly"
    in .timeout_with_unread_or_unfinished?
      "A request past its request timeout raises TimeoutError when body bytes wait or the response has not ended"
    in .unread_bytes_before_timeout?
      "A stream with unread body bytes waiting before its request timeout returns those bytes"
    in .empty_or_fully_read_clean_end?
      "A response whose body is empty, or whose every byte was already read before release, ends cleanly even after the signal fires or the timeout passes"
    in .released_without_signal?
      "A stream released without the abandon signal raises StreamClosedError when unread bytes were dropped or the server had not ended the response"
    in .tunnel_after_connection_ended?
      "A WebSocket tunnel whose connection ended before release keeps arrived bytes and ends cleanly once every byte is read"
    in .connection_failed_before_end?
      "A stream whose connection ended before the server ended the response fails once arrived bytes are read"
    in .live_stream_waits?
      "A live stream with no bytes waiting, not ended, not released, not failed and not past its request timeout waits"
    end
  end
end

# Elapsed times walked when a request timeout is set (0, 1 ns before, at, 1 ns past).
private PROOF_TIME_STAGES = {
  0.nanoseconds,
  HELD_REQUEST_TIMEOUT - 1.nanosecond,
  HELD_REQUEST_TIMEOUT,
  HELD_REQUEST_TIMEOUT + 1.nanosecond,
}

# Pure history facts of one state in the in-memory walk; used as the independent
# oracle so a fault in `BodyReadRule` or `Stream` fails loudly.
private struct BodyProofState
  getter? carries_tunnel : Bool
  getter? has_request_timeout : Bool
  getter total_body_bytes : UInt8
  getter bytes_sent : UInt8
  getter bytes_sent_while_attached : UInt8
  getter bytes_read : UInt8
  getter? was_released : Bool
  getter? was_released_while_unread_bytes_waited : Bool
  getter? connection_was_over_when_released : Bool
  getter? server_sent_end : Bool
  getter? server_ended_while_attached : Bool
  getter? has_abandon_signal_fired : Bool
  getter? is_connection_over : Bool
  getter? connection_failed_before_end : Bool
  getter time_stage : UInt8

  def initialize(
    @carries_tunnel : Bool,
    @has_request_timeout : Bool,
    @total_body_bytes : UInt8,
    @bytes_sent : UInt8 = 0_u8,
    @bytes_sent_while_attached : UInt8 = 0_u8,
    @bytes_read : UInt8 = 0_u8,
    @was_released : Bool = false,
    @was_released_while_unread_bytes_waited : Bool = false,
    @connection_was_over_when_released : Bool = false,
    @server_sent_end : Bool = false,
    @server_ended_while_attached : Bool = false,
    @has_abandon_signal_fired : Bool = false,
    @is_connection_over : Bool = false,
    @connection_failed_before_end : Bool = false,
    @time_stage : UInt8 = 0_u8,
  )
  end

  def elapsed : Time::Span
    PROOF_TIME_STAGES[@time_stage]
  end

  def time_left_of_request : Time::Span?
    @has_request_timeout ? HELD_REQUEST_TIMEOUT - elapsed : nil
  end

  # Literal expected value of whether release dropped unread body bytes, computed
  # from history facts alone without calling `BodyReadRule`.
  def expected_dropped_body_bytes? : Bool
    @was_released_while_unread_bytes_waited && !(@connection_was_over_when_released && @carries_tunnel)
  end

  # Literal expected unread bytes still waiting in the stream buffer.
  def expected_bytes_waiting : UInt32
    expected_dropped_body_bytes? ? 0_u32 : (@bytes_sent_while_attached - @bytes_read).to_u32
  end

  # Literal expected timeout state from the elapsed `Time::Span` value.
  def expected_timeout_passed? : Bool
    !@carries_tunnel && @has_request_timeout && elapsed >= HELD_REQUEST_TIMEOUT
  end

  # Literal expected outcome and governing plain-word rule from issue #2452.
  def expected_outcome_and_rule : {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome, BodyProofRuleId}
    if expected_bytes_waiting > 0_u32
      if expected_timeout_passed?
        if @has_abandon_signal_fired && !@carries_tunnel
          return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::AbandonedError, BodyProofRuleId::AbandonedWithUnreadOrUnfinished}
        end
        return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::TimeoutError, BodyProofRuleId::TimeoutWithUnreadOrUnfinished}
      end
      if @carries_tunnel && @was_released && @connection_was_over_when_released
        return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::Bytes, BodyProofRuleId::TunnelAfterConnectionEnded}
      end
      return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::Bytes, BodyProofRuleId::UnreadBytesBeforeTimeout}
    end

    if @server_ended_while_attached && !expected_dropped_body_bytes?
      if @carries_tunnel && @was_released && @connection_was_over_when_released
        return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::CleanEnd, BodyProofRuleId::TunnelAfterConnectionEnded}
      end
      return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::CleanEnd, BodyProofRuleId::EmptyOrFullyReadCleanEnd}
    end

    if @connection_failed_before_end
      if @has_abandon_signal_fired && !@carries_tunnel
        return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::AbandonedError, BodyProofRuleId::AbandonedWithUnreadOrUnfinished}
      end
      return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::ConnectionLostError, BodyProofRuleId::ConnectionFailedBeforeEnd}
    end

    if @was_released
      if @has_abandon_signal_fired && !@carries_tunnel
        return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::AbandonedError, BodyProofRuleId::AbandonedWithUnreadOrUnfinished}
      end
      return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::StreamClosedError, BodyProofRuleId::ReleasedWithoutSignal}
    end

    if expected_timeout_passed?
      if @has_abandon_signal_fired && !@carries_tunnel
        return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::AbandonedError, BodyProofRuleId::AbandonedWithUnreadOrUnfinished}
      end
      return {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::TimeoutError, BodyProofRuleId::TimeoutWithUnreadOrUnfinished}
    end

    {Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::Wait, BodyProofRuleId::LiveStreamWaits}
  end

  # Returns the next pure history state after *move*, or nil if *move* does not
  # apply in this state.
  def apply_move(move : BodyProofMove) : BodyProofState?
    case move
    in .bytes_arrive?
      return nil if @is_connection_over || @server_sent_end || @bytes_sent >= @total_body_bytes
      attached_bytes = @was_released ? @bytes_sent_while_attached : @bytes_sent_while_attached + 1_u8
      copy_with(bytes_sent: @bytes_sent + 1_u8, bytes_sent_while_attached: attached_bytes)
    in .response_ends?
      return nil if @is_connection_over || @server_sent_end || @bytes_sent != @total_body_bytes
      ended_attached = @was_released ? @server_ended_while_attached : true
      copy_with(server_sent_end: true, server_ended_while_attached: ended_attached)
    in .body_is_read?
      outcome, _rule = expected_outcome_and_rule
      case outcome
      in .bytes?
        copy_with(bytes_read: @bytes_read + 1_u8)
      in .clean_end?, .timeout_error?, .abandoned_error?, .stream_closed_error?, .connection_lost_error?
        # `ResponseBody#read` releases the stream on clean end (`finish`) and on
        # any error (`close`); `StreamTunnel#read` leaves release to `close`/`abort`.
        return self if @carries_tunnel || @was_released
        released_state
      in .wait?
        self
      end
    in .signal_fires?
      return nil if @carries_tunnel || @has_abandon_signal_fired
      after_release = @was_released ? self : released_state
      after_release.copy_with(has_abandon_signal_fired: true)
    in .time_passes?
      return nil unless @has_request_timeout
      return nil if @time_stage >= (PROOF_TIME_STAGES.size - 1).to_u8
      copy_with(time_stage: @time_stage + 1_u8)
    in .stream_is_released?
      return nil if @was_released
      released_state
    in .connection_ends?
      return nil if @is_connection_over
      failed_before_end = @connection_failed_before_end || (!@was_released && !@server_ended_while_attached)
      copy_with(is_connection_over: true, connection_failed_before_end: failed_before_end)
    end
  end

  private def released_state : BodyProofState
    had_unread = expected_bytes_waiting > 0_u32
    copy_with(
      was_released: true,
      was_released_while_unread_bytes_waited: @was_released_while_unread_bytes_waited || had_unread,
      connection_was_over_when_released: @was_released ? @connection_was_over_when_released : @is_connection_over,
    )
  end

  def copy_with(
    bytes_sent : UInt8 = @bytes_sent,
    bytes_sent_while_attached : UInt8 = @bytes_sent_while_attached,
    bytes_read : UInt8 = @bytes_read,
    was_released : Bool = @was_released,
    was_released_while_unread_bytes_waited : Bool = @was_released_while_unread_bytes_waited,
    connection_was_over_when_released : Bool = @connection_was_over_when_released,
    server_sent_end : Bool = @server_sent_end,
    server_ended_while_attached : Bool = @server_ended_while_attached,
    has_abandon_signal_fired : Bool = @has_abandon_signal_fired,
    is_connection_over : Bool = @is_connection_over,
    connection_failed_before_end : Bool = @connection_failed_before_end,
    time_stage : UInt8 = @time_stage,
  ) : BodyProofState
    BodyProofState.new(
      carries_tunnel: @carries_tunnel,
      has_request_timeout: @has_request_timeout,
      total_body_bytes: @total_body_bytes,
      bytes_sent: bytes_sent,
      bytes_sent_while_attached: bytes_sent_while_attached,
      bytes_read: bytes_read,
      was_released: was_released,
      was_released_while_unread_bytes_waited: was_released_while_unread_bytes_waited,
      connection_was_over_when_released: connection_was_over_when_released,
      server_sent_end: server_sent_end,
      server_ended_while_attached: server_ended_while_attached,
      has_abandon_signal_fired: has_abandon_signal_fired,
      is_connection_over: is_connection_over,
      connection_failed_before_end: connection_failed_before_end,
      time_stage: time_stage,
    )
  end
end

# Replays *trace* on a real `Amber::HTTP2::Client::Stream` using the running
# client's `Stream::BodyReadRule` decisions and returns the resulting stream and
# connection/signal/clock flags.
private def replay_body_proof_on_real_stream(
  initial : BodyProofState,
  trace : Array(BodyProofMove),
) : {Amber::HTTP2::Client::Stream, Bool, Bool, Time::Span?}
  stream = Amber::HTTP2::Client::Stream.new(1, carries_tunnel: initial.carries_tunnel?)
  is_connection_over = false
  has_abandon_signal_fired = false
  time_stage = 0_u8
  read_buffer = Bytes.new(1)

  release_real_stream = -> do
    return if stream.was_released?
    stream.spec_mark_released
    if Amber::HTTP2::Client::Stream::BodyReadRule.drops_unread_bytes_on_release?(is_connection_over, stream.carries_tunnel?)
      stream.spec_discard
    end
  end

  trace.each do |move|
    time_left = initial.has_request_timeout? ? HELD_REQUEST_TIMEOUT - PROOF_TIME_STAGES[time_stage] : nil
    case move
    in .bytes_arrive?
      stream.spec_append(Bytes[0x61_u8]) unless stream.was_released?
    in .response_ends?
      stream.spec_mark_ended unless stream.was_released?
    in .body_is_read?
      facts = stream.spec_read_facts(
        is_connection_over: is_connection_over,
        has_abandon_signal_fired: has_abandon_signal_fired,
        time_left_of_request: time_left,
      )
      outcome = Amber::HTTP2::Client::Stream::BodyReadRule.decide_read(facts)
      case outcome
      in .bytes?
        taken = stream.spec_take_into(read_buffer)
        taken.should eq(1), "Expected real Stream#take_into to copy 1 byte for trace #{trace.inspect}"
      in .clean_end?, .timeout_error?, .abandoned_error?, .stream_closed_error?, .connection_lost_error?
        release_real_stream.call unless stream.carries_tunnel?
      in .wait?
      end
    in .signal_fires?
      has_abandon_signal_fired = true
      release_real_stream.call
    in .time_passes?
      time_stage += 1_u8
    in .stream_is_released?
      release_real_stream.call
    in .connection_ends?
      is_connection_over = true
      if !stream.was_released? && !stream.has_ended?
        stream.spec_fail(Amber::HTTP2::Client::ConnectionLostError.new("The server closed the HTTP/2 connection"))
      end
    end
  end

  final_time_left = initial.has_request_timeout? ? HELD_REQUEST_TIMEOUT - PROOF_TIME_STAGES[time_stage] : nil
  {stream, is_connection_over, has_abandon_signal_fired, final_time_left}
end

# Checks that *stream* and `Stream::BodyReadRule.decide_read` agree with every
# literal fact and plain-word rule for *state* reached via *trace*.
private def verify_body_proof_state(
  initial : BodyProofState,
  state : BodyProofState,
  trace : Array(BodyProofMove),
  rule_hits : Hash(BodyProofRuleId, UInt32),
) : Nil
  stream, is_connection_over, has_abandon_signal_fired, time_left = replay_body_proof_on_real_stream(initial, trace)
  expected_outcome, rule_id = state.expected_outcome_and_rule

  stream.carries_tunnel?.should eq(state.carries_tunnel?),
    "Rule violated: #{rule_id.description} (carries_tunnel? mismatch on trace #{trace.inspect})"
  stream.was_released?.should eq(state.was_released?),
    "Rule violated: #{rule_id.description} (was_released? mismatch on trace #{trace.inspect})"
  stream.has_ended?.should eq(state.server_ended_while_attached?),
    "Rule violated: #{rule_id.description} (has_ended? mismatch on trace #{trace.inspect})"
  stream.has_dropped_body_bytes?.should eq(state.expected_dropped_body_bytes?),
    "Rule violated: #{rule_id.description} (has_dropped_body_bytes? mismatch on trace #{trace.inspect})"
  stream.spec_buffered_bytesize.should eq(state.expected_bytes_waiting),
    "Rule violated: #{rule_id.description} (buffered_bytesize mismatch on trace #{trace.inspect})"

  facts = stream.spec_read_facts(
    is_connection_over: is_connection_over,
    has_abandon_signal_fired: has_abandon_signal_fired,
    time_left_of_request: time_left,
  )
  actual_outcome = Amber::HTTP2::Client::Stream::BodyReadRule.decide_read(facts)
  actual_outcome.should eq(expected_outcome),
    "Rule violated: #{rule_id.description}\n  trace: #{trace.inspect}\n  expected: #{expected_outcome}, got: #{actual_outcome}\n  facts: #{facts.inspect}"
  rule_hits[rule_id] = rule_hits[rule_id] + 1_u32
end

describe Amber::HTTP2::Client::Stream::BodyReadRule do
  describe ".decide_read" do
    it "walks every reachable order of the seven moves in memory through Stream and BodyReadRule" do
      initial_configs = [
        BodyProofState.new(carries_tunnel: false, has_request_timeout: false, total_body_bytes: 0_u8),
        BodyProofState.new(carries_tunnel: false, has_request_timeout: false, total_body_bytes: 1_u8),
        BodyProofState.new(carries_tunnel: false, has_request_timeout: false, total_body_bytes: 2_u8),
        BodyProofState.new(carries_tunnel: false, has_request_timeout: true, total_body_bytes: 0_u8),
        BodyProofState.new(carries_tunnel: false, has_request_timeout: true, total_body_bytes: 1_u8),
        BodyProofState.new(carries_tunnel: false, has_request_timeout: true, total_body_bytes: 2_u8),
        BodyProofState.new(carries_tunnel: true, has_request_timeout: false, total_body_bytes: 0_u8),
        BodyProofState.new(carries_tunnel: true, has_request_timeout: false, total_body_bytes: 1_u8),
        BodyProofState.new(carries_tunnel: true, has_request_timeout: false, total_body_bytes: 2_u8),
      ]
      rule_hits = {} of BodyProofRuleId => UInt32
      BodyProofRuleId.each { |rule_id| rule_hits[rule_id] = 0_u32 }
      visited_states = 0_u32
      checked_transitions = 0_u32

      initial_configs.each do |initial|
        seen = Set(BodyProofState).new
        queue = Deque({BodyProofState, Array(BodyProofMove)}).new
        seen.add(initial)
        queue << {initial, [] of BodyProofMove}

        while item = queue.shift?
          state, trace = item
          verify_body_proof_state(initial, state, trace, rule_hits)
          visited_states += 1_u32

          BodyProofMove.each do |move|
            next_state = state.apply_move(move)
            next unless next_state
            checked_transitions += 1_u32
            next_trace = trace + [move]
            if seen.add?(next_state)
              queue << {next_state, next_trace}
            else
              verify_body_proof_state(initial, next_state, next_trace, rule_hits)
            end
          end
        end
      end

      visited_states.should eq 1_055_u32
      checked_transitions.should eq 3_023_u32
      BodyProofRuleId.each do |rule_id|
        rule_hits[rule_id].should be > 0_u32, "Rule was never exercised: #{rule_id.description}"
      end
    end

    context "at the boundary" do
      it "returns Bytes at 1 ns before request timeout and CleanEnd at 0 unread bytes" do
        before_limit = Amber::HTTP2::Client::Stream::BodyReadRule::Facts.new(
          bytes_waiting: 1_u32,
          has_dropped_body_bytes: false,
          has_response_ended: true,
          was_released: false,
          has_abandon_signal_fired: false,
          time_left_of_request: 1.nanosecond,
          is_connection_over: false,
          carries_tunnel: false,
        )
        Amber::HTTP2::Client::Stream::BodyReadRule.decide_read(before_limit).should eq Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::Bytes

        clean_end = Amber::HTTP2::Client::Stream::BodyReadRule::Facts.new(
          bytes_waiting: 0_u32,
          has_dropped_body_bytes: false,
          has_response_ended: true,
          was_released: true,
          has_abandon_signal_fired: true,
          time_left_of_request: 0.nanoseconds,
          is_connection_over: true,
          carries_tunnel: false,
        )
        Amber::HTTP2::Client::Stream::BodyReadRule.decide_read(clean_end).should eq Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::CleanEnd
      end
    end

    context "just past the boundary" do
      it "returns TimeoutError at 0 ns left, AbandonedError after signal with dropped bytes, and StreamClosedError without signal" do
        at_limit = Amber::HTTP2::Client::Stream::BodyReadRule::Facts.new(
          bytes_waiting: 1_u32,
          has_dropped_body_bytes: false,
          has_response_ended: true,
          was_released: false,
          has_abandon_signal_fired: false,
          time_left_of_request: 0.nanoseconds,
          is_connection_over: false,
          carries_tunnel: false,
        )
        Amber::HTTP2::Client::Stream::BodyReadRule.decide_read(at_limit).should eq Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::TimeoutError

        abandoned = Amber::HTTP2::Client::Stream::BodyReadRule::Facts.new(
          bytes_waiting: 0_u32,
          has_dropped_body_bytes: true,
          has_response_ended: true,
          was_released: true,
          has_abandon_signal_fired: true,
          time_left_of_request: nil,
          is_connection_over: false,
          carries_tunnel: false,
        )
        Amber::HTTP2::Client::Stream::BodyReadRule.decide_read(abandoned).should eq Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::AbandonedError

        closed_tunnel = Amber::HTTP2::Client::Stream::BodyReadRule::Facts.new(
          bytes_waiting: 0_u32,
          has_dropped_body_bytes: true,
          has_response_ended: true,
          was_released: true,
          has_abandon_signal_fired: false,
          time_left_of_request: nil,
          is_connection_over: false,
          carries_tunnel: true,
        )
        Amber::HTTP2::Client::Stream::BodyReadRule.decide_read(closed_tunnel).should eq Amber::HTTP2::Client::Stream::BodyReadRule::Outcome::StreamClosedError

        with_report_server(request_timeout: HELD_REQUEST_TIMEOUT) do |client|
          holding_the_request_clock do |started_at|
            client.before_the_body = -> do
              wait_for_whole_response(client)
              Amber::HTTP2::Client::RequestClock.spec_instant = started_at + HELD_REQUEST_TIMEOUT
              nil
            end
            error = expect_raises(Amber::HTTP2::Client::TimeoutError) { client.exec(HTTP::Request.new("GET", "/report")) }
            error.message.should eq REQUEST_TIMEOUT_MESSAGE
          end
        end
      end
    end
  end

  describe ".drops_unread_bytes_on_release?" do
    it "drops unread bytes for requests in both connection states and for tunnels while the connection is open" do
      Amber::HTTP2::Client::Stream::BodyReadRule.drops_unread_bytes_on_release?(false, false).should be_true
      Amber::HTTP2::Client::Stream::BodyReadRule.drops_unread_bytes_on_release?(true, false).should be_true
      Amber::HTTP2::Client::Stream::BodyReadRule.drops_unread_bytes_on_release?(false, true).should be_true
    end

    context "at the boundary" do
      it "keeps unread bytes only for a WebSocket tunnel once the connection is over" do
        Amber::HTTP2::Client::Stream::BodyReadRule.drops_unread_bytes_on_release?(true, true).should be_false
      end
    end

    context "just past the boundary" do
      it "still drops unread bytes on an open connection for a tunnel, causing StreamClosedError on read" do
        Amber::HTTP2::Client::Stream::BodyReadRule.drops_unread_bytes_on_release?(false, true).should be_true
        with_report_server do |client|
          abandon = Channel(Nil).new
          error = expect_raises(Amber::HTTP2::Client::AbandonedError) do
            client.exec(HTTP::Request.new("GET", "/report"), abandon: abandon) do |response|
              abandon_whole_response(client, abandon)
              response.body_io.read(Bytes.new(1))
            end
          end
          should_be_abandoned(error)
        end
      end
    end
  end

  describe ".abandoned_outcome?" do
    it "turns a read failure into AbandonedError only when the abandon signal fired on a request stream" do
      Amber::HTTP2::Client::Stream::BodyReadRule.abandoned_outcome?(true, false).should be_true
      Amber::HTTP2::Client::Stream::BodyReadRule.abandoned_outcome?(false, false).should be_false
    end

    context "at the boundary" do
      it "never turns a WebSocket tunnel error into AbandonedError" do
        Amber::HTTP2::Client::Stream::BodyReadRule.abandoned_outcome?(true, true).should be_false
        Amber::HTTP2::Client::Stream::BodyReadRule.abandoned_outcome?(false, true).should be_false
      end
    end

    context "just past the boundary" do
      it "raises AbandonedError with StreamClosedError cause when signal fired on a request" do
        with_report_server do |client|
          abandon = Channel(Nil).new
          error = expect_raises(Amber::HTTP2::Client::AbandonedError) do
            client.exec(HTTP::Request.new("GET", "/report"), abandon: abandon) do |response|
              abandon_whole_response(client, abandon)
              response.body_io.read(Bytes.new(1))
            end
          end
          should_be_abandoned(error)
        end
      end
    end
  end
end

describe Amber::HTTP2::Client::Stream::BodyReadRule::Facts do
  describe "#timeout_passed?" do
    it "reports false when no request timeout is set or time remains" do
      no_limit = Amber::HTTP2::Client::Stream::BodyReadRule::Facts.new(
        bytes_waiting: 1_u32,
        has_dropped_body_bytes: false,
        has_response_ended: false,
        was_released: false,
        has_abandon_signal_fired: false,
        time_left_of_request: nil,
        is_connection_over: false,
        carries_tunnel: false,
      )
      no_limit.timeout_passed?.should be_false
    end

    context "at the boundary" do
      it "reports false with 1 ns left and true at 0 ns left" do
        one_ns_left = Amber::HTTP2::Client::Stream::BodyReadRule::Facts.new(
          bytes_waiting: 1_u32,
          has_dropped_body_bytes: false,
          has_response_ended: false,
          was_released: false,
          has_abandon_signal_fired: false,
          time_left_of_request: 1.nanosecond,
          is_connection_over: false,
          carries_tunnel: false,
        )
        one_ns_left.timeout_passed?.should be_false

        zero_left = Amber::HTTP2::Client::Stream::BodyReadRule::Facts.new(
          bytes_waiting: 1_u32,
          has_dropped_body_bytes: false,
          has_response_ended: false,
          was_released: false,
          has_abandon_signal_fired: false,
          time_left_of_request: 0.nanoseconds,
          is_connection_over: false,
          carries_tunnel: false,
        )
        zero_left.timeout_passed?.should be_true
      end
    end

    context "just past the boundary" do
      it "reports true at -1 ns left, ignores timeout on a tunnel, and raises TimeoutError on read" do
        past_limit = Amber::HTTP2::Client::Stream::BodyReadRule::Facts.new(
          bytes_waiting: 1_u32,
          has_dropped_body_bytes: false,
          has_response_ended: false,
          was_released: false,
          has_abandon_signal_fired: false,
          time_left_of_request: -1.nanosecond,
          is_connection_over: false,
          carries_tunnel: false,
        )
        past_limit.timeout_passed?.should be_true

        tunnel_past_limit = Amber::HTTP2::Client::Stream::BodyReadRule::Facts.new(
          bytes_waiting: 1_u32,
          has_dropped_body_bytes: false,
          has_response_ended: false,
          was_released: false,
          has_abandon_signal_fired: false,
          time_left_of_request: -1.nanosecond,
          is_connection_over: false,
          carries_tunnel: true,
        )
        tunnel_past_limit.timeout_passed?.should be_false

        with_report_server(request_timeout: HELD_REQUEST_TIMEOUT) do |client|
          holding_the_request_clock do |started_at|
            client.before_the_body = -> do
              wait_for_whole_response(client)
              Amber::HTTP2::Client::RequestClock.spec_instant = started_at + HELD_REQUEST_TIMEOUT + 1.nanosecond
              nil
            end
            error = expect_raises(Amber::HTTP2::Client::TimeoutError) { client.exec(HTTP::Request.new("GET", "/report")) }
            error.message.should eq REQUEST_TIMEOUT_MESSAGE
          end
        end
      end
    end
  end
end

describe Amber::HTTP2::Client::Connection do
  describe "#read_body" do
    it "copies buffered bytes and returns 0 once the ended response has no dropped bytes" do
      with_report_server do |client|
        client.exec(HTTP::Request.new("GET", "/report")) do |_response|
          connection = open_connection(client)
          stream = wait_for_whole_response(client)
          buffer = Bytes.new(REPORT_BODY.bytesize)
          connection.read_body(stream, buffer).should eq REPORT_BODY.bytesize
          String.new(buffer).should eq REPORT_BODY
          connection.read_body(stream, buffer).should eq 0
        end
      end
    end

    context "at the boundary" do
      it "does not consume buffered bytes for an empty slice and still returns 0 after a release with 0 unread bytes" do
        with_report_server do |client|
          client.exec(HTTP::Request.new("GET", "/report")) do |_response|
            connection = open_connection(client)
            stream = wait_for_whole_response(client)
            connection.read_body(stream, Bytes.empty).should eq 0
            buffer = Bytes.new(REPORT_BODY.bytesize)
            connection.read_body(stream, buffer).should eq REPORT_BODY.bytesize
            String.new(buffer).should eq REPORT_BODY
            connection.release(stream)
            connection.read_body(stream, buffer).should eq 0
          end
        end
      end
    end

    context "just past the boundary" do
      it "raises StreamClosedError when even 1 unread byte was dropped on release" do
        with_report_server do |client|
          client.exec(HTTP::Request.new("GET", "/report")) do |_response|
            connection = open_connection(client)
            stream = wait_for_whole_response(client)
            partial = Bytes.new(REPORT_BODY.bytesize - 1)
            connection.read_body(stream, partial).should eq REPORT_BODY.bytesize - 1
            connection.release(stream)
            error = expect_raises(Amber::HTTP2::Client::StreamClosedError) do
              connection.read_body(stream, Bytes.new(1))
            end
            error.message.should eq "HTTP/2 stream 1 was released by the client"
          end
        end
      end
    end
  end

  describe "#release" do
    it "drops unread body bytes and marks the stream released" do
      with_report_server do |client|
        client.exec(HTTP::Request.new("GET", "/report")) do |_response|
          connection = open_connection(client)
          stream = wait_for_whole_response(client)
          connection.release(stream)
          stream.was_released?.should be_true
          stream.has_dropped_body_bytes?.should be_true
          stream.spec_buffered_bytesize.should eq 0_u32
        end
      end
    end

    context "at the boundary" do
      it "leaves has_dropped_body_bytes? false when 0 unread bytes wait" do
        with_report_server(body: "") do |client|
          client.exec(HTTP::Request.new("GET", "/report")) do |_response|
            connection = open_connection(client)
            stream = wait_for_whole_response(client)
            connection.release(stream)
            stream.was_released?.should be_true
            stream.has_dropped_body_bytes?.should be_false
          end
        end
      end
    end

    context "just past the boundary" do
      it "drops 1 unread byte and causes the next read to raise StreamClosedError" do
        with_report_server(body: "x") do |client|
          client.exec(HTTP::Request.new("GET", "/report")) do |_response|
            connection = open_connection(client)
            stream = wait_for_whole_response(client)
            connection.release(stream)
            stream.has_dropped_body_bytes?.should be_true
            error = expect_raises(Amber::HTTP2::Client::StreamClosedError) do
              connection.read_body(stream, Bytes.new(1))
            end
            error.message.should eq "HTTP/2 stream 1 was released by the client"
          end
        end
      end
    end
  end
end

describe Amber::HTTP2::Client::ResponseBody do
  describe "#read" do
    it "reads the whole response body to clean end" do
      with_report_server do |client|
        client.exec(HTTP::Request.new("GET", "/report")) do |response|
          response.body_io.gets_to_end.should eq REPORT_BODY
          response.body_io.read(Bytes.new(1)).should eq 0
        end
      end
    end

    context "at the boundary" do
      it "returns 0 without consuming bytes for an empty slice and returns the body 1 ns before request_timeout" do
        with_report_server(request_timeout: HELD_REQUEST_TIMEOUT) do |client|
          holding_the_request_clock do |started_at|
            client.exec(HTTP::Request.new("GET", "/report")) do |response|
              wait_for_whole_response(client)
              response.body_io.read(Bytes.empty).should eq 0
              Amber::HTTP2::Client::RequestClock.spec_instant = started_at + HELD_REQUEST_TIMEOUT - 1.nanosecond
              response.body_io.gets_to_end.should eq REPORT_BODY
            end
          end
        end
      end
    end

    context "just past the boundary" do
      it "raises IO::Error on a closed response body and TimeoutError at request_timeout" do
        with_report_server do |client|
          client.exec(HTTP::Request.new("GET", "/report")) do |response|
            wait_for_whole_response(client)
            response.body_io.close
            error = expect_raises(IO::Error) { response.body_io.read(Bytes.new(1)) }
            error.message.should eq "Closed stream"
          end
        end

        with_report_server(request_timeout: HELD_REQUEST_TIMEOUT) do |client|
          holding_the_request_clock do |started_at|
            client.exec(HTTP::Request.new("GET", "/report")) do |response|
              wait_for_whole_response(client)
              Amber::HTTP2::Client::RequestClock.spec_instant = started_at + HELD_REQUEST_TIMEOUT
              error = expect_raises(Amber::HTTP2::Client::TimeoutError) { response.body_io.read(Bytes.new(1)) }
              error.message.should eq REQUEST_TIMEOUT_MESSAGE
            end
          end
        end
      end
    end
  end
end
