require "../../spec_helper"
require "../../support/http2_test_client"

# Liveness of the on-demand writer and the process-wide watchdog: every
# queued frame leaves promptly, every deadline fires on time, and a
# connection whose writes fail still closes.

private class LivenessSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    case context.request.path
    when "/chunks"
      8.times do |index|
        context.response.print "chunk #{index};"
        context.response.flush
      end
    when "/two-phase"
      # The first flush starts a writer fiber; yielding lets it write and
      # reach the end of its pass, so the last chunk and the end of the
      # stream queue while that writer is letting go of the right to write.
      context.response.print "first;"
      context.response.flush
      Fiber.yield
      context.response.print "last;"
    else
      context.response.print "hello"
    end
  end
end

private class LivenessSpecWriteError < Exception
end

# Reads from a pipe; every write raises an error that is not an
# `IO::Error`, as `OpenSSL::SSL::Socket#unbuffered_write` does when
# SSL_write fails (`OpenSSL::SSL::Error < OpenSSL::Error < Exception`).
private class SocketWhoseWritesRaise < IO
  def initialize(@reader : IO)
  end

  def read(slice : Bytes) : Int32
    @reader.read(slice)
  end

  def write(slice : Bytes) : Nil
    raise LivenessSpecWriteError.new("SSL_write: simulated failure")
  end

  def close : Nil
    @reader.close
  end
end

private def liveness_serving(config : Amber::Configuration::HTTP2Config = Amber::Configuration::HTTP2Config.new, &)
  server = Amber::HTTP2::DualProtocolServer.new(LivenessSpecHandler.new, config)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "liveness spec server") { server.listen }
  begin
    yield server, address.port
  ensure
    server.close unless server.closed?
  end
end

# Serves *socket* in a fiber of its own (a method of its own, so each fiber
# keeps its own connection rather than sharing the loop's variable).
private def perform_with_far_apart_watchdog_checks(socket : TCPSocket, policy : Amber::HTTP2::ConnectionPolicy) : Nil
  connection = Amber::HTTP2::ServeConnection.new(socket, LivenessSpecHandler.new, policy, inline_serve_limit: 10.minutes)
  spawn(name: "liveness spec connection") { connection.perform }
end

# Serves every connection to a loopback port with a bare `ServeConnection`
# whose watchdog checks are minutes apart (every timeout and the inline
# serve limit far away), so a frame left queued when a writer gives up the
# right to write waits minutes, not milliseconds, for the watchdog's check
# to start a writer: only the wakeup rules deliver it.
private def serving_with_far_apart_watchdog_checks(&)
  config = Amber::Configuration::HTTP2Config.new
  config.preface_timeout_seconds = 600.0
  config.idle_timeout_seconds = 600.0
  config.header_timeout_seconds = 600.0
  config.ping_timeout_seconds = 600.0
  policy = Amber::HTTP2::ConnectionPolicy.new(config)
  listener = TCPServer.new("127.0.0.1", 0)
  spawn(name: "liveness spec listener") do
    while socket = listener.accept?
      perform_with_far_apart_watchdog_checks(socket, policy)
    end
  end
  begin
    yield listener.local_address.port
  ensure
    listener.close
  end
end

private def liveness_client(port : Int32) : HTTP2TestClient
  socket = TCPSocket.new("127.0.0.1", port)
  socket.tcp_nodelay = true
  HTTP2TestClient.new(socket)
end

private def liveness_eventually(timeout : Time::Span = 5.seconds, &) : Bool
  deadline = Time.instant + timeout
  until yield
    return false if Time.instant > deadline
    sleep 5.milliseconds
  end
  true
end

private def expected_liveness_body(stream_index : Int32) : String
  stream_index.even? ? (0...8).map { |chunk_index| "chunk #{chunk_index};" }.join : "hello"
end

# Sends 20 rounds of 50 concurrent requests on one connection; each
# response must arrive within one second of the one before it.
private def check_concurrent_rounds(port : Int32) : Nil
  client = liveness_client(port)
  20.times do
    list_of_stream_ids = (1..50).map { |index| client.send_request("GET", index.even? ? "/chunks" : "/hello") }
    list_of_stream_ids.each_with_index do |stream_id, index|
      result = client.response(stream_id, 1.second)
      result.status.should eq 200
      result.body_text.should eq expected_liveness_body(index + 1)
    end
  end
  client.close
