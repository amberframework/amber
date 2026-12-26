require "../../spec_helper"

# amber#1539: every server Amber builds, HTTP/1.1-only or serving HTTP/2 too,
# holds its HTTP/1.1 connections to the `server` settings' limits on every
# listener, and by default closes an idle keep-alive connection after
# `ServerConfig::DEFAULT_KEEP_ALIVE_TIMEOUT_SECONDS`.

private class AnsweringOkForBuild
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.print "ok"
  end
end

# Reads the whole request body, then answers with its size.
private class ReadingWholeBodyForBuild
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    body = context.request.body
    size = body ? body.gets_to_end.bytesize : 0
    context.response.print "read #{size}"
  end
end

# Server settings with HTTP/2 on, as Amber's defaults have it, and every
# HTTP/1.1 deadline off unless the spec sets it.
private def settings_for_build : Amber::Configuration::ServerConfig
  server_settings = Amber::Configuration::ServerConfig.new
  server_settings.http2.enabled = true
  server_settings.keep_alive_timeout_seconds = 0
  server_settings
end

private def build_and_listen(handler : HTTP::Handler, server_settings : Amber::Configuration::ServerConfig) : {Amber::HTTP2::DualProtocolServer, Int32}
  server = Amber::Server::BuildHTTPServer.new(handler, server_settings).perform
  address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
  spawn { server.listen }
  {server, address.port}
end

# Sends one keep-alive GET on *socket* and returns its status code.
private def get_status_on(socket : TCPSocket) : Int32
  socket << "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
  socket.flush
  HTTP::Client::Response.from_io(socket).status_code
end

# Whether the server closed *socket* within *within*: a read sees the end.
private def closed_by_server?(socket : TCPSocket, within : Time::Span) : Bool
  socket.read_timeout = within
  socket.read_byte.nil?
rescue IO::TimeoutError
  false
rescue IO::Error
  true
end

# Sends *text* one byte every *interval* until the server closes the
# connection; returns the time it took, or nil when every byte was sent.
private def trickle_for_build(socket : TCPSocket, text : String, interval : Time::Span) : Time::Span?
  started_at = Time.instant
  text.each_byte do |byte|
    begin
      socket.write_byte(byte)
      socket.flush
    rescue IO::Error
      return Time.instant - started_at
    end
    sleep interval
  end
  closed_by_server?(socket, 5.seconds) ? Time.instant - started_at : nil
end

