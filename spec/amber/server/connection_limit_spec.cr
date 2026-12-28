require "log/spec"
require "../../spec_helper"

private class AnsweringOk
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.print "ok"
  end
end

private def answering_ok : HTTP::Handler
  AnsweringOk.new
end

# Raises for /raise and answers "ok" otherwise.
private class RaisingForRaisePath
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    raise "handler failed" if context.request.path == "/raise"
    context.response.print "ok"
  end
end

private def http2_settings : Amber::Configuration::HTTP2Config
  Amber::Configuration::HTTP2Config.new
end

# Waits until the block returns true, looking every 10 ms, and fails with
# *failure_message* when it is still false after *deadline*.
private def wait_until(failure_message : String, deadline : Time::Span = 10.seconds, &) : Nil
  give_up_at = Time.instant + deadline
  until yield
    fail failure_message if Time.instant > give_up_at
    sleep 10.milliseconds
  end
end

# Sends one keep-alive request on *socket* and returns the response.
private def keep_alive_request(socket : TCPSocket) : HTTP::Client::Response
  socket << "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
  socket.flush
  HTTP::Client::Response.from_io(socket)
end

# A listener that counts the connections it has accepted.
private class ListenerThatCountsAccepts
  include Socket::Server

  getter accepted_count = Atomic(Int32).new(0)

  def initialize(@wrapped : TCPServer)
  end

  def accept : IO
    accept? || raise IO::Error.new("Closed listener")
  end

  def accept? : IO?
    io = @wrapped.accept?
    @accepted_count.add(1) if io
    io
  end

  def close : Nil
    @wrapped.close
  end

  def local_address : Socket::IPAddress
    @wrapped.local_address
  end
end

# Starts *server* listening on 127.0.0.1 and returns its port.
private def listen_on_loopback(server : HTTP::Server) : Int32
  address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
  spawn { server.listen }
  address.port
end

# Sends *text* one byte every *interval*, as a slowloris client does, until
# the server closes the connection. Returns the time from the first byte to
# the close, or nil when the whole text was sent and answered.
private def trickle_until_closed(socket : TCPSocket, text : String, interval : Time::Span) : Time::Span?
  closed_after = Channel(Time::Span?).new(1)
  started_at = Time.instant
  spawn do
    socket.read_timeout = 10.seconds
    line = begin
      socket.gets
    rescue IO::Error
      nil
    end
    closed_after.send(line ? nil : Time.instant - started_at)
  end
  text.each_byte do |byte|
    select
    when result = closed_after.receive
      return result
    else
    end
    begin
      socket.write_byte(byte)
      socket.flush
    rescue IO::Error
      break
    end
    sleep interval
  end
  closed_after.receive
end

# A request head of about 80 bytes; sent a byte every 50 ms it takes 4 s.
SLOW_REQUEST_HEAD = "GET / HTTP/1.1\r\nHost: localhost\r\nX-Slow: #{"a" * 40}\r\n\r\n"

# 32 MiB, more than the socket buffers hold; built only when a client asks.
LARGE_WEB_SOCKET_MESSAGE_BYTESIZE = 32 * 1024 * 1024

# Upgrades every request to a WebSocket that echoes each message, and
# answers "large" with a 32 MiB text message.
private def echoing_web_socket : HTTP::Handler
  HTTP::WebSocketHandler.new do |socket, _context|
    socket.on_message do |message|
      socket.send(message == "large" ? ("a" * LARGE_WEB_SOCKET_MESSAGE_BYTESIZE) : message)
    end
  end
end

# Answers /large with 32 MiB, more than the socket buffers hold, written
# 16 KiB at a time as a streamed response is, and anything else with "ok".
private class AnsweringWithLargeBody
  include HTTP::Handler

  BODY_BYTESIZE = 32 * 1024 * 1024
  PIECE         = Bytes.new(16 * 1024, 'a'.ord.to_u8)

  def call(context : HTTP::Server::Context) : Nil
    context.response.content_type = "text/plain"
    if context.request.path == "/large"
      remaining = BODY_BYTESIZE
      while remaining > 0
        context.response.write(PIECE)
        remaining -= PIECE.size
      end
    else
      context.response.print "ok"
    end
  end
end

# Reads the whole request body and reports what it saw: the bytes it read, or
# the error its read raised.
private class RecordingWholeBody
  include HTTP::Handler

  getter list_of_outcomes = Channel(String).new(1)

  def call(context : HTTP::Server::Context) : Nil
    body = context.request.body
    text = body ? body.gets_to_end : ""
    @list_of_outcomes.send "read #{text.bytesize} bytes"
    context.response.print "ok"
  rescue error
    @list_of_outcomes.send "raised #{error.class}"
    raise error
  end
end

# Reads the whole request body, then answers with its size.
private class ReadingWholeBody
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    body = context.request.body
    size = body ? body.gets_to_end.bytesize : 0
    context.response.print "read #{size}"
  end
end

# Sends a request on a new connection to *port* and returns its body, or
# fails when no answer comes within five seconds.
private def answer_on_new_connection(port : Int32) : String
  socket = TCPSocket.new("127.0.0.1", port)
  socket.read_timeout = 5.seconds
  socket << "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
  socket.flush
  HTTP::Client::Response.from_io(socket).body
ensure
  socket.try &.close
end

# Answers every request with 4 KiB, less than a socket's write buffer.
private class AnsweringFourKib
  include HTTP::Handler

  BODY = "a" * 4096

  def call(context : HTTP::Server::Context) : Nil
    context.response.print BODY
  end
end

# Answers with 64 MiB, written 64 KiB at a time from one buffer.
private class AnsweringWithDownload
  include HTTP::Handler

  PIECE       = Bytes.new(64 * 1024, 'd'.ord.to_u8)
  PIECE_COUNT = 1024

  def call(context : HTTP::Server::Context) : Nil
    context.response.content_type = "application/octet-stream"
    context.response.content_length = PIECE.size.to_i64 * PIECE_COUNT
    PIECE_COUNT.times { context.response.write(PIECE) }
  end
end

# Sends a WebSocket upgrade head with *extra_header* to *port*, and returns the
# status line it is answered with and the seconds until the server closed.
private def upgrade_with_a_body(port : Int32, extra_header : String) : {String?, Float64?}
  socket = TCPSocket.new("127.0.0.1", port)
  socket << "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" \
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n#{extra_header}\r\n\r\n"
  socket.flush
  socket.read_timeout = 8.seconds
  started_at = Time.instant
  status_line = socket.gets
  closed_after = begin
    while line = socket.gets
      break if line.empty?
    end
    socket.skip_to_end
    (Time.instant - started_at).total_seconds
  rescue IO::TimeoutError
    nil
  rescue IO::Error
    (Time.instant - started_at).total_seconds
  end
  {status_line, closed_after}
ensure
  socket.try &.close
end

# All four timeouts at *span*.
private def every_timeout(span : Time::Span) : Amber::Server::ConnectionTimeouts
  Amber::Server::ConnectionTimeouts.new(keep_alive: span, request_head: span, request_body: span, write: span)
end

describe Amber::Server::ConnectionLimit do
  it "counts the slots taken and given back" do
    limit = Amber::Server::ConnectionLimit.new(2)
    limit.take_slot.should be_true
    limit.take_slot.should be_true
    limit.open_connection_count.should eq 2
    limit.give_back_slot
    limit.open_connection_count.should eq 1
  end

  it "makes take_slot wait while every slot is taken, until one is given back" do
    limit = Amber::Server::ConnectionLimit.new(1)
    limit.take_slot.should be_true
    taken = Channel(Bool).new(1)
    spawn { taken.send(limit.take_slot) }

    select
    when taken.receive
      fail "take_slot returned while the only slot was taken"
    when timeout(100.milliseconds)
    end

    limit.give_back_slot
    select
    when result = taken.receive
      result.should be_true
    when timeout(2.seconds)
      fail "take_slot still waited after a slot was given back"
    end
  end

  it "returns false from a waiting take_slot once stopped" do
    limit = Amber::Server::ConnectionLimit.new(1)
    limit.take_slot
    taken = Channel(Bool).new(1)
    spawn { taken.send(limit.take_slot) }
    wait_until("the fiber never waited inside take_slot within 2 s", 2.seconds) { limit.waiting_take_slot_count == 1_u32 }
    # Still waiting: the only slot is taken, so take_slot does not return.
    select
    when taken.receive
      fail "take_slot returned while the only slot was taken"
    when timeout(100.milliseconds)
    end
    limit.stop

    select
    when result = taken.receive
      result.should be_false
    when timeout(2.seconds)
      fail "take_slot still waited after stop"
    end
  end

  describe ".new" do
    it "keeps a limit of 3,000 as a UInt32" do
      limit = Amber::Server::ConnectionLimit.new(3_000)
      limit.max_connections.should eq 3_000_u32
      limit.max_connections.should be_a UInt32
    end

    context "at the boundary: 1, the smallest limit" do
      it "keeps the limit" do
        Amber::Server::ConnectionLimit.new(1).max_connections.should eq 1_u32
      end
    end

    context "at the boundary: 2147483647, the largest limit" do
      it "keeps the limit" do
        Amber::Server::ConnectionLimit.new(2_147_483_647_u32).max_connections.should eq 2_147_483_647_u32
      end
    end

    context "just past the boundary: 0" do
      it "raises with the whole message" do
        error = expect_raises(ArgumentError) { Amber::Server::ConnectionLimit.new(0) }
        error.message.should eq "max_connections must be between 1 and 2147483647, got 0"
      end
    end

    context "just past the boundary: 2147483648" do
      it "raises with the whole message" do
        error = expect_raises(ArgumentError) { Amber::Server::ConnectionLimit.new(2_147_483_648_u32) }
        error.message.should eq "max_connections must be between 1 and 2147483647, got 2147483648"
      end
    end
  end
end

