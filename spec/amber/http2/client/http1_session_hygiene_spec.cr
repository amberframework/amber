require "../../../spec_helper"

# Lets a spec reach the TCP sockets of the client's idle HTTP/1.1 sessions.
class Amber::HTTP2::Client
  def spec_list_of_idle_tcp_sockets : Array(UpstreamSocket)
    @connection_lock.synchronize { @list_of_idle_sessions.map(&.spec_tcp_socket) }
  end
end

class Amber::HTTP2::Client::HTTP1Session
  def spec_tcp_socket : Amber::HTTP2::Client::UpstreamSocket
    @tcp_socket
  end
end

# A raw HTTP/1.1 server for the hygiene specs: each accepted connection runs
# *script* with the socket and the connection's index (0 for the first), and
# every request a script reads is recorded as "METHOD body" in
# `list_of_requests_seen`.
private class ScriptedHTTP1Server
  getter accepted_count = Atomic(Int32).new(0)
  getter list_of_requests_seen = [] of String

  @server : TCPServer

  def initialize(&@script : TCPSocket, Int32, ScriptedHTTP1Server -> Nil)
    @server = TCPServer.new("127.0.0.1", 0)
    spawn(name: "http1 hygiene spec server") { accept_connections }
  end

  def port : Int32
    @server.local_address.port
  end

  # Reads one request from *socket*, records it, and returns it; nil at the
  # end of input.
  def read_request(socket : TCPSocket) : HTTP::Request?
    request = HTTP::Request.from_io(socket)
    return nil unless request.is_a?(HTTP::Request)
    @list_of_requests_seen << "#{request.method} #{request.body.try(&.gets_to_end)}".strip
    request
  end

  # Answers with a two-byte body, "ok", kept alive.
  def answer_ok(socket : TCPSocket) : Nil
    socket << "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
    socket.flush
  end

  def close : Nil
    @server.close
  end

  private def accept_connections : Nil
    while socket = @server.accept?
      index = @accepted_count.add(1)
      run_script(socket, index)
    end
  rescue IO::Error
    # The spec closed the server.
  end

  private def run_script(socket : TCPSocket, index : Int32) : Nil
    spawn(name: "http1 hygiene spec connection") do
      @script.call(socket, index, self)
    rescue IO::Error
    ensure
      socket.close
    end
  end
end

# Answers every request on the connection with "ok".
private def answering_every_request : ScriptedHTTP1Server
  ScriptedHTTP1Server.new do |socket, _index, server|
    while server.read_request(socket)
      server.answer_ok(socket)
    end
  end
end

# The first connection answers its first request, then reads the second and
# closes without answering, as an app that crashed after reading it would.
# Every later connection answers every request.
private def closing_after_reading_the_second_request : ScriptedHTTP1Server
  ScriptedHTTP1Server.new do |socket, index, server|
    if index == 0
      server.read_request(socket)
      server.answer_ok(socket)
      server.read_request(socket)
    else
      while server.read_request(socket)
        server.answer_ok(socket)
      end
    end
  end
end