describe Amber::Server::BuildHTTPServer do
  describe "with the framework defaults" do
    it "builds a server that closes idle HTTP/1.1 keep-alive connections after 150 s" do
      server = Amber::Server::BuildHTTPServer.new(AnsweringOkForBuild.new, Amber::Configuration::ServerConfig.new).perform
      server.should be_a Amber::HTTP2::DualProtocolServer
      server.timeouts.keep_alive.should eq 150.seconds
      server.timeouts.request_head.should be_nil
      server.connection_limit.should be_nil
      server.reaper.should_not be_nil
      server.@processor.should be_a Amber::Server::RequestProcessorWithDeadlines
    end

    it "builds the same limits with server.http2 off, for an HTTP/1.1-only server" do
      server_settings = Amber::Configuration::ServerConfig.new
      server_settings.http2.enabled = false
      server = Amber::Server::BuildHTTPServer.new(AnsweringOkForBuild.new, server_settings).perform
      server.timeouts.keep_alive.should eq 150.seconds
      server.reaper.should_not be_nil
    end
  end

  it "checks the connection settings before it builds" do
    server_settings = settings_for_build
    server_settings.max_connections = 2_147_483_648_u32
    expect_raises(Amber::Exceptions::ConfigurationError, /max_connections/) do
      Amber::Server::BuildHTTPServer.new(AnsweringOkForBuild.new, server_settings).perform
    end
  end

  it "checks request_slots settings before it builds" do
    server_settings = settings_for_build
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      server_settings.request_slots.enabled = true
    {% end %}
    server_settings.request_slots.buffer_bytesize = 0
    expect_raises(Amber::Exceptions::ConfigurationError, /server\.request_slots\.buffer_bytesize/) do
      Amber::Server::BuildHTTPServer.new(AnsweringOkForBuild.new, server_settings).perform
    end
  end

  # The reproduction from amber#1539: before the fix 200 of 200 idle
  # HTTP/1.1 connections were still held and answered after the quiet,
  # while the HTTP/2 connection was closed.
  it "closes 200 idle HTTP/1.1 keep-alive connections after the keep-alive timeout, as HTTP/2 closes its idle connection" do
    Amber::Server::RaiseOpenFileLimit.new(1_024).perform
    server_settings = settings_for_build
    server_settings.keep_alive_timeout_seconds = 1
    server_settings.http2.idle_timeout_seconds = 1.0
    server, port = build_and_listen(AnsweringOkForBuild.new, server_settings)
    list_of_idle_sockets = [] of TCPSocket
    http2_client = nil
    begin
      200.times do
        socket = TCPSocket.new("127.0.0.1", port)
        socket.read_timeout = 5.seconds
        list_of_idle_sockets << socket
        get_status_on(socket).should eq 200
      end
      client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true)
      http2_client = client
      client.get("/").status_code.should eq 200
      server.http2_connection_count.should eq 1

      # Wait for the closes themselves, up to 10 times the 1 s timeouts.
      deadline = Time.instant + 10.seconds
      until server.http2_connection_count == 0
        fail "the idle HTTP/2 connection was still open 10 s after its 1 s idle timeout" if Time.instant > deadline
        sleep 10.milliseconds
      end
      list_of_open_sockets = list_of_idle_sockets.reject do |socket|
        closed_by_server?(socket, {deadline - Time.instant, 1.millisecond}.max)
      end
      list_of_open_sockets.size.should eq 0
    ensure
      list_of_idle_sockets.each(&.close)
      http2_client.try &.close
      server.close
    end
  end

  it "keeps an HTTP/1.1 keep-alive connection open while its requests come within the timeout" do
    server_settings = settings_for_build
    server_settings.keep_alive_timeout_seconds = 2
    server, port = build_and_listen(AnsweringOkForBuild.new, server_settings)
    socket = TCPSocket.new("127.0.0.1", port)
    socket.read_timeout = 5.seconds
    begin
      4.times do
        get_status_on(socket).should eq 200
        sleep 1.second
      end
    ensure
      socket.close
      server.close
    end
  end

  it "closes a connection that sends no request at all after the keep-alive timeout, with no head timeout set" do
    server_settings = settings_for_build
    server_settings.keep_alive_timeout_seconds = 1
    server, port = build_and_listen(AnsweringOkForBuild.new, server_settings)
    silent_socket = TCPSocket.new("127.0.0.1", port)
    begin
      started_at = Time.instant
      closed_by_server?(silent_socket, 5.seconds).should be_true
      (Time.instant - started_at).should be < 3.seconds
    ensure
      silent_socket.close
      server.close
    end
  end

  it "holds the dual server to server.max_connections: the next client is served once an open one closes" do
    server_settings = settings_for_build
    server_settings.max_connections = 1
    server, port = build_and_listen(AnsweringOkForBuild.new, server_settings)
    holding_socket = TCPSocket.new("127.0.0.1", port)
    waiting_socket = nil
    begin
      holding_socket.read_timeout = 5.seconds
      get_status_on(holding_socket).should eq 200

      socket = TCPSocket.new("127.0.0.1", port)
      waiting_socket = socket
      socket << "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
      socket.flush
      socket.read_timeout = 500.milliseconds
      expect_raises(IO::TimeoutError, "Read timed out") { socket.read_byte }

      holding_socket.close
      socket.read_timeout = 5.seconds
      HTTP::Client::Response.from_io(socket).status_code.should eq 200
    ensure
      holding_socket.close
      waiting_socket.try &.close
      server.close
    end
  end

  it "applies the keep-alive timeout on every listener bound to the server" do
    server_settings = settings_for_build
    server_settings.keep_alive_timeout_seconds = 1
    server = Amber::Server::BuildHTTPServer.new(AnsweringOkForBuild.new, server_settings).perform
    first_port = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true).port
    second_port = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true).port
    spawn { server.listen }
    list_of_idle_sockets = [first_port, second_port].map { |port| TCPSocket.new("127.0.0.1", port) }
    begin
      list_of_idle_sockets.each do |socket|
        socket.read_timeout = 5.seconds
        get_status_on(socket).should eq 200
      end
      list_of_idle_sockets.each { |socket| closed_by_server?(socket, 4.seconds).should be_true }
    ensure
      list_of_idle_sockets.each(&.close)
      server.close
    end
  end

  it "closes a client that sends its request head a byte at a time at the head deadline on the dual server" do
    server_settings = settings_for_build
    server_settings.request_head_timeout_seconds = 1
    server, port = build_and_listen(AnsweringOkForBuild.new, server_settings)
    slow_socket = TCPSocket.new("127.0.0.1", port)
    begin
      head = "GET / HTTP/1.1\r\nHost: localhost\r\nX-Slow: #{"a" * 40}\r\n\r\n"
      # The whole head would take about 6 s, each byte well inside the deadline.
      closed_after = trickle_for_build(slow_socket, head, 100.milliseconds)
      closed_after.should_not be_nil
      (closed_after || 99.seconds).should be < 2500.milliseconds
    ensure
      slow_socket.close
      server.close
    end
  end

  it "closes a client that sends its request body a byte at a time at the body deadline on the dual server" do
    server_settings = settings_for_build
    server_settings.request_body_timeout_seconds = 1
    server, port = build_and_listen(ReadingWholeBodyForBuild.new, server_settings)
    slow_socket = TCPSocket.new("127.0.0.1", port)
    begin
      body = "x" * 60
      slow_socket << "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: #{body.bytesize}\r\n\r\n"
      slow_socket.flush
      # The whole body would take about 6 s.
      closed_after = trickle_for_build(slow_socket, body, 100.milliseconds)
      closed_after.should_not be_nil
      (closed_after || 99.seconds).should be < 2500.milliseconds
    ensure
      slow_socket.close
      server.close
    end
  end

  it "leaves a WebSocket over HTTP/1.1 open longer than the keep-alive timeout" do
    server_settings = settings_for_build
    server_settings.keep_alive_timeout_seconds = 1
    echoing = HTTP::WebSocketHandler.new do |socket, _context|
      socket.on_message { |message| socket.send(message) }
    end
    server, port = build_and_listen(echoing, server_settings)
    web_socket = HTTP::WebSocket.new("127.0.0.1", "/", port)
    echoed = Channel(String).new(1)
    web_socket.on_message { |message| echoed.send(message) }
    spawn { web_socket.run }
    begin
      sleep 3.seconds
      web_socket.send("still here")
      select
      when message = echoed.receive
        message.should eq "still here"
      when timeout(5.seconds)
        fail "the WebSocket was closed by the HTTP/1.1 keep-alive timeout"
      end
    ensure
      web_socket.close
      server.close
    end
  end