describe Amber::Server::HTTPServerWithConnectionLimits do
  it "serves at most max_connections at once and the next one when a connection closes" do
    limit = Amber::Server::ConnectionLimit.new(2)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, limit)
    port = listen_on_loopback(server)
    list_of_sockets = [] of TCPSocket
    begin
      2.times do
        socket = TCPSocket.new("127.0.0.1", port)
        list_of_sockets << socket
        keep_alive_request(socket).body.should eq "ok"
      end
      wait_until("the two answered keep-alive connections did not both hold a slot within 10 s") { limit.open_connection_count == 2 }

      waiting_socket = TCPSocket.new("127.0.0.1", port)
      list_of_sockets << waiting_socket
      waiting_socket << "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
      waiting_socket.flush
      waiting_socket.read_timeout = 300.milliseconds
      expect_raises(IO::TimeoutError, "Read timed out") { waiting_socket.gets }

      list_of_sockets.first.close
      waiting_socket.read_timeout = 5.seconds
      HTTP::Client::Response.from_io(waiting_socket).body.should eq "ok"
      limit.open_connection_count.should eq 2
    ensure
      list_of_sockets.each { |socket| socket.close unless socket.closed? }
      server.close
    end
  end

  it "accepts no connection while every slot is taken" do
    limit = Amber::Server::ConnectionLimit.new(1)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, limit)
    listener = ListenerThatCountsAccepts.new(TCPServer.new("127.0.0.1", 0))
    server.bind(listener)
    port = listener.local_address.port
    spawn { server.listen }
    held_socket = TCPSocket.new("127.0.0.1", port)
    waiting_socket = TCPSocket.new("127.0.0.1", port)
    begin
      keep_alive_request(held_socket).body.should eq "ok"
      waiting_socket << "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
      waiting_socket.flush
      sleep 200.milliseconds
      listener.accepted_count.get.should eq 1

      held_socket.close
      waiting_socket.read_timeout = 5.seconds
      HTTP::Client::Response.from_io(waiting_socket).body.should eq "ok"
      listener.accepted_count.get.should eq 2
    ensure
      held_socket.close unless held_socket.closed?
      waiting_socket.close
      server.close
    end
  end

  it "gives the slot back when the handler raises" do
    limit = Amber::Server::ConnectionLimit.new(1)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(RaisingForRaisePath.new, http2_settings, limit)
    port = listen_on_loopback(server)
    begin
      failing_socket = TCPSocket.new("127.0.0.1", port)
      failing_socket << "GET /raise HTTP/1.1\r\nHost: localhost\r\n\r\n"
      failing_socket.flush
      failing_socket.read_timeout = 5.seconds
      HTTP::Client::Response.from_io(failing_socket).status_code.should eq 500
      failing_socket.close

      # With one slot, this client is served only if the failed connection gave it back.
      next_socket = TCPSocket.new("127.0.0.1", port)
      next_socket.read_timeout = 5.seconds
      keep_alive_request(next_socket).body.should eq "ok"
      next_socket.close
    ensure
      server.close
    end
  end

  it "closes idle connections at the limit after the timeouts, so a new client is served" do
    limit = Amber::Server::ConnectionLimit.new(2)
    timeouts = Amber::Server::ConnectionTimeouts.new(keep_alive: 300.milliseconds, request_head: 300.milliseconds)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, limit, timeouts)
    port = listen_on_loopback(server)
    # One connection that sent nothing, one that went idle after a request.
    silent_socket = TCPSocket.new("127.0.0.1", port)
    idle_socket = TCPSocket.new("127.0.0.1", port)
    new_socket = nil
    begin
      keep_alive_request(idle_socket).body.should eq "ok"
      # Both took a slot. The count of slots open now lasts only until the
      # 300 ms timeouts close them, so wait on the count of accepts instead.
      wait_until("the silent and the idle connection were not both accepted within 10 s") { limit.accepted_connection_count >= 2 }

      new_socket = TCPSocket.new("127.0.0.1", port)
      new_socket.read_timeout = 5.seconds
      keep_alive_request(new_socket).body.should eq "ok"

      silent_socket.read_timeout = 5.seconds
      silent_socket.gets.should be_nil
      idle_socket.read_timeout = 5.seconds
      idle_socket.gets.should be_nil
    ensure
      silent_socket.close
      idle_socket.close
      new_socket.try &.close
      server.close
    end
  end

  # Design EDGE1 gap G8, spec shortens_idle_keep_alive_under_pressure.
  it "shortens idle keep-alive under pressure, so a new client is served while idle clients hold every slot" do
    limit = Amber::Server::ConnectionLimit.new(10)
    # Two seconds before an idle connection is shed under pressure: long
    # enough that all 10 hold their slots together for the wait below.
    shortened_keep_alive = 2.seconds
    timeouts = Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour, keep_alive_under_pressure: shortened_keep_alive)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, limit, timeouts, reaper_interval: 50.milliseconds)
    port = listen_on_loopback(server)
    list_of_idle_sockets = [] of TCPSocket
    begin
      10.times do
        socket = TCPSocket.new("127.0.0.1", port)
        list_of_idle_sockets << socket
        keep_alive_request(socket).body.should eq "ok"
      end
      # All 10 hold a slot at once; that lasts until the first is shed,
      # about the shortened keep-alive after the first went idle. The
      # accepted count is read first: a slot given back after that read can
      # only lower the difference, so it never reads more connections than
      # held a slot together.
      wait_until("the 10 idle connections did not hold every slot at once within 10 s") do
        accepted = limit.accepted_connection_count
        accepted.to_i64 - limit.given_back_slot_count.to_i64 == 10
      end

      # Every slot is held by an idle keep-alive connection, so the new
      # client waits in the backlog until the reaper sheds idle ones: each
      # scan that finds at least 90% of the slots open closes every
      # keep-alive connection idle longer than the shortened timeout. The
      # connections went idle one after another, so a scan may close only
      # some of them before the server drops below 90%.
      started_at = Time.instant
      new_socket = TCPSocket.new("127.0.0.1", port)
      begin
        new_socket.read_timeout = 10.seconds
        keep_alive_request(new_socket).body.should eq "ok"
      ensure
        new_socket.close
      end
      # keep_alive_under_pressure (2 s) is the time waited; 5 s is 2.5x.
      (Time.instant - started_at).should be < shortened_keep_alive * 2.5

      closed_count = list_of_idle_sockets.count do |socket|
        socket.read_timeout = 100.milliseconds
        begin
          socket.gets.nil?
        rescue IO::TimeoutError
          false
        end
      end
      closed_count.should be >= 2
    ensure
      list_of_idle_sockets.each(&.close)
      server.close
    end
  end

  it "keeps idle keep-alive connections to keep_alive while the server is below 90% of its slots" do
    limit = Amber::Server::ConnectionLimit.new(20)
    timeouts = Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour, keep_alive_under_pressure: 100.milliseconds)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, limit, timeouts, reaper_interval: 50.milliseconds)
    port = listen_on_loopback(server)
    list_of_idle_sockets = [] of TCPSocket
    begin
      5.times do
        socket = TCPSocket.new("127.0.0.1", port)
        socket.read_timeout = 5.seconds
        list_of_idle_sockets << socket
        keep_alive_request(socket).body.should eq "ok"
      end
      sleep 600.milliseconds
      list_of_idle_sockets.each do |socket|
        keep_alive_request(socket).body.should eq "ok"
      end
    ensure
      list_of_idle_sockets.each(&.close)
      server.close
    end
  end

  it "keeps a connection open while its keep-alive requests arrive within the timeout" do
    timeouts = Amber::Server::ConnectionTimeouts.new(keep_alive: 500.milliseconds, request_head: 500.milliseconds)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, nil, timeouts)
    port = listen_on_loopback(server)
    socket = TCPSocket.new("127.0.0.1", port)
    begin
      socket.read_timeout = 5.seconds
      4.times do
        keep_alive_request(socket).body.should eq "ok"
        sleep 200.milliseconds
      end
    ensure
      socket.close
      server.close
    end
  end

  it "closes a client that sends its first request head a byte at a time at the head deadline, and frees its slot" do
    limit = Amber::Server::ConnectionLimit.new(1)
    timeouts = Amber::Server::ConnectionTimeouts.new(keep_alive: 3.seconds, request_head: 500.milliseconds)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, limit, timeouts)
    port = listen_on_loopback(server)
    slow_socket = TCPSocket.new("127.0.0.1", port)
    begin
      # Each byte comes well within the deadline; the head as a whole does not.
      closed_after = trickle_until_closed(slow_socket, SLOW_REQUEST_HEAD, 50.milliseconds) || fail "the server never closed the trickled head"
      closed_after.should be < 1500.milliseconds

      next_socket = TCPSocket.new("127.0.0.1", port)
      next_socket.read_timeout = 5.seconds
      keep_alive_request(next_socket).body.should eq "ok"
      next_socket.close
    ensure
      slow_socket.close
      server.close
    end
  end

  it "gives a later request on a keep-alive connection the same head deadline, from its first byte" do
    head_deadline = 500.milliseconds
    trickle_interval = 50.milliseconds
    timeouts = Amber::Server::ConnectionTimeouts.new(keep_alive: 10.seconds, request_head: head_deadline)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, Amber::Server::ConnectionLimit.new(2), timeouts)
    port = listen_on_loopback(server)
    socket = TCPSocket.new("127.0.0.1", port)
    begin
      socket.read_timeout = 5.seconds
      keep_alive_request(socket).body.should eq "ok"
      sleep 1.second # longer than the head deadline, a tenth of the keep-alive wait

      # Still open: a head deadline started before the first byte would
      # have closed it during the pause, and the trickle below would see
      # that close at once.
      socket.read_timeout = 50.milliseconds
      is_open = begin
        socket.read_byte
        false
      rescue IO::TimeoutError
        true
      rescue IO::Error
        false # reset by the server
      end
      is_open || fail "the keep-alive connection was not open and quiet after the 1 s pause (the server closed it, reset it or sent a byte) before the next request's first byte"

      closed_after = trickle_until_closed(socket, SLOW_REQUEST_HEAD, trickle_interval) || fail "the server never closed the trickled head"
      # The deadline runs from the first byte: no sooner than the deadline
      # less one interval, and well before the 4 s the whole head would take.
      closed_after.should be >= head_deadline - trickle_interval
      closed_after.should be < head_deadline * 3 # request_head (500 ms) is the time waited
    ensure
      socket.close
      server.close
    end
  end

  it "leaves a WebSocket open past every deadline once the connection is upgraded" do
    timeouts = every_timeout(300.milliseconds)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(echoing_web_socket, http2_settings, Amber::Server::ConnectionLimit.new(2), timeouts)
    port = listen_on_loopback(server)
    web_socket = HTTP::WebSocket.new("127.0.0.1", "/", port)
    echoed = Channel(String).new(1)
    web_socket.on_message { |message| echoed.send(message) }
    spawn { web_socket.run }
    begin
      sleep 900.milliseconds
      web_socket.send("still here")
      select
      when message = echoed.receive
        message.should eq "still here"
      when timeout(5.seconds)
        fail "the upgraded connection was closed by the HTTP/1.1 timeouts"
      end
    ensure
      web_socket.close
      server.close
    end
  end

  it "lets a WebSocket write wait on its client past every deadline once the connection is upgraded" do
    timeouts = every_timeout(300.milliseconds)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(echoing_web_socket, http2_settings, Amber::Server::ConnectionLimit.new(2), timeouts)
    port = listen_on_loopback(server)
    socket = TCPSocket.new("127.0.0.1", port)
    begin
      socket.read_timeout = 10.seconds
      socket << "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" \
                "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
      socket.flush
      HTTP::Client::Response.from_io(socket, ignore_body: true).status_code.should eq 101
      protocol = HTTP::WebSocket::Protocol.new(socket, masked: true)
      sleep 600.milliseconds # past every deadline
      protocol.send("large")
      # The server's 32 MiB write waits on this client, which reads nothing
      # for a second.
      sleep 1.second

      received_size = 0
      buffer = Bytes.new(64 * 1024)
      loop do
        info = protocol.receive(buffer)
        received_size += info.size
        break if info.final
      end
      received_size.should eq LARGE_WEB_SOCKET_MESSAGE_BYTESIZE
    ensure
      socket.close
      server.close
    end
  end

  it "answers a WebSocket upgrade request that declares a body with 400 and closes it" do
    limit = Amber::Server::ConnectionLimit.new(1)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(echoing_web_socket, http2_settings, limit, every_timeout(1.second))
    port = listen_on_loopback(server)
    begin
      # A declared body the client never sends, by length and chunked.
      # A repeated Content-Length is one body to stdlib (review-5 probe D3).
      ["Content-Length: 1000", "Content-Length: 1000\r\nContent-Length: 1000", "Transfer-Encoding: chunked"].each do |declared_body|
        status_line, closed_after = upgrade_with_a_body(port, declared_body)
        status_line.should eq "HTTP/1.1 400 Bad Request"
        closed_after.should_not be_nil
        (closed_after || 99.0).should be < 0.5
      end
      answer_on_new_connection(port).should be_a String
    ensure
      server.close
    end
  end

  it "upgrades a WebSocket request declaring a body of 0 bytes and refuses one of 1 byte with 400" do
    limit = Amber::Server::ConnectionLimit.new(2)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(echoing_web_socket, http2_settings, limit, every_timeout(5.seconds))
    port = listen_on_loopback(server)
    request = "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" \
              "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n"
    upgraded = TCPSocket.new("127.0.0.1", port)
    refused = TCPSocket.new("127.0.0.1", port)
    begin
      upgraded.read_timeout = 8.seconds
      upgraded << request << "Content-Length: 0\r\n\r\n"
      upgraded.flush
      upgraded.gets.should eq "HTTP/1.1 101 Switching Protocols"

      refused.read_timeout = 8.seconds
      refused << request << "Content-Length: 1\r\n\r\n"
      refused.flush
      response = HTTP::Client::Response.from_io(refused)
      response.status_code.should eq 400
      response.headers["Connection"].should eq "close"
      refused.gets.should be_nil
    ensure
      upgraded.close
      refused.close
      server.close
    end
  end

  it "closes an idle client on time next to a pipelining client that never reads" do
    limit = Amber::Server::ConnectionLimit.new(4)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(AnsweringFourKib.new, http2_settings, limit, every_timeout(1.second))
    port = listen_on_loopback(server)
    pipelining = TCPSocket.new("127.0.0.1", port)
    idle = nil
    begin
      spawn do
        request = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
        20_000.times { pipelining << request }
        pipelining.flush
      rescue IO::Error
      end
      # Past the write deadline of the responses it stopped reading: the
      # reaper shuts that connection down while its fiber waits to flush,
      # and its slot comes back. Wait for that, not for a fixed time: first
      # the slot taken (the count of accepts, which stays once reached),
      # then given back, both on one 10 s clock.
      give_up_at = Time.instant + 10.seconds
      wait_until("the pipelining connection never took a slot within 10 s", give_up_at - Time.instant) { limit.accepted_connection_count >= 1 }
      wait_until("the pipelining connection still held its slot 10 s after it started, past its 1 s write deadline", give_up_at - Time.instant) { limit.open_connection_count == 0 }

      idle_socket = TCPSocket.new("127.0.0.1", port)
      idle = idle_socket
      idle_socket.read_timeout = 5.seconds
      started_at = Time.instant
      closed = begin
        idle_socket.read_byte.nil?
      rescue IO::TimeoutError
        false
      rescue IO::Error
        true
      end
      closed.should be_true
      (Time.instant - started_at).should be < 2500.milliseconds
    ensure
      idle.try &.close
      pipelining.close
      server.close
    end
  end

  it "closes a client that stops reading its response at the response write deadline, and frees its slot" do
    limit = Amber::Server::ConnectionLimit.new(1)
    timeouts = Amber::Server::ConnectionTimeouts.new(write: 500.milliseconds)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(AnsweringWithLargeBody.new, http2_settings, limit, timeouts)
    port = listen_on_loopback(server)
    stalled_socket = TCPSocket.new("127.0.0.1", port)
    begin
      stalled_socket << "GET /large HTTP/1.1\r\nHost: localhost\r\n\r\n"
      stalled_socket.flush
      # It never reads; the server's write stalls once the buffers are full.

      answer_on_new_connection(port).should eq "ok"
    ensure
      stalled_socket.close
      server.close
    end
  end

  it "closes a client that reads slower than 64 KiB per write timeout, and frees its slot" do
    limit = Amber::Server::ConnectionLimit.new(1)
    timeouts = Amber::Server::ConnectionTimeouts.new(write: 1.second)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(AnsweringWithLargeBody.new, http2_settings, limit, timeouts)
    port = listen_on_loopback(server)
    slow_socket = TCPSocket.new("127.0.0.1", port)
    stop_reading = Channel(Nil).new(1)
    begin
      slow_socket << "GET /large HTTP/1.1\r\nHost: localhost\r\n\r\n"
      slow_socket.flush
      # It reads 4 KiB every 100 ms (40 KiB/s), so each 16 KiB write is
      # accepted in well under the write timeout, but the client accepts
      # less than 64 KiB per second once the socket buffers are full.
      spawn do
        buffer = Bytes.new(4096)
        loop do
          select
          when stop_reading.receive
            break
          when timeout(100.milliseconds)
          end
          break if slow_socket.read(buffer) == 0
        end
      rescue IO::Error
      end

      answer_on_new_connection(port).should eq "ok"
    ensure
      stop_reading.send(nil)
      slow_socket.close
      server.close
    end
  end

  it "lets a 64 MiB download that keeps moving run past the write timeout" do
    timeouts = Amber::Server::ConnectionTimeouts.new(write: 1.second)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(AnsweringWithDownload.new, http2_settings, Amber::Server::ConnectionLimit.new(2), timeouts)
    port = listen_on_loopback(server)
    socket = TCPSocket.new("127.0.0.1", port)
    begin
      socket.read_timeout = 10.seconds
      socket << "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
      socket.flush
      started_at = Time.instant
      response = HTTP::Client::Response.from_io(socket, ignore_body: true)
      response.status_code.should eq 200
      # At most 64 KiB every 2 ms: the whole body takes at least 1,024 reads,
      # so more than 2 s, twice the 1 s write timeout.
      received_size = 0_i64
      buffer = Bytes.new(64 * 1024)
      loop do
        sleep 2.milliseconds
        count = socket.read(buffer)
        break if count == 0
        received_size += count
      end
      elapsed = Time.instant - started_at
      received_size.should eq AnsweringWithDownload::PIECE.size.to_i64 * AnsweringWithDownload::PIECE_COUNT
      elapsed.should be > 1.second
    ensure
      socket.close
      server.close
    end
  end

  it "closes a client that sends its request body a byte at a time at the body deadline, and frees its slot" do
    limit = Amber::Server::ConnectionLimit.new(1)
    timeouts = Amber::Server::ConnectionTimeouts.new(request_head: 5.seconds, request_body: 500.milliseconds)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(ReadingWholeBody.new, http2_settings, limit, timeouts)
    port = listen_on_loopback(server)
    slow_socket = TCPSocket.new("127.0.0.1", port)
    begin
      body = "x" * 40
      slow_socket << "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: #{body.bytesize}\r\n\r\n"
      slow_socket.flush
      # Each byte comes every 100 ms; the whole body would take 4 s.
      closed_after = trickle_until_closed(slow_socket, body, 100.milliseconds)
      closed_after.should_not be_nil
      (closed_after || 99.seconds).should be < 1500.milliseconds

      answer_on_new_connection(port).should eq "read 0"
    ensure
      slow_socket.close
      server.close
    end
  end

  it "raises in the app, never handing it a truncated body, when the body deadline ends a plain read" do
    handler = RecordingWholeBody.new
    timeouts = Amber::Server::ConnectionTimeouts.new(request_head: 3.seconds, request_body: 500.milliseconds, write: 3.seconds)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(handler, http2_settings, Amber::Server::ConnectionLimit.new(1), timeouts)
    port = listen_on_loopback(server)
    socket = TCPSocket.new("127.0.0.1", port)
    begin
      # 9 of 20 body bytes (review-5 probe K), then nothing.
      socket << "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 20\r\n\r\namount=10"
      socket.flush
      outcome = select
      when seen = handler.list_of_outcomes.receive
        seen
      when timeout(5.seconds)
        "nothing within 5 s"
      end
      outcome.should eq "raised HTTP::Server::ClientError"
    ensure
      socket.close
      server.close
    end
  end

  it "logs no 400 or 500 when the body deadline ends a schema parse behind the Error pipe (review-6 probe O)" do
    # The Error pipe answers 404, and logs it, for a request with no route
    # before it calls the next handler, so the path needs a route. Without
    # this draw the parse never runs and the spec fails.
    Amber::Server.router.draw :web do
      post "/cut-cbor", HelloController, :index
    end
    outcome_of_parse = Channel(String).new(1)
    error_pipe = Amber::Pipe::Error.new
    error_pipe.next = ->(context : HTTP::Server::Context) do
      begin
        data = Amber::Schema::Parser::ParserRegistry.parse_request(context.request)
        outcome_of_parse.send "parsed #{data.size} keys"
      rescue error
        outcome_of_parse.send "raised #{error.class}"
        raise error
      end
      context.response.print "ok"
    end
    timeouts = Amber::Server::ConnectionTimeouts.new(request_head: 3.seconds, request_body: 500.milliseconds, write: 3.seconds)
    limit = Amber::Server::ConnectionLimit.new(1)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(error_pipe, http2_settings, limit, timeouts)
    port = listen_on_loopback(server)
    socket = TCPSocket.new("127.0.0.1", port)
    begin
      Log.capture("*", :warn) do |logs|
        # A CBOR map of two pairs, one key sent, then nothing.
        socket << "POST /cut-cbor HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/cbor\r\nContent-Length: 40\r\n\r\n"
        socket.write(Bytes[0xa2, 0x61, 0x61, 0x01])
        socket.flush
        outcome = select
        when seen = outcome_of_parse.receive
          seen
        when timeout(5.seconds)
          "nothing within 5 s"
        end
        outcome.should eq "raised HTTP::Server::ClientError"
        # The connection ends, and its slot comes back, before the logs are read.
        wait_until("the connection did not give its slot back within 10 s of the body error") { limit.open_connection_count == 0 }
        logs.empty
      end
    ensure
      socket.close
      server.close
    end
  end

  it "reads a request body that arrives within the body deadline" do
    timeouts = Amber::Server::ConnectionTimeouts.new(request_head: 5.seconds, request_body: 2.seconds)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(ReadingWholeBody.new, http2_settings, nil, timeouts)
    port = listen_on_loopback(server)
    socket = TCPSocket.new("127.0.0.1", port)
    begin
      socket.read_timeout = 5.seconds
      socket << "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\n\r\nab"
      socket.flush
      sleep 300.milliseconds
      socket << "cde"
      socket.flush
      HTTP::Client::Response.from_io(socket).body.should eq "read 5"
    ensure
      socket.close
      server.close
    end
  end

  it "leaves an HTTP/2 connection to server.http2's timeouts, past every deadline" do
    timeouts = every_timeout(300.milliseconds)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, Amber::Server::ConnectionLimit.new(2), timeouts)
    port = listen_on_loopback(server)
    client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true)
    begin
      client.exec(HTTP::Request.new("GET", "/")).body.should eq "ok"
      server.http2_connection_count.should eq 1
      sleep 700.milliseconds
      server.http2_connection_count.should eq 1
      client.exec(HTTP::Request.new("GET", "/")).body.should eq "ok"
    ensure
      client.close
      server.close
    end
  end

  it "lets listen return when it closes while every slot is taken" do
    limit = Amber::Server::ConnectionLimit.new(1)
    server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, limit)
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    listen_returned = Channel(Nil).new(1)
    spawn do
      server.listen
      listen_returned.send(nil)
    end
    held_socket = TCPSocket.new("127.0.0.1", address.port)
    waiting_socket = TCPSocket.new("127.0.0.1", address.port)
    begin
      keep_alive_request(held_socket).body.should eq "ok"
      wait_until("the held connection did not hold the only slot within 10 s") { limit.open_connection_count == 1 }
      sleep 50.milliseconds

      server.close
      held_socket.close
      select
      when listen_returned.receive
      when timeout(5.seconds)
        fail "listen did not return after close"
      end
    ensure
      held_socket.close unless held_socket.closed?
      waiting_socket.close
    end
  end
