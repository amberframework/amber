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

# Waits up to two seconds for *limit* to hold *count* connections.
private def wait_for_open_connections(limit : Amber::Server::ConnectionLimit, count : Int32) : Nil
  200.times do
    return if limit.open_connection_count == count
    sleep 10.milliseconds
  end
  limit.open_connection_count.should eq count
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
    sleep 20.milliseconds
    limit.stop

    select
    when result = taken.receive
      result.should be_false
    when timeout(2.seconds)
      fail "take_slot still waited after stop"
    end
  end

  it "refuses a limit below 1" do
    expect_raises(ArgumentError, /at least 1/) { Amber::Server::ConnectionLimit.new(0) }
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
      wait_for_open_connections(limit, 2)

      waiting_socket = TCPSocket.new("127.0.0.1", port)
      list_of_sockets << waiting_socket
      waiting_socket << "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
      waiting_socket.flush
      waiting_socket.read_timeout = 300.milliseconds
      expect_raises(IO::TimeoutError) { waiting_socket.gets }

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
      wait_for_open_connections(limit, 2)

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

  it "leaves an HTTP/2 connection to server.http2's timeouts" do
    timeouts = Amber::Server::ConnectionTimeouts.new(keep_alive: 300.milliseconds, request_head: 300.milliseconds)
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
      wait_for_open_connections(limit, 1)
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

describe Amber::Server do
  describe "#build_http_server" do
    it "builds the plain DualProtocolServer with the framework defaults, as before these settings" do
      Amber::Server.instance.build_http_server(Amber::Configuration::ServerConfig.new).class.should eq Amber::HTTP2::DualProtocolServer
    end

    it "limits connections to server.max_connections and applies the timeouts" do
      server_settings = Amber::Configuration::ServerConfig.new
      server_settings.max_connections = 3_000
      server_settings.keep_alive_timeout_seconds = 60
      server_settings.request_head_timeout_seconds = 10
      server = Amber::Server.instance.build_http_server(server_settings).as(Amber::Server::HTTPServerWithConnectionLimits)
      server.connection_limit.not_nil!.max_connections.should eq 3_000
      server.timeouts.keep_alive.should eq 60.seconds
      server.timeouts.request_head.should eq 10.seconds
    end

    it "applies timeouts with no connection limit" do
      server_settings = Amber::Configuration::ServerConfig.new
      server_settings.keep_alive_timeout_seconds = 60
      server = Amber::Server.instance.build_http_server(server_settings).as(Amber::Server::HTTPServerWithConnectionLimits)
      server.connection_limit.should be_nil
      server.timeouts.keep_alive.should eq 60.seconds
      server.timeouts.request_head.should be_nil
    end
  end

  describe "#effective_max_connections" do
    it "is 0 when there is no limit" do
      Amber::Server.instance.effective_max_connections(0).should eq 0
    end

    it "keeps the limit when the open file limit has room for it" do
      Amber::Server.connections_fitting(3_000, 524_288_i64).should eq 3_000
      Amber::Server.connections_fitting(3_000, 3_256_i64).should eq 3_000
      Amber::Server.connections_fitting(3_000, -1_i64).should eq 3_000
    end

    it "lowers the limit to fit an open file limit the hard limit kept low" do
      Amber::Server.connections_fitting(3_000, 1_024_i64).should eq 768
      Amber::Server.connections_fitting(3_000, 100_i64).should eq 1
    end
  end
end