describe "Amber::HTTP2::Client HTTP/1.1 session hygiene" do
  it "closes the session after any exception while sending (closes_the_session_after_any_exception_while_sending)" do
    server = answering_every_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
    begin
      client.get("/").body.should eq "ok"
      # A body shorter than its Content-Length: stdlib raises ArgumentError
      # while writing it, with the head already on the connection.
      short_body = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Length" => "10"}, IO::Memory.new("abc"))
      expect_raises(ArgumentError, "Content-Length header is 10 but body had 3 bytes") { client.exec(short_body) }
      client.get("/").body.should eq "ok"
      server.accepted_count.get.should eq 2
    ensure
      client.close
      server.close
    end
  end

  it "closes the session when the caller block raises (closes_the_session_when_the_caller_block_raises)" do
    server = answering_every_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
    begin
      expect_raises(ArgumentError, "the caller gave up") do
        client.get("/") { raise ArgumentError.new("the caller gave up") }
      end
      client.get("/").body.should eq "ok"
      server.accepted_count.get.should eq 2
    ensure
      client.close
      server.close
    end
  end

  it "closes the session when the caller block returns before the end of the body" do
    server = answering_every_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
    begin
      client.get("/") { |response| response.body_io.read(Bytes.new(1)) }
      client.get("/").body.should eq "ok"
      server.accepted_count.get.should eq 2
    ensure
      client.close
      server.close
    end
  end

  it "keeps the session after a block that read the whole body" do
    server = answering_every_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
    begin
      3.times { client.get("/") { |response| response.body_io.gets_to_end.should eq "ok" } }
      server.accepted_count.get.should eq 1
    ensure
      client.close
      server.close
    end
  end

  it "keeps the session after a chunked body read to its end (keeps_the_session_after_a_chunked_body_read_to_its_end)" do
    server = ScriptedHTTP1Server.new do |socket, _index, scripted|
      while scripted.read_request(socket)
        socket.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nok\r\n0\r\n\r\n".to_slice)
        socket.flush
      end
    end
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
    begin
      3.times { client.get("/") { |response| response.body_io.gets_to_end.should eq "ok" } }
      client.get("/").body.should eq "ok"
      server.accepted_count.get.should eq 1
    ensure
      client.close
      server.close
    end
  end

  it "closes the session when the block leaves part of a chunked body (closes_the_session_when_the_block_leaves_part_of_a_chunked_body)" do
    server = ScriptedHTTP1Server.new do |socket, _index, scripted|
      while scripted.read_request(socket)
        socket.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nokok\r\n0\r\n\r\n".to_slice)
        socket.flush
      end
    end
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
    begin
      2.times { client.get("/") { |response| response.body_io.read(Bytes.new(2)) } }
      server.accepted_count.get.should eq 2
    ensure
      client.close
      server.close
    end
  end

  it "closes the session after a body that runs to the end of the connection (closes_the_session_after_a_body_that_runs_to_the_end_of_the_connection)" do
    # No length and not chunked, though the server says keep-alive: the
    # body ends only when the server closes, so the session is never kept.
    server = ScriptedHTTP1Server.new do |socket, _index, scripted|
      scripted.read_request(socket)
      socket.write("HTTP/1.1 200 OK\r\nConnection: keep-alive\r\n\r\nok".to_slice)
      socket.flush
      socket.close_write
      sleep 200.milliseconds
    end
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
    begin
      2.times { client.get("/") { |response| response.body_io.gets_to_end.should eq "ok" } }
      server.accepted_count.get.should eq 2
    ensure
      client.close
      server.close
    end
  end

  it "closes the session when the response cannot be decoded (closes_the_session_when_the_response_cannot_be_decoded)" do
    server = ScriptedHTTP1Server.new do |socket, index, scripted|
      while scripted.read_request(socket)
        if index == 0
          socket.write("HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 12\r\n\r\nnot gzip at ".to_slice)
          socket.flush
        else
          scripted.answer_ok(socket)
        end
      end
    end
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, max_http1_connections: 1, read_timeout: 2.seconds)
    begin
      expect_raises(Amber::HTTP2::Client::DecodingError, "The response body could not be decoded: Not a gzip stream (bad magic bytes) (byte 1)") { client.get("/") }
      # With one connection allowed, a session left busy would make this
      # request wait out its clock.
      client.get("/").body.should eq "ok"
      server.accepted_count.get.should eq 2
    ensure
      client.close
      server.close
    end
  end

  it "closes a session holding unread bytes before reuse (closes_a_session_holding_unread_bytes_before_reuse)" do
    server = ScriptedHTTP1Server.new do |socket, index, scripted|
      while scripted.read_request(socket)
        # The first connection sends more than its Content-Length, in one
        # write.
        socket.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok#{index == 0 ? "HTTP/1.1 200 OK\r\n" : ""}".to_slice)
        socket.flush
      end
    end
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
    begin
      client.get("/").body.should eq "ok"
      # Lets the stray bytes reach the client's kernel, so the spec checks
      # the unread-bytes rule rather than racing it.
      sleep 50.milliseconds
      client.get("/").body.should eq "ok"
      server.accepted_count.get.should eq 2
    ensure
      client.close
      server.close
    end
  end

  it "adds no User-Agent when told not to (adds_no_user_agent_when_told_not_to)" do
    list_of_user_agents = [] of String?
    handler = ->(context : HTTP::Server::Context) do
      list_of_user_agents << context.request.headers["User-Agent"]?
      context.response.print "ok"
    end
    server = HTTP::Server.new(handler)
    address = server.bind_tcp("127.0.0.1", 0)
    spawn { server.listen }
    client = Amber::HTTP2::Client.new("127.0.0.1", address.port)
    begin
      client.should_add_a_default_user_agent?.should be_true
      client.get("/")
      client.should_add_a_default_user_agent = false
      client.get("/")
      client.get("/", HTTP::Headers{"User-Agent" => "visitor/1.0"})
      list_of_user_agents.should eq ["Crystal", nil, "visitor/1.0"]
    ensure
      client.close
      server.close
    end
  end

  it "expires idle HTTP/1.1 sessions (expires_idle_http1_sessions)" do
    server = answering_every_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
    begin
      client.http1_idle_timeout.should eq 30.seconds
      client.http1_idle_timeout = 200.milliseconds
      client.get("/").body.should eq "ok"
      client.get("/").body.should eq "ok"
      server.accepted_count.get.should eq 1
      sleep 400.milliseconds
      client.get("/").body.should eq "ok"
      server.accepted_count.get.should eq 2
    ensure
      client.close
      server.close
    end
  end

  it "drops an idle session the server closed before reuse (drops_an_idle_session_the_server_closed_before_reuse)" do
    # Every connection answers one request, then the server closes it
    # without saying so in the response.
    server = ScriptedHTTP1Server.new do |socket, _index, scripted|
      scripted.read_request(socket)
      scripted.answer_ok(socket)
    end
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
    begin
      client.get("/").body.should eq "ok"
      sleep 100.milliseconds
      # A POST without an idempotency key is never sent twice; the probe
      # finds the closed connection before the POST is written.
      client.post("/", body: "x").body.should eq "ok"
      server.accepted_count.get.should eq 2
      server.list_of_requests_seen.should eq ["GET", "POST x"]
    ensure
      client.close
      server.close
    end
  end

  it "runs the liveness probe without waiting on a healthy idle session (liveness_probe_does_not_wait_on_a_healthy_idle_session)" do
    server = answering_every_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, read_timeout: 2.seconds)
    begin
      client.get("/").body.should eq "ok"
      started_at = Time.instant
      client.get("/").body.should eq "ok"
      (Time.instant - started_at).should be < 500.milliseconds
      server.accepted_count.get.should eq 1
    ensure
      client.close
      server.close
    end
  end

  it "retries once on a fresh connection when a reused one fails before any response byte (retries_once_on_a_fresh_connection_when_a_reused_one_fails_before_any_response_byte)" do
    server = closing_after_reading_the_second_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, max_retries: 1)
    begin
      client.get("/").body.should eq "ok"
      client.get("/").body.should eq "ok"
      server.accepted_count.get.should eq 2
      server.list_of_requests_seen.should eq ["GET", "GET", "GET"]
    ensure
      client.close
      server.close
    end
  end

  it "reports a request sent again after a stale reused connection as retried (reports_a_retry_after_stale_reuse)" do
    server = closing_after_reading_the_second_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, max_retries: 1)
    begin
      first = client.get("/")
      first.body.should eq "ok"
      first.was_retried?.should be_false
      second = client.get("/")
      second.body.should eq "ok"
      second.was_retried?.should be_true
      server.list_of_requests_seen.should eq ["GET", "GET", "GET"]
      # The retry's connection is reused cleanly: the next request is not
      # retried.
      client.get("/") { |response| response.was_retried? }.should be_false
    ensure
      client.close
      server.close
    end
  end

  it "retries on a newly opened connection, never on another idle one (retries_on_a_fresh_connection_never_another_idle_one)" do
    server = answering_every_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, max_retries: 1)
    begin
      # Two idle sessions: two requests at once, each on its own connection.
      list_of_done = Channel(Nil).new(2)
      2.times do
        spawn do
          client.get("/") { |response| sleep 100.milliseconds; response.body_io.gets_to_end }
          list_of_done.send(nil)
        end
      end
      2.times { list_of_done.receive }
      server.accepted_count.get.should eq 2
      client.spec_list_of_idle_tcp_sockets.size.should eq 2

      # Both idle connections fail at their first write; the retry must
      # open a third connection rather than take the other broken one.
      client.spec_list_of_idle_tcp_sockets.each(&.close_write)
      client.get("/").body.should eq "ok"
      server.accepted_count.get.should eq 3
    ensure
      client.close
      server.close
    end
  end

  it "does not retry a POST once its head was written (does_not_retry_a_post_once_its_head_was_written)" do
    server = closing_after_reading_the_second_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, max_retries: 1)
    client.should_replay_rewindable_bodies_after_stale_reuse = true
    begin
      client.get("/").body.should eq "ok"
      expect_raises(Amber::HTTP2::Client::ConnectionLostError, "The server closed the HTTP/1.1 connection before it answered") { client.post("/charge", body: "amount=100") }
      server.accepted_count.get.should eq 1
      server.list_of_requests_seen.should eq ["GET", "POST amount=100"]
    ensure
      client.close
      server.close
    end
  end

  it "does not retry a DELETE once its head was written (does_not_retry_a_delete_once_its_head_was_written)" do
    server = closing_after_reading_the_second_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, max_retries: 1)
    client.should_replay_rewindable_bodies_after_stale_reuse = true
    begin
      client.get("/").body.should eq "ok"
      expect_raises(Amber::HTTP2::Client::ConnectionLostError, "The server closed the HTTP/1.1 connection before it answered") { client.delete("/order/42") }
      server.accepted_count.get.should eq 1
      server.list_of_requests_seen.should eq ["GET", "DELETE"]
    ensure
      client.close
      server.close
    end
  end

  it "retries a POST with an idempotency key, rewinding its body (retries_a_post_with_an_idempotency_key)" do
    server = closing_after_reading_the_second_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, max_retries: 1)
    client.should_replay_rewindable_bodies_after_stale_reuse = true
    begin
      client.get("/").body.should eq "ok"
      client.post("/charge", HTTP::Headers{"Idempotency-Key" => "order-42"}, body: "amount=100").body.should eq "ok"
      server.accepted_count.get.should eq 2
      server.list_of_requests_seen.should eq ["GET", "POST amount=100", "POST amount=100"]
    ensure
      client.close
      server.close
    end
  end

  it "does not send a body again unless told it may (should_replay_rewindable_bodies_after_stale_reuse)" do
    server = closing_after_reading_the_second_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, max_retries: 1)
    begin
      client.should_replay_rewindable_bodies_after_stale_reuse?.should be_false
      client.get("/").body.should eq "ok"
      expect_raises(Amber::HTTP2::Client::ConnectionLostError, "The server closed the HTTP/1.1 connection before it answered") do
        client.post("/charge", HTTP::Headers{"Idempotency-Key" => "order-42"}, body: "amount=100")
      end
      server.list_of_requests_seen.should eq ["GET", "POST amount=100"]
    ensure
      client.close
      server.close
    end
  end

  it "retries a POST when no byte of it was accepted (retries_a_post_when_no_byte_of_it_was_accepted)" do
    server = answering_every_request
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, max_retries: 1)
    client.should_replay_rewindable_bodies_after_stale_reuse = true
    begin
      client.get("/").body.should eq "ok"
      # The idle connection still looks healthy to the probe (nothing to
      # read), but its first write fails with EPIPE: no byte reaches the
      # server.
      client.spec_list_of_idle_tcp_sockets.each(&.close_write)
      client.post("/charge", body: "amount=100").body.should eq "ok"
      server.accepted_count.get.should eq 2
      server.list_of_requests_seen.should eq ["GET", "POST amount=100"]
    ensure
      client.close
      server.close
    end
  end

  it "does not retry a GET after a timeout (does_not_retry_a_get_after_a_timeout)" do
    server = ScriptedHTTP1Server.new do |socket, _index, scripted|
      scripted.read_request(socket)
      scripted.answer_ok(socket)
      scripted.read_request(socket)
      sleep 2.seconds
    end
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, read_timeout: 300.milliseconds, max_retries: 1)
    begin
      client.get("/").body.should eq "ok"
      expect_raises(Amber::HTTP2::Client::TimeoutError, "No HTTP/1.1 response bytes arrived within the read timeout of 00:00:00.300000000") { client.get("/") }
      server.accepted_count.get.should eq 1
      server.list_of_requests_seen.should eq ["GET", "GET"]
    ensure
      client.close
      server.close
    end
  end

  it "does not retry a failure on a fresh connection (does_not_retry_a_failure_on_a_fresh_connection)" do
    server = ScriptedHTTP1Server.new do |socket, _index, scripted|
      scripted.read_request(socket)
    end
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, max_retries: 3)
    begin
      expect_raises(Amber::HTTP2::Client::ConnectionLostError, "The server closed the HTTP/1.1 connection before it answered") { client.get("/") }
      server.accepted_count.get.should eq 1
      server.list_of_requests_seen.should eq ["GET"]
    ensure
      client.close
      server.close
    end
  end

  it "closes the session on a malformed response head" do
    server = ScriptedHTTP1Server.new do |socket, index, scripted|
      while scripted.read_request(socket)
        if index == 0
          socket << "HTTP/1.1 2x0 OK\r\nContent-Length: 2\r\n\r\nok"
          socket.flush
        else
          scripted.answer_ok(socket)
        end
      end
    end
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
    begin
      expect_raises(Amber::HTTP2::Client::InvalidResponseError, %(The HTTP/1.1 status code is invalid: "2x0")) { client.get("/") }
      client.get("/").body.should eq "ok"
      server.accepted_count.get.should eq 2
    ensure
      client.close
      server.close
    end
  end