end

describe Amber::Server::ConnectionReaper do
  it "closes the socket of a connection past its deadline and leaves one with no deadline" do
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 200.milliseconds))
    reading_head = IO::Memory.new
    handling_request = IO::Memory.new
    reading_head_deadline = reaper.register(reading_head, reading_head)
    reaper.register(handling_request, handling_request).start_handling_request

    reaper.close_connections_past_deadline(Time.instant + 100.milliseconds)
    reading_head.closed?.should be_false

    reaper.close_connections_past_deadline(Time.instant + 300.milliseconds)
    wait_until("the reaper did not close the connection past its head deadline within 10 s") { reading_head.closed? }
    reading_head_deadline.expired?.should be_true
    handling_request.closed?.should be_false

    reaper.unregister(reading_head)
    reaper.unregister(handling_request)
    reaper.connection_count.should eq 0
  end

  it "under pressure closes only connections that have waited for their next request longer than keep_alive_under_pressure" do
    limit = Amber::Server::ConnectionLimit.new(10)
    timeouts = Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour, request_head: 1.hour, keep_alive_under_pressure: 200.milliseconds)
    reaper = Amber::Server::ConnectionReaper.new(timeouts, connection_limit: limit)
    idle = IO::Memory.new
    reading_head = IO::Memory.new
    reaper.register(idle, idle).await_next_request
    reaper.register(reading_head, reading_head)

    8.times { limit.take_slot }
    reaper.under_pressure?.should be_false
    reaper.close_connections_past_deadline(Time.instant + 300.milliseconds)
    idle.closed?.should be_false

    limit.take_slot
    reaper.under_pressure?.should be_true
    reaper.close_connections_past_deadline(Time.instant + 100.milliseconds)
    idle.closed?.should be_false
    reaper.close_connections_past_deadline(Time.instant + 300.milliseconds)
    wait_until("the reaper under pressure did not close the idle connection within 10 s") { idle.closed? }
    reading_head.closed?.should be_false
  end

  it "keeps the start of the wait for the next request across the response's last flush" do
    deadline = Amber::Server::ConnectionDeadline.new(IO::Memory.new, Amber::Server::ConnectionTimeouts.new(write: 1.hour), Time.instant)
    deadline.start_handling_request
    deadline.await_next_request
    sleep 50.milliseconds
    deadline.writing_response { }
    deadline.idle_longer_than?(20.milliseconds, Time.instant).should be_true
  end

  it "is never under pressure without a connection limit" do
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive_under_pressure: 1.millisecond))
    reaper.under_pressure?.should be_false
  end

  describe "#under_pressure?" do
    it "counts 90 percent of max_connections as pressure" do
      Amber::Server::ConnectionReaper::PRESSURE_PERCENT.should eq 90
    end

    context "at the boundary: 90 of 100 connections open, the fewest that count as pressure" do
      it "is under pressure" do
        limit = Amber::Server::ConnectionLimit.new(100)
        reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive_under_pressure: 1.second), connection_limit: limit)
        90.times { limit.take_slot.should be_true }
        limit.open_connection_count.should eq 90
        reaper.under_pressure?.should be_true
      end
    end

    context "just past the boundary: 89 of 100 connections open" do
      it "is not under pressure" do
        limit = Amber::Server::ConnectionLimit.new(100)
        reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive_under_pressure: 1.second), connection_limit: limit)
        89.times { limit.take_slot.should be_true }
        limit.open_connection_count.should eq 89
        reaper.under_pressure?.should be_false
      end
    end

    context "at the boundary: the largest limit, 2147483647" do
      it "answers without overflowing, and the scan goes on" do
        limit = Amber::Server::ConnectionLimit.new(2_147_483_647_u32)
        reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 1.hour, keep_alive_under_pressure: 1.second), connection_limit: limit)
        limit.take_slot.should be_true
        reaper.under_pressure?.should be_false
        io = IO::Memory.new
        reaper.register(io, io)
        reaper.close_connections_past_deadline(Time.instant + 2.hours)
        wait_until("the scan under the largest limit did not close the connection past its deadline within 10 s") { io.closed? }
      end
    end
  end

  # collar: none, a fixed default with no input range; the examples pin its value and when the first scan runs
  describe "#interval" do
    it "is 250 ms by default" do
      Amber::Server::ConnectionReaper::DEFAULT_INTERVAL.should eq 250.milliseconds
      Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 1.second)).interval.should eq Amber::Server::ConnectionReaper::DEFAULT_INTERVAL
    end

    it "is the default on every server Amber builds" do
      limited = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, Amber::Server::ConnectionLimit.new(2), every_timeout(1.second))
      (limited.reaper || fail "no reaper").interval.should eq Amber::Server::ConnectionReaper::DEFAULT_INTERVAL
      built = Amber::Server.instance.build_http_server(Amber::Configuration::ServerConfig.new)
      (built.reaper || fail "no reaper").interval.should eq Amber::Server::ConnectionReaper::DEFAULT_INTERVAL
    end

    # Margins: the reaper's fiber sleeps one interval before its first scan,
    # and a sleep never ends early, so a connection past its deadline is open
    # at every moment before DEFAULT_INTERVAL (checked every 10 ms until
    # then); it must be closed within DEFAULT_INTERVAL plus 2 s, for a loaded
    # runner.
    it "scans first one interval after start: an expired connection is open before it and closed after it" do
      reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 1.nanosecond))
      io = IO::Memory.new
      deadline = reaper.register(io, io)
      wait_until("the 1 ns head deadline did not pass within 10 s") { deadline.past_deadline?(Time.instant) }
      started = Time.instant
      reaper.start
      begin
        loop do
          closed = io.closed?
          # Read after closed?, so a close seen here happened before this instant.
          break unless Time.instant - started < Amber::Server::ConnectionReaper::DEFAULT_INTERVAL
          closed.should be_false
          sleep 10.milliseconds
        end
        wait_until("the reaper did not close the expired connection within DEFAULT_INTERVAL + 2 s", Amber::Server::ConnectionReaper::DEFAULT_INTERVAL + 2.seconds) { io.closed? }
        deadline.expired?.should be_true
      ensure
        reaper.stop
      end
    end
  end

  it "never closes a connection that has been handed off" do
    reaper = Amber::Server::ConnectionReaper.new(every_timeout(1.millisecond))
    io = IO::Memory.new
    deadline = reaper.register(io, io)
    deadline.hand_off
    reaper.close_connections_past_deadline(Time.instant + 1.hour)
    io.closed?.should be_false
    deadline.state.should eq Amber::Server::ConnectionDeadline::State::HandedOff
  end

  it "raises once expired where a body read, peek or skip would end the body early" do
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_body: 1.hour))
    io = IO::Memory.new
    deadline = reaper.register(io, io)
    deadline.start_handling_request
    body = Amber::Server::RequestBodyWithDeadline.new(IO::Memory.new("amount=10"), deadline)
    body.gets_to_end.should eq "amount=10"
    # Before expiry the end of the body is an ordinary end.
    body.read(Bytes.new(4)).should eq 0
    body.peek.try(&.empty?).should_not be_false

    deadline.expire
    # Each call on its own body: once one raises, that body stays failed and
    # raises the same error again (see request_body_with_deadline_spec.cr).
    expect_raises(HTTP::Server::ClientError, "Request body cut short at the connection's deadline") { body.read(Bytes.new(4)) }
    expect_raises(HTTP::Server::ClientError, "Request body cut short at the connection's deadline") { Amber::Server::RequestBodyWithDeadline.new(IO::Memory.new, deadline).peek }
    expect_raises(HTTP::Server::ClientError, "Request body not received before the connection's deadline") { Amber::Server::RequestBodyWithDeadline.new(IO::Memory.new, deadline).skip(1) }
    # A read into an empty buffer asks for nothing and still returns 0.
    Amber::Server::RequestBodyWithDeadline.new(IO::Memory.new, deadline).read(Bytes.empty).should eq 0
  end

  it "closes the connection when a body read starts after the body deadline, with no answer" do
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_body: 1.millisecond))
    io = IO::Memory.new
    deadline = reaper.register(io, io)
    deadline.start_handling_request
    sleep 5.milliseconds
    expect_raises(HTTP::Server::ClientError, "Request body not received within #{1.millisecond}") { deadline.reading_body { 0 } }
    deadline.expired?.should be_true
    # Closed before the read returns, with no other fiber run: the server
    # writes its answer right after this read, and that answer must not go out.
    io.closed?.should be_true
  end

  it "shuts a socket down without flushing it, in a fiber of its own" do
    listener = TCPServer.new("127.0.0.1", 0)
    client = TCPSocket.new("127.0.0.1", listener.local_address.port)
    accepted = listener.accept? || raise "no connection accepted"
    begin
      accepted.sync = false
      accepted << "buffered, never flushed"
      reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 1.millisecond))
      deadline = reaper.register(accepted, accepted)
      sleep 5.milliseconds
      reaper.close_connections_past_deadline
      deadline.expired?.should be_true

      client.read_timeout = 2.seconds
      client.gets_to_end.should eq ""
      accepted.closed?.should be_false
    ensure
      client.close
      accepted.close rescue IO::Error
      listener.close
    end
  end

  it "starts no response deadline for a write made while the body is read (100 Continue)" do
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_body: 1.hour, write: 100.milliseconds))
    io = IO::Memory.new
    deadline = reaper.register(io, io)
    deadline.start_handling_request
    deadline.reading_body { deadline.writing_response(25) { } }
    sleep 200.milliseconds
    deadline.writing_response(2) { deadline.past_deadline?(Time.instant).should be_false }
  end

  it "does not extend the response deadline for writes that add up to less than 64 KiB" do
    write_timeout = 10.seconds
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(write: write_timeout))
    io = IO::Memory.new
    deadline = reaper.register(io, io)
    deadline.start_handling_request
    # 6 KiB over at least 50 ms: each write is accepted, but far less than
    # 64 KiB, so the deadline stays the first write's plus the write timeout.
    6.times do |index|
      sleep 10.milliseconds unless index == 0
      deadline.writing_response(1024) { }
    end
    deadline.writing_response(0) do
      deadline.past_deadline?(Time.instant + write_timeout - 25.milliseconds).should be_true
    end
  end

  it "extends the response deadline by the write timeout each time the client accepts 64 KiB" do
    write_timeout = 10.seconds
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(write: write_timeout))
    io = IO::Memory.new
    deadline = reaper.register(io, io)
    deadline.start_handling_request
    first_write_at = Time.instant
    deadline.writing_response(1) { }
    sleep 50.milliseconds
    deadline.writing_response(64 * 1024) { }
    deadline.writing_response(0) do
      # Moved past the first write's deadline, to the write timeout after the
      # 64 KiB was accepted, and no further.
      deadline.past_deadline?(first_write_at + write_timeout + 25.milliseconds).should be_false
      deadline.past_deadline?(Time.instant + write_timeout + 1.millisecond).should be_true
    end
  end

  it "starts the head deadline of a later request at its first byte" do
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour, request_head: 200.milliseconds))
    io = IO::Memory.new
    deadline = reaper.register(io, io)
    deadline.start_handling_request
    deadline.await_next_request
    deadline.past_deadline?(Time.instant + 1.second).should be_false
    deadline.note_bytes_arrived
    deadline.state.should eq Amber::Server::ConnectionDeadline::State::ReadingHead
    deadline.past_deadline?(Time.instant + 1.second).should be_true
  end