end

describe Amber::HTTP2::ServeConnection do
  describe "with the watchdog's checks minutes apart" do
    it "sends every frame queued while a writer gives up the right to write, at once" do
      serving_with_far_apart_watchdog_checks do |port|
        check_concurrent_rounds(port)
      end
    end

    it "sends the frames a handler queues while the writer lets go of the right to write, at once" do
      serving_with_far_apart_watchdog_checks do |port|
        client = liveness_client(port)
        # The client sends nothing after its requests (no WINDOW_UPDATE),
        # so no frame from it wakes a writer either.
        client.opens_windows = false
        20.times do
          list_of_stream_ids = Array.new(10) { client.send_request("GET", "/two-phase") }
          list_of_stream_ids.each do |stream_id|
            result = client.response(stream_id, 1.second)
            result.status.should eq 200
            result.body_text.should eq "first;last;"
          end
        end
        client.close
      end
    end

    it "answers lone requests back to back on 20 connections in parallel, at once" do
      serving_with_far_apart_watchdog_checks do |port|
        done = Channel(Bool).new(20)
        20.times do
          spawn do
            is_ok = true
            begin
              client = liveness_client(port)
              30.times do |index|
                path = index.even? ? "/chunks" : "/hello"
                is_ok &&= client.response(client.send_request("GET", path), 1.second).body_text == expected_liveness_body(index)
              end
              client.close
            rescue
              is_ok = false
            end
            done.send(is_ok)
          end
        end
        Array.new(20) { done.receive }.all?.should be_true
      end
    end
  end

  it "closes the connection when a socket write raises an error that is not an IO::Error" do
    reader, writer = IO.pipe
    socket = SocketWhoseWritesRaise.new(reader)
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    connection = Amber::HTTP2::ServeConnection.new(socket, LivenessSpecHandler.new, policy)
    is_over_called = Channel(Nil).new(1)
    connection.when_over { is_over_called.send(nil) }
    performed = Channel(Nil).new(1)
    spawn(name: "liveness spec perform") do
      connection.perform
    ensure
      performed.send(nil)
    end
    sleep 50.milliseconds
    # The client goes away: the reader sees the end.
    writer.close
    has_returned = select
    when performed.receive
      true
    when timeout(3.seconds)
      false
    end
    has_returned.should be_true
    connection.over?.should be_true
    select
    when is_over_called.receive
    when timeout(1.second)
      fail "when_over did not run"
    end
    liveness_eventually { !Amber::HTTP2::DeadlineWatchdog::INSTANCE.watches?(connection) }.should be_true
  end

  it "answers every stream of 20 rounds of 50 concurrent requests on one connection" do
    liveness_serving do |_server, port|
      check_concurrent_rounds(port)
    end
  end

  it "answers lone requests back to back on 60 connections in parallel (60 stays under the macOS default of 256 open files)" do
    liveness_serving do |_server, port|
      done = Channel(Bool).new(60)
      60.times do
        spawn do
          is_ok = true
          begin
            client = liveness_client(port)
            20.times { is_ok &&= client.response(client.send_request("GET", "/hello"), 5.seconds).body_text == "hello" }
            client.close
          rescue
            is_ok = false
          end
          done.send(is_ok)
        end
      end
      Array.new(60) { done.receive }.all?.should be_true
    end
  end

  it "lets the watchdog go of every connection that closed, and keeps its queue bounded" do
    watchdog = Amber::HTTP2::DeadlineWatchdog::INSTANCE
    watched_before = watchdog.watched_count
    liveness_serving do |server, port|
      300.times do
        client = liveness_client(port)
        client.response(client.send_request("GET", "/hello"), 5.seconds).status.should eq 200
        client.close
      end
      liveness_eventually(10.seconds) { server.http2_connection_count == 0 }.should be_true
      liveness_eventually { watchdog.watched_count <= watched_before }.should be_true
      stale_allowance = Math.max(Amber::HTTP2::DeadlineWatchdog::STALE_ENTRY_ALLOWANCE, watched_before)
      watchdog.queued_entry_count.should be <= watched_before + stale_allowance + 1
    end
  end

  it "closes a stalled-header connection on time while 30 other connections sit idle" do
    config = Amber::Configuration::HTTP2Config.new
    config.header_timeout_seconds = 0.3
    liveness_serving(config) do |_server, port|
      list_of_idle_clients = Array.new(30) do
        client = liveness_client(port)
        client.response(client.send_request("GET", "/hello"), 5.seconds).status.should eq 200
        client
      end
      # Let the watchdog sleep toward the idle connections' far deadlines.
      sleep 300.milliseconds
      client = liveness_client(port)
      client.response(client.send_request("GET", "/hello"), 5.seconds).status.should eq 200
      client.write_bytes(Bytes[0, 0, 100, 1, 4, 0, 0, 0, 3, 0x82])
      client.wait_until_closed(2.seconds).should be_true
      list_of_idle_clients.each(&.is_closed?.should(be_false))
      list_of_idle_clients.each(&.close)
    end
  end

  it "closes 50 idle connections at their idle timeout" do
    config = Amber::Configuration::HTTP2Config.new
    config.idle_timeout_seconds = 0.3
    liveness_serving(config) do |server, port|
      list_of_clients = Array.new(50) do
        client = liveness_client(port)
        client.response(client.send_request("GET", "/hello"), 5.seconds).status.should eq 200
        client
      end
      list_of_clients.each(&.wait_until_closed(3.seconds).should(be_true))
      liveness_eventually { server.http2_connection_count == 0 }.should be_true
    end
  end

  it "answers a PING on an idle connection at once" do
    liveness_serving do |_server, port|
      socket = TCPSocket.new("127.0.0.1", port)
      socket.read_timeout = 2.seconds
      socket.write(::Mica::HTTP2::PREFACE)
      socket.write(::Mica::HTTP2::SettingsFrame.new([] of ::Mica::HTTP2::Setting).to_slice(max_frame_size: 16_384))
      socket.flush
      header = Bytes.new(9)
      # The connection settles: the server's SETTINGS and its ACK of ours
      # arrive, then the connection is idle.
      has_server_settings = false
      has_settings_ack = false
      until has_server_settings && has_settings_ack
        begin
          socket.read_fully(header)
          socket.skip((header[0].to_i << 16) | (header[1].to_i << 8) | header[2].to_i)
        rescue IO::TimeoutError
          fail "the server's SETTINGS and its ACK of ours did not arrive within 2 s"
        end
        if header[3] == 4
          is_ack = header[4] & 1 == 1
          has_settings_ack ||= is_ack
          has_server_settings ||= !is_ack
        end
      end
      socket.write(::Mica::HTTP2::PingFrame.new(42_u64).to_slice(max_frame_size: 16_384))
      socket.flush
      started_at = Time.instant
      has_ping_ack = false
      until has_ping_ack
        begin
          socket.read_fully(header)
          length = (header[0].to_i << 16) | (header[1].to_i << 8) | header[2].to_i
          payload = Bytes.new(length)
          socket.read_fully(payload)
        rescue IO::TimeoutError
          fail "the server did not acknowledge the PING within 2 s"
        end
        has_ping_ack = header[3] == 6 && header[4] & 1 == 1
      end
      (Time.instant - started_at).should be < 500.milliseconds
      socket.close
    end
  end

  it "closes a fresh connection whose first HEADERS frame stops partway, at the header timeout" do
    config = Amber::Configuration::HTTP2Config.new
    config.header_timeout_seconds = 0.3
    liveness_serving(config) do |_server, port|
      client = liveness_client(port)
      # SETTINGS settle and the watchdog sleeps toward the idle deadline.
      sleep 300.milliseconds
      client.write_bytes(Bytes[0, 0, 100, 1, 4, 0, 0, 0, 1, 0x82])
      client.wait_until_closed(1.5.seconds).should be_true
    end
  end
end