end

describe Amber::HTTP2::Client::UpstreamSocket do
  it "counts request bytes below the write buffer (counts_request_bytes_below_the_write_buffer)" do
    server = TCPServer.new("127.0.0.1", 0)
    socket = Amber::HTTP2::Client::UpstreamSocket.new("127.0.0.1", server.local_address.port)
    peer = server.accept
    begin
      socket.sync = false
      socket << "x" * 100
      socket.count_of_bytes_written.should eq 0
      socket.flush
      socket.count_of_bytes_written.should eq 100
      peer.read_fully(Bytes.new(100))
    ensure
      socket.close
      peer.close
      server.close
    end
  end

  it "counts a single write larger than the write buffer, which skips the buffer" do
    server = TCPServer.new("127.0.0.1", 0)
    socket = Amber::HTTP2::Client::UpstreamSocket.new("127.0.0.1", server.local_address.port)
    peer = server.accept
    begin
      socket.sync = false
      has_read_all = Channel(Nil).new(1)
      spawn do
        peer.read_fully(Bytes.new(200_000))
        has_read_all.send(nil)
      end
      socket.write(Bytes.new(200_000, 7_u8))
      socket.flush
      has_read_all.receive
      socket.count_of_bytes_written.should eq 200_000
    ensure
      socket.close
      peer.close
      server.close
    end
  end

  it "counts every write when the socket is unbuffered (sync = true)" do
    server = TCPServer.new("127.0.0.1", 0)
    socket = Amber::HTTP2::Client::UpstreamSocket.new("127.0.0.1", server.local_address.port)
    peer = server.accept
    begin
      socket.sync = true
      socket << "abc"
      socket.count_of_bytes_written.should eq 3
      socket << "defg"
      socket.count_of_bytes_written.should eq 7
      peer.read_fully(Bytes.new(7))
    ensure
      socket.close
      peer.close
      server.close
    end
  end

  it "reports buffered bytes without filling the buffer, and probes the receive queue without waiting" do
    server = TCPServer.new("127.0.0.1", 0)
    socket = Amber::HTTP2::Client::UpstreamSocket.new("127.0.0.1", server.local_address.port)
    peer = server.accept
    begin
      socket.count_of_buffered_bytes.should eq 0
      socket.probe_receive_queue.should eq Amber::HTTP2::Client::ReceiveQueueState::Empty

      peer << "ab"
      peer.flush
      sleep 50.milliseconds
      socket.probe_receive_queue.should eq Amber::HTTP2::Client::ReceiveQueueState::HoldsBytes
      socket.read_byte.should eq 'a'.ord
      socket.count_of_buffered_bytes.should eq 1

      socket.read_byte
      peer.close
      sleep 50.milliseconds
      socket.probe_receive_queue.should eq Amber::HTTP2::Client::ReceiveQueueState::PeerClosed
    ensure
      socket.close
      server.close
    end
  end
end