end

# A deadline made at a known moment: the instants read just before and just
# after `ConnectionDeadline.new` bracket the `Time.instant` it read, so a
# timeout *T* puts the deadline no earlier than `before + T` and no later
# than `after + T`. `past_deadline?` is strict (the deadline before *now*),
# so it is false at `before + T` and true one nanosecond past `after + T`.
private def deadline_made_now(timeouts : Amber::Server::ConnectionTimeouts) : {Amber::Server::ConnectionDeadline, Time::Instant, Time::Instant}
  epoch = Time.instant
  before = Time.instant
  deadline = Amber::Server::ConnectionDeadline.new(IO::Memory.new, timeouts, epoch)
  {deadline, before, Time.instant}
end

# Runs the block and returns the instants read just before and just after it.
private def bracketed(&) : {Time::Instant, Time::Instant}
  before = Time.instant
  yield
  {before, Time.instant}
end

# Far past any deadline these specs set: a connection not past its deadline
# then has none.
private FAR_FUTURE = 1000.days

describe Amber::Server::ConnectionDeadline do
  describe "keep-alive idle deadline (server.keep_alive_timeout_seconds)" do
    context "at the boundary: a connection awaiting its next request when the keep-alive timeout runs out" do
      it "is not past its deadline at the timeout and is one nanosecond after it" do
        keep_alive = 10.seconds
        deadline, _, _ = deadline_made_now(Amber::Server::ConnectionTimeouts.new(keep_alive: keep_alive, request_head: 1.hour))
        deadline.start_handling_request
        before, after = bracketed { deadline.await_next_request }
        deadline.state.should eq Amber::Server::ConnectionDeadline::State::AwaitingNextRequest
        deadline.past_deadline?(before + keep_alive - 1.millisecond).should be_false
        deadline.past_deadline?(before + keep_alive).should be_false
        deadline.past_deadline?(after + keep_alive + 1.nanosecond).should be_true
      end
    end

    context "just past the boundary: keep-alive 0 with request head 0" do
      it "leaves the idle connection with no deadline" do
        timeouts = Amber::Server::ConnectionTimeouts.from_seconds(0, 0, request_body_seconds: 30, write_seconds: 30)
        timeouts.keep_alive.should be_nil
        deadline, _, _ = deadline_made_now(timeouts)
        deadline.start_handling_request
        deadline.await_next_request
        deadline.past_deadline?(Time.instant + FAR_FUTURE).should be_false
      end
    end

    context "just past the boundary: keep-alive 0 with a request head timeout" do
      it "falls back to the request head timeout for the idle wait, as ConnectionTimeouts documents" do
        request_head = 10.seconds
        deadline, _, _ = deadline_made_now(Amber::Server::ConnectionTimeouts.from_seconds(0, 10))
        deadline.start_handling_request
        before, after = bracketed { deadline.await_next_request }
        deadline.past_deadline?(before + request_head).should be_false
        deadline.past_deadline?(after + request_head + 1.nanosecond).should be_true
      end
    end
  end

  describe "request head deadline (server.request_head_timeout_seconds)" do
    context "at the boundary: a new connection's head when the head timeout runs out" do
      it "is not past its deadline at the timeout and is one nanosecond after it" do
        request_head = 10.seconds
        deadline, before, after = deadline_made_now(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour, request_head: request_head))
        deadline.state.should eq Amber::Server::ConnectionDeadline::State::ReadingHead
        deadline.past_deadline?(before + request_head - 1.millisecond).should be_false
        deadline.past_deadline?(before + request_head).should be_false
        deadline.past_deadline?(after + request_head + 1.nanosecond).should be_true
      end
    end

    context "at the boundary: a later request's head, from its first byte" do
      it "is not past its deadline at the timeout and is one nanosecond after it" do
        request_head = 10.seconds
        deadline, _, _ = deadline_made_now(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour, request_head: request_head))
        deadline.start_handling_request
        deadline.await_next_request
        before, after = bracketed { deadline.note_bytes_arrived }
        deadline.state.should eq Amber::Server::ConnectionDeadline::State::ReadingHead
        deadline.past_deadline?(before + request_head).should be_false
        deadline.past_deadline?(after + request_head + 1.nanosecond).should be_true
      end
    end

    context "just past the boundary: request head 0 with every other timeout set" do
      it "sets no deadline on a later request's head" do
        timeouts = Amber::Server::ConnectionTimeouts.from_seconds(60, 0, request_body_seconds: 30, write_seconds: 30)
        timeouts.request_head.should be_nil
        deadline, _, _ = deadline_made_now(timeouts)
        deadline.start_handling_request
        deadline.await_next_request
        deadline.note_bytes_arrived
        deadline.state.should eq Amber::Server::ConnectionDeadline::State::ReadingHead
        deadline.past_deadline?(Time.instant + FAR_FUTURE).should be_false
      end
    end
  end

  describe "request body deadline (server.request_body_timeout_seconds)" do
    context "at the boundary: a body read when the body timeout runs out" do
      it "is not past its deadline at the timeout and is one nanosecond after it" do
        request_body = 10.seconds
        deadline, _, _ = deadline_made_now(Amber::Server::ConnectionTimeouts.new(request_body: request_body))
        before, after = bracketed { deadline.start_handling_request }
        deadline.reading_body do
          deadline.state.should eq Amber::Server::ConnectionDeadline::State::ReadingBody
          deadline.past_deadline?(before + request_body - 1.millisecond).should be_false
          deadline.past_deadline?(before + request_body).should be_false
          deadline.past_deadline?(after + request_body + 1.nanosecond).should be_true
        end
      end
    end

    context "just past the boundary: request body 0 with every other timeout set" do
      it "sets no deadline on a body read" do
        timeouts = Amber::Server::ConnectionTimeouts.from_seconds(60, 10, request_body_seconds: 0, write_seconds: 30)
        timeouts.request_body.should be_nil
        deadline, _, _ = deadline_made_now(timeouts)
        deadline.start_handling_request
        deadline.reading_body do
          deadline.state.should eq Amber::Server::ConnectionDeadline::State::ReadingBody
          deadline.past_deadline?(Time.instant + FAR_FUTURE).should be_false
        end
      end
    end
  end

  describe "response write deadline (server.write_timeout_seconds) and PROGRESS_BYTES" do
    it "is 64 KiB" do
      Amber::Server::ConnectionDeadline::PROGRESS_BYTES.should eq 65_536
    end

    context "at the boundary: the client has accepted one byte less than PROGRESS_BYTES" do
      it "leaves the deadline at the first write's" do
        write = 10.seconds
        deadline, _, _ = deadline_made_now(Amber::Server::ConnectionTimeouts.new(write: write))
        deadline.start_handling_request
        _, first_write_after = bracketed { deadline.writing_response(1) { } }
        sleep 50.milliseconds
        deadline.writing_response(65_534) { }
        deadline.writing_response(0) do
          deadline.past_deadline?(first_write_after + write + 1.nanosecond).should be_true
        end
      end
    end

    context "just past the boundary: the client has accepted exactly PROGRESS_BYTES" do
      it "extends the deadline once, to the write timeout after the last write" do
        write = 10.seconds
        deadline, _, _ = deadline_made_now(Amber::Server::ConnectionTimeouts.new(write: write))
        deadline.start_handling_request
        _, first_write_after = bracketed { deadline.writing_response(1) { } }
        sleep 50.milliseconds
        deadline.writing_response(65_534) { }
        before, after = bracketed { deadline.writing_response(1) { } }
        deadline.writing_response(0) do
          # Moved from the first write's deadline (at most first_write_after + write)
          # to the write timeout after the 65,536th byte, and no further.
          deadline.past_deadline?(first_write_after + write + 25.milliseconds).should be_false
          deadline.past_deadline?(before + write).should be_false
          deadline.past_deadline?(after + write + 1.nanosecond).should be_true
        end
      end
    end

    context "at the boundary: one byte less than PROGRESS_BYTES more after an extension" do
      it "counts afresh from the extension: 65,535 more bytes leave the extended deadline, and the next byte extends it again" do
        write = 10.seconds
        deadline, _, _ = deadline_made_now(Amber::Server::ConnectionTimeouts.new(write: write))
        deadline.start_handling_request
        deadline.writing_response(1) { }
        _, extended_after = bracketed { deadline.writing_response(65_535) { } }
        sleep 50.milliseconds
        deadline.writing_response(65_535) { }
        deadline.writing_response(0) do
          deadline.past_deadline?(extended_after + write + 1.nanosecond).should be_true
        end
        before, after = bracketed { deadline.writing_response(1) { } }
        deadline.writing_response(0) do
          deadline.past_deadline?(extended_after + write + 25.milliseconds).should be_false
          deadline.past_deadline?(before + write).should be_false
          deadline.past_deadline?(after + write + 1.nanosecond).should be_true
        end
      end
    end

    context "just past the boundary: write 0 with every other timeout set" do
      it "sets no deadline on a response write" do
        timeouts = Amber::Server::ConnectionTimeouts.from_seconds(60, 10, request_body_seconds: 30, write_seconds: 0)
        timeouts.write.should be_nil
        deadline, _, _ = deadline_made_now(timeouts)
        deadline.start_handling_request
        deadline.writing_response(65_536) { }
        deadline.writing_response(0) do
          deadline.state.should eq Amber::Server::ConnectionDeadline::State::WritingResponse
          deadline.past_deadline?(Time.instant + FAR_FUTURE).should be_false
        end
      end
    end
  end

  context "at the boundary: every timeout at the largest setting, Int32::MAX seconds" do
    it "sets each deadline that far ahead, past no instant before it" do
      largest = Int32::MAX
      timeouts = Amber::Server::ConnectionTimeouts.from_seconds(largest, largest, request_body_seconds: largest, write_seconds: largest)
      span = largest.seconds
      deadline, before, _ = deadline_made_now(timeouts)
      # Nanoseconds this far out round to a few hundred: margins of a second.
      deadline.past_deadline?(before + span - 1.second).should be_false
      deadline.past_deadline?(Time.instant + span + 1.second).should be_true
      deadline.start_handling_request
      deadline.reading_body { deadline.past_deadline?(before + span - 1.second).should be_false }
      deadline.writing_response(1) { deadline.past_deadline?(before + span - 1.second).should be_false }
      deadline.await_next_request
      deadline.past_deadline?(before + span - 1.second).should be_false
      deadline.past_deadline?(Time.instant + span + 1.second).should be_true
    end
  end