end

describe Amber::HTTP2::DualProtocolServer do
  describe ".new" do
    it "applies the framework's default keep-alive idle timeout when built without timeouts" do
      server = Amber::HTTP2::DualProtocolServer.new(AnsweringOkForBuild.new, Amber::Configuration::HTTP2Config.new)
      server.timeouts.should eq Amber::Server::ConnectionTimeouts.framework_default
      server.timeouts.keep_alive.should eq Amber::Configuration::ServerConfig::DEFAULT_KEEP_ALIVE_TIMEOUT_SECONDS.seconds
      server.reaper.should_not be_nil
    end

    it "holds idle connections for as long as their clients keep them when built with no timeouts" do
      server = Amber::HTTP2::DualProtocolServer.new(AnsweringOkForBuild.new, Amber::Configuration::HTTP2Config.new,
        timeouts: Amber::Server::ConnectionTimeouts.new)
      server.reaper.should be_nil
      server.@processor.is_a?(Amber::Server::RequestProcessorWithDeadlines).should be_false
    end
  end
end

# Opens a connection to *port*, sends one GET that asks to close, and
# returns its status code, or 0 when no answer comes within four seconds.
private def status_of_one_get(port : Int32) : Int32
  socket = TCPSocket.new("127.0.0.1", port)
  begin
    socket.read_timeout = 4.seconds
    socket << "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
    socket.flush
    HTTP::Client::Response.from_io(socket).status_code
  rescue IO::TimeoutError
    0
  ensure
    socket.close
  end
end