end

describe Amber::Server::RequestProcessorWithDeadlines do
  # Crystal 1.20 and 1.21 call `process(io, io)`; Crystal 1.22 calls `process(io)`.
  {% for arity in [1, 2] %}
    it "moves the connection's deadline through each request when called with {{arity}} IO argument(s)" do
      reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour, request_head: 1.hour))
      processor = Amber::Server::RequestProcessorWithDeadlines.new(answering_ok, reaper)
      listener = TCPServer.new("127.0.0.1", 0)
      client = TCPSocket.new("127.0.0.1", listener.local_address.port)
      accepted = listener.accept? || raise "no connection accepted"
      deadline = reaper.register(accepted, accepted)
      done = Channel(Nil).new(1)
      spawn do
        {% if arity == 1 %}
          processor.process(accepted)
        {% else %}
          processor.process(accepted, accepted)
        {% end %}
      ensure
        done.send(nil)
      end
      begin
        client.read_timeout = 5.seconds
        keep_alive_request(client).body.should eq "ok"
        deadline.state.should eq Amber::Server::ConnectionDeadline::State::AwaitingNextRequest
        reaper.connection_count.should eq 1
      ensure
        client.close
        done.receive
        accepted.close
        listener.close
      end
    end
  {% end %}
end

describe Amber::Server::RequestProcessorWithDeadlines do
  it "unregisters a connection it registered itself when the connection ends" do
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 1.hour))
    processor = Amber::Server::RequestProcessorWithDeadlines.new(answering_ok, reaper)
    listener = TCPServer.new("127.0.0.1", 0)
    client = TCPSocket.new("127.0.0.1", listener.local_address.port)
    accepted = listener.accept? || raise "no connection accepted"
    done = Channel(Nil).new(1)
    spawn do
      processor.process(accepted)
    ensure
      done.send(nil)
    end
    begin
      client.read_timeout = 5.seconds
      keep_alive_request(client).body.should eq "ok"
      reaper.connection_count.should eq 1
      client.close
      done.receive
      reaper.connection_count.should eq 0
    ensure
      accepted.close
      listener.close
    end
  end

  it "ends a pipelining connection the reaper shut down mid-write without raising, and logs it once" do
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 5.seconds, write: 300.milliseconds), 50.milliseconds)
    processor = Amber::Server::RequestProcessorWithDeadlines.new(AnsweringFourKib.new, reaper)
    listener = TCPServer.new("127.0.0.1", 0)
    client = TCPSocket.new("127.0.0.1", listener.local_address.port)
    accepted = listener.accept? || raise "no connection accepted"
    accepted.sync = false # as HTTP::Server#handle_client sets it
    reaper.register(accepted, accepted)
    reaper.start
    outcome = Channel(Exception?).new(1)
    begin
      Log.capture("amber.server", :debug) do |logs|
        spawn do
          processor.process(accepted)
          outcome.send(nil)
        rescue error
          outcome.send(error)
        end
        # Thousands of requests in one write, and no response is ever read.
        spawn do
          request = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
          20_000.times { client << request }
          client.flush
        rescue IO::Error
        end
        select
        when error = outcome.receive
          error.should be_nil
        when timeout(10.seconds)
          fail "the connection was not ended at its write deadline"
        end
        logs.check(:debug, /past its deadline/)
        expect_raises(Spec::AssertionFailed, "expected Debug matching /past its deadline/") { logs.check(:debug, /past its deadline/) }
      end
    ensure
      reaper.stop
      client.close
      accepted.close rescue IO::Error
      listener.close
    end
  end

  it "logs a connection the reaper shuts down once, at debug, and ends it without raising" do
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 5.seconds, request_body: 300.milliseconds), 50.milliseconds)
    processor = Amber::Server::RequestProcessorWithDeadlines.new(ReadingWholeBody.new, reaper)
    listener = TCPServer.new("127.0.0.1", 0)
    client = TCPSocket.new("127.0.0.1", listener.local_address.port)
    accepted = listener.accept? || raise "no connection accepted"
    reaper.register(accepted, accepted)
    reaper.start
    outcome = Channel(Exception?).new(1)
    begin
      Log.capture("amber.server", :debug) do |logs|
        spawn do
          processor.process(accepted)
          outcome.send(nil)
        rescue error
          outcome.send(error)
        end
        # A body that never finishes arriving.
        client << "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 40\r\n\r\nx"
        client.flush
        select
        when error = outcome.receive
          error.should be_nil
        when timeout(5.seconds)
          fail "the connection was not ended at its body deadline"
        end
        logs.check(:debug, /past its deadline/)
        expect_raises(Spec::AssertionFailed, "expected Debug matching /past its deadline/") { logs.check(:debug, /past its deadline/) }
      end
    ensure
      reaper.stop
      client.close
      accepted.close rescue IO::Error
      listener.close
    end
  end
end

describe Amber::Server do
  describe "#build_http_server" do
    it "builds a DualProtocolServer that closes idle keep-alive connections after 150 s with the framework defaults" do
      server = Amber::Server.instance.build_http_server(Amber::Configuration::ServerConfig.new)
      server.class.should eq Amber::HTTP2::DualProtocolServer
      server.connection_limit.should be_nil
      server.timeouts.should eq Amber::Server::ConnectionTimeouts.new(keep_alive: 150.seconds)
      server.reaper.should_not be_nil
    end

    it "limits connections to server.max_connections and applies the timeouts" do
      server_settings = Amber::Configuration::ServerConfig.new
      server_settings.max_connections = 3_000
      server_settings.keep_alive_timeout_seconds = 60
      server_settings.request_head_timeout_seconds = 10
      server_settings.request_body_timeout_seconds = 30
      server_settings.write_timeout_seconds = 30
      server = Amber::Server.instance.build_http_server(server_settings)
      connection_limit = server.connection_limit || fail "build_http_server left the server without a connection limit"
      connection_limit.max_connections.should eq 3_000
      server.timeouts.keep_alive.should eq 60.seconds
      server.timeouts.request_head.should eq 10.seconds
      server.timeouts.request_body.should eq 30.seconds
      server.timeouts.write.should eq 30.seconds
      server.reaper.should_not be_nil
    end

    it "applies the keep-alive timeout under pressure" do
      server_settings = Amber::Configuration::ServerConfig.new
      server_settings.max_connections = 2_000
      server_settings.keep_alive_timeout_under_pressure_seconds = 5
      server = Amber::Server.instance.build_http_server(server_settings)
      server.timeouts.keep_alive_under_pressure.should eq 5.seconds
      server.reaper.should_not be_nil
    end

    it "applies timeouts with no connection limit" do
      server_settings = Amber::Configuration::ServerConfig.new
      server_settings.keep_alive_timeout_seconds = 60
      server = Amber::Server.instance.build_http_server(server_settings)
      server.connection_limit.should be_nil
      server.timeouts.keep_alive.should eq 60.seconds
      server.timeouts.request_head.should be_nil
    end

    it "applies a request body deadline alone" do
      server_settings = Amber::Configuration::ServerConfig.new
      server_settings.keep_alive_timeout_seconds = 0
      server_settings.request_body_timeout_seconds = 30
      server = Amber::Server.instance.build_http_server(server_settings)
      server.timeouts.request_body.should eq 30.seconds
      server.timeouts.keep_alive.should be_nil
    end

    context "at the boundary: server.max_connections 1, the smallest limit" do
      it "builds the server with a connection limit and hands it the request slot pool" do
        server_settings = Amber::Configuration::ServerConfig.new
        server_settings.max_connections = 1
        if request_loop_available?
          server_settings.request_slots.enabled = true
          server = Amber::Server.instance.build_http_server(server_settings)
          pool = server.request_slot_pool.should_not be_nil
          pool.stop_trimming
          server.connection_limit.should_not be_nil
          # `-Damber_slot_guards` caps a pool at RequestSlotPool::GUARDED_MAX_COUNT.
          {% if flag?(:amber_slot_guards) %}
            pool.count.should eq Amber::Server::RequestSlotPool::GUARDED_MAX_COUNT
          {% else %}
            pool.count.should eq 1_025
          {% end %}
        else
          server = Amber::Server.instance.build_http_server(server_settings)
          server.request_slot_pool.should be_nil
          server.connection_limit.should_not be_nil
          server_settings.request_slots.enabled = true
          expect_raises(Amber::Exceptions::ConfigurationError, "server.request_slots.enabled needs Crystal 1.22") do
            Amber::Server.instance.build_http_server(server_settings)
          end
        end
      end
    end

    context "just past the boundary: server.max_connections 0 and every timeout 0" do
      it "builds a DualProtocolServer with no limit, no reaper and the plain HTTP/1.1 loop, still with the request slot pool" do
        server_settings = Amber::Configuration::ServerConfig.new
        server_settings.max_connections = 0
        server_settings.keep_alive_timeout_seconds = 0
        if request_loop_available?
          server_settings.request_slots.enabled = true
          server = Amber::Server.instance.build_http_server(server_settings)
          pool = server.request_slot_pool.should_not be_nil
          pool.stop_trimming
          server.connection_limit.should be_nil
          server.reaper.should be_nil
          server.@processor.is_a?(Amber::Server::RequestProcessorWithDeadlines).should be_false
          # `-Damber_slot_guards` caps a pool at RequestSlotPool::GUARDED_MAX_COUNT.
          {% if flag?(:amber_slot_guards) %}
            pool.count.should eq Amber::Server::RequestSlotPool::GUARDED_MAX_COUNT
          {% else %}
            pool.count.should eq 2_048
          {% end %}
        else
          server = Amber::Server.instance.build_http_server(server_settings)
          server.request_slot_pool.should be_nil
          server.connection_limit.should be_nil
          server.reaper.should be_nil
          server.@processor.is_a?(Amber::Server::RequestProcessorWithDeadlines).should be_false
          server_settings.request_slots.enabled = true
          expect_raises(Amber::Exceptions::ConfigurationError, "server.request_slots.enabled needs Crystal 1.22") do
            Amber::Server.instance.build_http_server(server_settings)
          end
        end
      end
    end
  end

  describe "#start" do
    it "checks the connection settings again, so a value changed after loading stops it" do
      server_settings = Amber.settings.server
      original_max_connections = server_settings.max_connections
      server_settings.max_connections = 2_147_483_648_u32
      outcome = Channel(Exception?).new(1)
      begin
        spawn do
          Amber::Server.instance.start
          outcome.send(nil)
        rescue error
          outcome.send(error)
        end
        select
        when error = outcome.receive
          configuration_error = error.should be_a Amber::Exceptions::ConfigurationError
          configuration_error.message.should eq "server.max_connections must be between 0 (no limit) and 2147483647, got 2147483648"
        when timeout(5.seconds)
          fail "start did not check server.max_connections"
        end
      ensure
        server_settings.max_connections = original_max_connections
      end
    end
  end

  describe "#effective_max_connections" do
    it "is 0 when there is no limit" do
      Amber::Server.instance.effective_max_connections(0).should eq 0
      Amber::Server.instance.effective_max_connections(0).should be_a UInt32
    end
  end

  describe ".connections_fitting" do
    it "keeps the limit when the open file limit has room for it" do
      Amber::Server.connections_fitting(3_000, 524_288_i64).should eq 3_000
      Amber::Server.connections_fitting(3_000, 3_256_i64).should eq 3_000
      Amber::Server.connections_fitting(3_000, -1_i64).should eq 3_000
    end

    it "lowers the limit to fit an open file limit the hard limit kept low" do
      Amber::Server.connections_fitting(3_000, 1_024_i64).should eq 768
      Amber::Server.connections_fitting(3_000, 256_i64).should eq 192
      Amber::Server.connections_fitting(3_000, 100_i64).should eq 75
    end

    context "at the boundary: the largest limit, 2147483647" do
      it "keeps it with no open file limit and lowers it to fit the largest one" do
        Amber::Server.connections_fitting(2_147_483_647_u32, -1_i64).should eq 2_147_483_647_u32
        Amber::Server.connections_fitting(2_147_483_647_u32, Int64::MAX).should eq 2_147_483_647_u32
        Amber::Server.connections_fitting(2_147_483_647_u32, 2_147_483_647_i64).should eq 2_147_483_391_u32
      end
    end

    context "at the boundary: the smallest limit, 1, in the smallest open file limit, 1" do
      it "keeps the one connection" do
        Amber::Server.connections_fitting(1, 1_i64).should eq 1_u32
      end
    end

    context "at the boundary: room for all 3,000 connections and the 256 other files" do
      it "keeps the limit" do
        Amber::Server.connections_fitting(3_000, 3_256_i64).should eq 3_000_u32
      end
    end

    context "just past the boundary: one open file less" do
      it "lowers the limit by one" do
        fitting = Amber::Server.connections_fitting(3_000, 3_255_i64)
        fitting.should_not eq 3_000_u32
        fitting.should eq 2_999_u32
      end
    end

    it "returns a UInt32" do
      Amber::Server.connections_fitting(3_000, 1_024_i64).should be_a UInt32
    end
  end

  describe ".describe_connection_settings" do
    it "names the limit and the listen backlog" do
      line = Amber::Server.describe_connection_settings(3_000, 4_096, Amber::Server::ConnectionTimeouts.new(request_head: 1.second))
      line.should start_with "Connections: limit 3000, listen backlog 4096, "
    end

    context "at the boundary: 0, no limit" do
      it "says none" do
        line = Amber::Server.describe_connection_settings(0, 4_096, Amber::Server::ConnectionTimeouts.new(request_head: 1.second))
        line.should start_with "Connections: limit none, "
      end
    end

    context "just past the boundary: 1, the smallest limit" do
      it "names the limit, not none" do
        line = Amber::Server.describe_connection_settings(1, 4_096, Amber::Server::ConnectionTimeouts.new(request_head: 1.second))
        line.should_not start_with "Connections: limit none"
        line.should start_with "Connections: limit 1, "
      end
    end

    context "at the boundary: 2147483647, the largest limit" do
      it "names the limit" do
        line = Amber::Server.describe_connection_settings(2_147_483_647_u32, 4_096, Amber::Server::ConnectionTimeouts.new(request_head: 1.second))
        line.should start_with "Connections: limit 2147483647, "
      end
    end
  end

  describe ".fit_connections_to" do
    it "keeps a limit the open file limit has plenty of room for, and logs nothing" do
      logs = Log.capture("amber.server") do
        Amber::Server.fit_connections_to(3_000, 524_288_i64).should eq 3_000
      end
      logs.empty
    end

    context "at the boundary: an open file limit with room for every connection and the 256 other files" do
      it "keeps the limit and logs nothing" do
        logs = Log.capture("amber.server") do
          Amber::Server.fit_connections_to(3_000, 3_256_i64).should eq 3_000
        end
        logs.empty
      end
    end

    context "just past the boundary: one open file less" do
      it "lowers the limit by one and logs the lowering once" do
        fitted = 0_u32
        logs = Log.capture("amber.server") do
          fitted = Amber::Server.fit_connections_to(3_000, 3_255_i64)
        end
        fitted.should_not eq 3_000
        fitted.should eq 2_999
        logs.check(:warn, "server.max_connections lowered from 3000 to 2999 to fit the open file limit of 3255; raise LimitNOFILE to allow more")
        logs.empty
      end
    end
  end