describe "listeners sharing one connection limit" do
  it "refuses to bind more listeners than server.max_connections, and closes the refused listener" do
    server_settings = settings_for_build
    server_settings.max_connections = 1
    server = Amber::Server::BuildHTTPServer.new(AnsweringOkForBuild.new, server_settings).perform
    Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    refused_listener = TCPServer.new("127.0.0.1", 0)
    begin
      error = expect_raises(Amber::Exceptions::ConfigurationError) { server.bind(refused_listener) }
      error.message.should eq "server.max_connections (1) must be at least the number of listeners bound to one server " \
                              "(2 with this one): each listener holds one connection slot while it waits to accept, " \
                              "so the idle listeners would hold every slot and the busy one could not accept"
      refused_listener.closed?.should be_true
    ensure
      refused_listener.close unless refused_listener.closed?
      server.close
    end
  end

  it "serves a busy listener in turn while another listener sits idle, with as many slots as listeners" do
    server_settings = settings_for_build
    server_settings.max_connections = 2
    server = Amber::Server::BuildHTTPServer.new(AnsweringOkForBuild.new, server_settings).perform
    busy_port = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true).port
    Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    spawn { server.listen }
    begin
      Array.new(3) { status_of_one_get(busy_port) }.should eq [200, 200, 200]
    ensure
      server.close
    end
  end

  it "leaves the slots idle listeners hold out of the open connection count" do
    server_settings = settings_for_build
    server_settings.max_connections = 4
    server = Amber::Server::BuildHTTPServer.new(AnsweringOkForBuild.new, server_settings).perform
    Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    spawn { server.listen }
    limit = server.connection_limit
    begin
      fail "BuildHTTPServer built no connection limit for max_connections 4" unless limit
      200.times do
        break if limit.waiting_listener_count == 2
        sleep 10.milliseconds
      end
      limit.waiting_listener_count.should eq 2
      limit.open_connection_count.should eq 0
    ensure
      server.close
    end
  end
end

private REFUSED_STREAM_COUNT_MESSAGE = "Configuration errors:\n" \
                                       "  - server.http2.max_concurrent_streams must be between 1 and 1000000, got 0"

describe Amber::Server::BuildHTTPServer do
  it "builds with the preset's stream count when http2.max_concurrent_streams is left out" do
    server = Amber::Server::BuildHTTPServer.new(AnsweringOkForBuild.new, settings_for_build).perform
    server.policy.limits.max_concurrent_streams.should eq 100
    server.close
  end

  it "refuses an HTTP/2 setting changed after the settings loaded, and builds once it is corrected" do
    server_settings = Amber::Configuration::ServerConfig.from_yaml("http2:\n  max_concurrent_streams: 1\n")
    server_settings.http2.max_concurrent_streams = 0
    build = Amber::Server::BuildHTTPServer.new(AnsweringOkForBuild.new, server_settings)
    error = expect_raises(Amber::Exceptions::ConfigurationError) { build.perform }
    error.message.should eq REFUSED_STREAM_COUNT_MESSAGE
    server_settings.http2.max_concurrent_streams = 1
    server = build.perform
    server.policy.limits.max_concurrent_streams.should eq 1
    server.close
  end
end

describe Amber::Server do
  it "refuses a bad HTTP/2 setting in run and start before it binds the port" do
    # Another listener holds the port, so a start that reached the bind would
    # raise Socket::BindError here.
    holder = TCPServer.new("127.0.0.1", 0)
    earlier_host = Amber.settings.host
    earlier_port = Amber.settings.port
    earlier_port_reuse = Amber.settings.port_reuse
    earlier_stream_count = Amber.settings.server.http2.max_concurrent_streams
    begin
      Amber.settings.host = "127.0.0.1"
      Amber.settings.port = holder.local_address.port
      Amber.settings.port_reuse = false
      Amber.settings.server.http2.max_concurrent_streams = 0
      {
        -> { Amber::Server.instance.check_listener_settings! },
        -> { Amber::Server.instance.run },
        -> { Amber::Server.instance.start },
      }.each do |starting|
        error = expect_raises(Amber::Exceptions::ConfigurationError) { starting.call }
        error.message.should eq REFUSED_STREAM_COUNT_MESSAGE
      end
    ensure
      Amber.settings.host = earlier_host
      Amber.settings.port = earlier_port
      Amber.settings.port_reuse = earlier_port_reuse
      Amber.settings.server.http2.max_concurrent_streams = earlier_stream_count
      holder.close
    end
  end
end