end

# An app handler that notes whether it was called.
private class NotingCall
  include HTTP::Handler

  getter? called = false

  def call(context : HTTP::Server::Context) : Nil
    @called = true
    context.response.print "ok"
  end
end

# A WebSocket upgrade request whose body stdlib built with *content_length*
# bytes, wrapped as `RequestLoop` hands it to the app.
private def web_socket_upgrade_request(content_length : Int32) : HTTP::Request
  request = HTTP::Request.new("GET", "/socket", HTTP::Headers{
    "Upgrade"        => "websocket",
    "Connection"     => "Upgrade",
    "Content-Length" => content_length.to_s,
  })
  body = HTTP::FixedLengthContent.new(IO::Memory.new("x" * content_length), content_length.to_u64)
  request.body = Amber::Server::RetirableRequestBody.new(body)
  request
end

# Runs *request* through `ApplyConnectionDeadlines#call` around *app* and
# returns the response.
private def call_with_deadlines(app : HTTP::Handler, request : HTTP::Request) : HTTP::Server::Response
  reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 1.hour))
  io = IO::Memory.new
  deadline = reaper.register(io, io)
  processor = Amber::Server::RequestProcessorWithDeadlines.new(app, reaper)
  response = HTTP::Server::Response.new(IO::Memory.new)
  Amber::Server::RequestProcessorWithDeadlines::ApplyConnectionDeadlines.new(app, deadline, processor, Amber::Server::PeerPresence.new(io))
    .call(HTTP::Server::Context.new(request, response))
  response
end

describe Amber::Server::RequestProcessorWithDeadlines::ApplyConnectionDeadlines do
  describe "#call" do
    it "refuses a WebSocket upgrade whose body RequestLoop wrapped, judging the body stdlib built" do
      app = NotingCall.new
      response = call_with_deadlines(app, web_socket_upgrade_request(5))
      response.status.should eq HTTP::Status::BAD_REQUEST
      app.called?.should be_false
    end

    it "hands a request with no body to the app" do
      app = NotingCall.new
      call_with_deadlines(app, HTTP::Request.new("GET", "/")).status.should eq HTTP::Status::OK
      app.called?.should be_true
    end

    context "at the boundary: an upgrade request whose wrapped body declares 0 bytes" do
      it "hands it to the app" do
        app = NotingCall.new
        response = call_with_deadlines(app, web_socket_upgrade_request(0))
        app.called?.should be_true
        response.status.should eq HTTP::Status::OK
      end
    end

    context "just past the boundary: an upgrade request whose wrapped body declares 1 byte" do
      it "answers 400 and never calls the app" do
        app = NotingCall.new
        response = call_with_deadlines(app, web_socket_upgrade_request(1))
        app.called?.should be_false
        response.status.should eq HTTP::Status::BAD_REQUEST
      end
    end
  end
end

# Whether this Crystal serves HTTP/1.1 through Amber's own loop, which
# takes response buffers from the request slot pool (Crystal 1.22 and later).
private def request_loop_available? : Bool
  {{ compare_versions(Crystal::VERSION, "1.22.0") >= 0 }}
end

# Serves one GET through *processor* over in-memory IOs and returns what
# it wrote.
private def serve_one_request(processor : Amber::Server::RequestProcessorWithDeadlines) : String
  input = IO::Memory.new("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
  output = IO::Memory.new
  processor.process(input, output)
  output.to_s
end

describe Amber::Server::RequestProcessorWithDeadlines do
  describe "#process" do
    it "serves each request through Amber's loop under the connection's deadlines" do
      reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 1.hour))
      processor = Amber::Server::RequestProcessorWithDeadlines.new(answering_ok, reaper)
      output = IO::Memory.new
      processor.process(IO::Memory.new("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"), output)
      output.to_s.should end_with("ok")
      reaper.connection_count.should eq 0
    end

    context "at the boundary: the request slot pool's last free slot" do
      it "answers from that slot with no slot miss, and the slot comes back" do
        pending!("Amber's request loop needs Crystal 1.22") unless request_loop_available?
        pool = Amber::Server::RequestSlotPool.new(1, 4096)
        reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 1.hour))
        processor = Amber::Server::RequestProcessorWithDeadlines.new(answering_ok, reaper, pool, pool.buffer_bytesize)
        serve_one_request(processor).should end_with("ok")
        pool.slot_miss_count.should eq 0
        pool.list_of_slots.first.generation.should eq 1_u64
        pool.all_slots_free?.should be_true
      end
    end

    context "just past the boundary: no free slot in the pool" do
      it "answers from a heap lease and counts a slot miss" do
        pending!("Amber's request loop needs Crystal 1.22") unless request_loop_available?
        pool = Amber::Server::RequestSlotPool.new(1, 4096)
        held_slot = pool.try_take.should_not be_nil
        reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_head: 1.hour))
        processor = Amber::Server::RequestProcessorWithDeadlines.new(answering_ok, reaper, pool, pool.buffer_bytesize)
        serve_one_request(processor).should end_with("ok")
        pool.slot_miss_count.should_not eq 0
        held_slot.generation.should eq 0_u64
      end
    end
  end
end

describe Amber::Server::HTTPServerWithConnectionLimits do
  describe ".new" do
    it "hands the request slot pool to the processor that holds the deadlines" do
      pool = Amber::Server::RequestSlotPool.new(1, 4096)
      server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, nil,
        Amber::Server::ConnectionTimeouts.new(request_head: 1.second), request_slot_pool: pool)
      server.request_slot_pool.should be(pool)
      processor = server.@processor.as(Amber::Server::RequestProcessorWithDeadlines)
      processor.@request_slot_pool.should be(pool)
    end

    context "at the boundary: a single timeout set" do
      it "builds a reaper and the processor with deadlines" do
        server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, nil,
          Amber::Server::ConnectionTimeouts.new(request_body: 1.second))
        server.reaper.should_not be_nil
        server.@processor.should be_a(Amber::Server::RequestProcessorWithDeadlines)
      end
    end

    context "just past the boundary: no timeout set" do
      it "builds no reaper and keeps the plain HTTP/1.1 loop" do
        server = Amber::Server::HTTPServerWithConnectionLimits.new(answering_ok, http2_settings, Amber::Server::ConnectionLimit.new(1),
          Amber::Server::ConnectionTimeouts.new)
        server.reaper.should be_nil
        server.@processor.is_a?(Amber::Server::RequestProcessorWithDeadlines).should be_false
      end
    end
  end
end

describe Amber::Server::ConnectionLimit do
  it "counts a slot held by a listener waiting to accept as no open connection" do
    limit = Amber::Server::ConnectionLimit.new(3)
    limit.take_slot
    limit.take_slot
    limit.hold_slot_while_waiting_to_accept do
      limit.open_connection_count.should eq 1
      limit.waiting_listener_count.should eq 1
    end
    limit.open_connection_count.should eq 2
    limit.waiting_listener_count.should eq 0
  end

  describe "#take_slot" do
    it "takes a free slot, which then counts as an open connection" do
      limit = Amber::Server::ConnectionLimit.new(2)
      limit.take_slot.should be_true
      limit.open_connection_count.should eq 1
      limit.waiting_take_slot_count.should eq 0_u32
    end

    context "at the boundary: the last free slot" do
      it "takes it at once" do
        limit = Amber::Server::ConnectionLimit.new(1)
        limit.take_slot.should be_true
        limit.open_connection_count.should eq 1
      end
    end

    context "at the boundary: a slot is free just before stop" do
      it "returns true and keeps the slot it took when stop comes right after" do
        limit = Amber::Server::ConnectionLimit.new(2)
        limit.take_slot.should be_true
        limit.stop
        limit.open_connection_count.should eq 1
        limit.give_back_slot
        limit.open_connection_count.should eq 0
      end
    end

    context "just past the boundary: every slot taken, then the limit stopped" do
      it "returns false without a slot" do
        limit = Amber::Server::ConnectionLimit.new(1)
        limit.take_slot
        limit.stop
        limit.take_slot.should be_false
        limit.open_connection_count.should eq 1
      end
    end

    context "just past the boundary: the limit stopped while a slot is free" do
      it "returns false without a slot when every slot is free" do
        limit = Amber::Server::ConnectionLimit.new(2)
        limit.stop
        limit.take_slot.should be_false
        limit.open_connection_count.should eq 0
        limit.waiting_take_slot_count.should eq 0_u32
      end

      it "returns false without a slot when one slot of two is taken" do
        limit = Amber::Server::ConnectionLimit.new(2)
        limit.take_slot.should be_true
        limit.stop
        limit.take_slot.should be_false
        limit.open_connection_count.should eq 1
      end

      it "keeps returning false on every later call" do
        limit = Amber::Server::ConnectionLimit.new(3)
        limit.stop
        3.times { limit.take_slot.should be_false }
        limit.open_connection_count.should eq 0
        limit.given_back_slot_count.should eq 0_u64
      end
    end
  end

  describe "#given_back_slot_count" do
    it "counts each slot given back, and keeps the count when a slot is taken again" do
      limit = Amber::Server::ConnectionLimit.new(2)
      limit.take_slot
      limit.give_back_slot
      limit.given_back_slot_count.should eq 1_u64
      limit.take_slot
      limit.given_back_slot_count.should eq 1_u64
      limit.open_connection_count.should eq 1
    end

    context "at the boundary: a new limit" do
      it "reads 0" do
        Amber::Server::ConnectionLimit.new(1).given_back_slot_count.should eq 0_u64
      end
    end

    context "just past the boundary: a take_slot refused because every slot is taken and the limit is stopped" do
      it "gives nothing back, so the count stays 0" do
        limit = Amber::Server::ConnectionLimit.new(1)
        limit.take_slot
        limit.stop
        limit.take_slot.should be_false
        limit.given_back_slot_count.should eq 0_u64
      end
    end
  end

  describe "#waiting_take_slot_count" do
    it "counts a caller waiting inside take_slot, and drops it once take_slot returns" do
      limit = Amber::Server::ConnectionLimit.new(1)
      limit.take_slot
      taken = Channel(Bool).new(1)
      spawn { taken.send(limit.take_slot) }
      wait_until("the fiber never waited inside take_slot within 2 s", 2.seconds) { limit.waiting_take_slot_count == 1_u32 }
      limit.give_back_slot
      select
      when result = taken.receive
        result.should be_true
      when timeout(2.seconds)
        fail "take_slot did not take the slot given back within 2 s"
      end
      limit.waiting_take_slot_count.should eq 0_u32
    end

    context "at the boundary: no caller" do
      it "reads 0" do
        Amber::Server::ConnectionLimit.new(1).waiting_take_slot_count.should eq 0_u32
      end
    end

    context "just past the boundary: a take_slot refused because every slot is taken and the limit is stopped" do
      it "reads 0 once it returns false" do
        limit = Amber::Server::ConnectionLimit.new(1)
        limit.take_slot
        limit.stop
        limit.take_slot.should be_false
        limit.waiting_take_slot_count.should eq 0_u32
      end
    end
  end

  it "is not under pressure because of the slots idle listeners hold" do
    limit = Amber::Server::ConnectionLimit.new(10)
    reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive_under_pressure: 1.second), connection_limit: limit)
    10.times { limit.take_slot }
    limit.hold_slot_while_waiting_to_accept do
      limit.hold_slot_while_waiting_to_accept do
        reaper.under_pressure?.should be_false
      end
    end
    reaper.under_pressure?.should be_true
  end
end

describe Amber::Server::ListenerWithConnectionLimit do
  describe "#accept?" do
    it "counts an accepted connection once its slot stops counting as a waiting listener's, and keeps the count after the slot is given back" do
      limit = Amber::Server::ConnectionLimit.new(2)
      tcp_server = TCPServer.new("127.0.0.1", 0)
      listener = Amber::Server::ListenerWithConnectionLimit.new(tcp_server, limit)
      accepted = Channel(IO?).new(1)
      client = nil
      begin
        limit.accepted_connection_count.should eq 0_u64
        spawn { accepted.send(listener.accept?) }
        # Waiting to accept: the slot is the listener's, no connection yet.
        wait_until("the listener did not start waiting to accept within 10 s") { limit.waiting_listener_count == 1 }
        limit.accepted_connection_count.should eq 0_u64
        limit.open_connection_count.should eq 0

        client = TCPSocket.new("127.0.0.1", tcp_server.local_address.port)
        connection = select
        when io = accepted.receive
          io || fail "the listener returned no connection"
        when timeout(10.seconds)
          fail "the listener did not accept the client within 10 s"
        end
        limit.accepted_connection_count.should eq 1_u64
        limit.open_connection_count.should eq 1
        limit.waiting_listener_count.should eq 0

        connection.close
        limit.give_back_slot
        limit.accepted_connection_count.should eq 1_u64
        limit.open_connection_count.should eq 0
      ensure
        client.try &.close
        tcp_server.close
      end
    end

    context "at the boundary: a listener waiting to accept, closed before any client" do
      it "counts nothing while it waits, and gives its slot back when it returns nil" do
        limit = Amber::Server::ConnectionLimit.new(1)
        listener = Amber::Server::ListenerWithConnectionLimit.new(TCPServer.new("127.0.0.1", 0), limit)
        accepted = Channel(IO?).new(1)
        spawn { accepted.send(listener.accept?) }
        wait_until("the listener did not start waiting to accept within 10 s") { limit.waiting_listener_count == 1 }
        limit.accepted_connection_count.should eq 0_u64
        limit.open_connection_count.should eq 0

        listener.close
        select
        when io = accepted.receive
          io.should be_nil
        when timeout(10.seconds)
          fail "accept? did not return within 10 s of the listener closing"
        end
        limit.accepted_connection_count.should eq 0_u64
        limit.waiting_listener_count.should eq 0
        limit.open_connection_count.should eq 0 # the slot came back
      end
    end

    context "at the boundary: a slot is free and the limit not yet stopped" do
      it "accepts the waiting client through the wrapped listener and holds its slot" do
        limit = Amber::Server::ConnectionLimit.new(2)
        tcp_server = TCPServer.new("127.0.0.1", 0)
        wrapped = ListenerThatCountsAccepts.new(tcp_server)
        listener = Amber::Server::ListenerWithConnectionLimit.new(wrapped, limit)
        client = TCPSocket.new("127.0.0.1", tcp_server.local_address.port)
        connection = nil
        begin
          connection = listener.accept? || fail "the listener returned no connection"
          wrapped.accepted_count.get.should eq 1
          limit.accepted_connection_count.should eq 1_u64
          limit.open_connection_count.should eq 1
          limit.given_back_slot_count.should eq 0_u64
        ensure
          connection.try &.close
          client.close
          tcp_server.close
        end
      end
    end

    context "just past the boundary: the limit stopped while a slot is free" do
      it "returns nil without calling the wrapped listener, and takes or gives back no slot" do
        limit = Amber::Server::ConnectionLimit.new(2)
        tcp_server = TCPServer.new("127.0.0.1", 0)
        wrapped = ListenerThatCountsAccepts.new(tcp_server)
        listener = Amber::Server::ListenerWithConnectionLimit.new(wrapped, limit)
        # A client waits in the backlog, so a call to the wrapped listener would accept it.
        client = TCPSocket.new("127.0.0.1", tcp_server.local_address.port)
        begin
          limit.stop
          listener.accept?.should be_nil
          wrapped.accepted_count.get.should eq 0
          limit.accepted_connection_count.should eq 0_u64
          limit.open_connection_count.should eq 0
          limit.given_back_slot_count.should eq 0_u64
          limit.waiting_listener_count.should eq 0
        ensure
          client.close
          tcp_server.close
        end
      end
    end

    context "just past the boundary: the listener is closed" do
      it "counts nothing and holds no slot when the listener is closed" do
        limit = Amber::Server::ConnectionLimit.new(1)
        listener = Amber::Server::ListenerWithConnectionLimit.new(TCPServer.new("127.0.0.1", 0), limit)
        listener.close
        listener.accept?.should be_nil
        limit.accepted_connection_count.should eq 0_u64
        limit.open_connection_count.should eq 0
        limit.waiting_listener_count.should eq 0
      end
    end
  end
end
