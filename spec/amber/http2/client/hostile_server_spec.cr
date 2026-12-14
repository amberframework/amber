require "../../../spec_helper"
require "../../../support/http2_hostile_server"

private alias H2 = ::Mica::HTTP2
private alias HPACK = ::Mica::HPACK

# Answers every request on *peer* with its path, until the client closes.
private def answer_every_request(peer : HTTP2HostileServer::Peer) : Nil
  while request = peer.next_request
    peer.respond(request.stream_id, body: "ok #{request.path}")
  end
end

private def h2c_client(port : Int32) : Amber::HTTP2::Client
  Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true)
end

# Sends GETs for /1 to /*count* at once and returns the bodies in order.
private def get_concurrently(client : Amber::HTTP2::Client, count : Int32) : Array(String)
  results = Channel({Int32, String}).new(count)
  (1..count).each do |number|
    spawn do
      body = begin
        client.get("/#{number}").body
      rescue error : Exception
        "#{error.class}: #{error.message}"
      end
      results.send({number, body})
    end
  end
  Array.new(count) { results.receive }.sort_by!(&.[0]).map(&.[1])
end

describe "Amber::HTTP2::Client against a hostile server" do
  it "replays the requests above a GOAWAY's last stream id on a new connection" do
    server = HTTP2HostileServer.new do |peer, index|
      peer.send_settings
      if index == 0
        # Takes requests until stream 3 has arrived, then refuses every
        # later one with GOAWAY and answers only streams 1 and 3.
        list_of_requests = [] of HTTP2HostileServer::Request
        while request = peer.next_request
          list_of_requests << request
          break if list_of_requests.any? { |each_request| each_request.stream_id == 3 }
        end
        peer.send_goaway(3)
        list_of_requests.each do |request|
          peer.respond(request.stream_id, body: "ok #{request.path} first") if request.stream_id <= 3
        end
        sleep 200.milliseconds
      else
        answer_every_request(peer)
      end
    end
    client = h2c_client(server.port)
    list_of_bodies = get_concurrently(client, 10)
    list_of_bodies.each_with_index do |body, index|
      body.should start_with("ok /#{index + 1}")
    end
    list_of_bodies.count(&.ends_with?("first")).should eq 2
    server.connection_count.get.should eq 2
    client.close
    server.close
  end

  it "replays a request the server answered with REFUSED_STREAM" do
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
    client.post("/refused", body: "replayable").body.should eq "ok /refused"
    request_count.get.should eq 2
    client.close
    server.close
  end

  it "raises StreamRefusedError once the retries run out" do
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings
      while request = peer.next_request
        peer.reset(request.stream_id, H2::ErrorCode::RefusedStream)
      end
    end
    client = h2c_client(server.port)
    client.max_retries = 2
    error = expect_raises(Amber::HTTP2::Client::StreamRefusedError) { client.get("/always_refused") }
    error.error_code.should eq H2::ErrorCode::RefusedStream
    client.close
    server.close
  end

  it "raises StreamResetError for any other reset" do
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings
      while request = peer.next_request
        peer.reset(request.stream_id, H2::ErrorCode::InternalError)
      end
    end
    client = h2c_client(server.port)
    error = expect_raises(Amber::HTTP2::Client::StreamResetError) { client.get("/reset") }
    error.error_code.should eq H2::ErrorCode::InternalError
    client.close
    server.close
  end

  it "fails a request within the PING timeout when the server never acknowledges a PING" do
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings
      # Reads everything and answers nothing.
      while peer.next_frame
      end
    end
    client = h2c_client(server.port)
    client.ping_timeout = 300.milliseconds
    started_at = Time.instant
    expect_raises(Amber::HTTP2::Client::TimeoutError, /PING/) { client.get("/silent") }
    elapsed = Time.instant - started_at
    # A PING after 0.3 s of silence, 0.3 s for its acknowledgment, and room
    # for a loaded machine.
    elapsed.should be < 2.seconds
    elapsed.should be >= 500.milliseconds
    client.close
    server.close
  end

  it "keeps to the server's SETTINGS_MAX_CONCURRENT_STREAMS of 1" do
    violation_count = Atomic(Int32).new(0)
    refused_count = Atomic(Int32).new(0)
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings([H2::Setting.new(H2::SettingId::MaxConcurrentStreams, 1_u32)])
      open_lock = Mutex.new
      open_stream_id = 0
      while frame = peer.next_frame
        request = peer.take_request(frame)
        next unless request
        is_open = open_lock.synchronize { open_stream_id != 0 }
        if is_open
          # Sent while another stream was open: allowed only before the
          # client had applied this peer's SETTINGS.
          violation_count.add(1) if peer.has_settings_acknowledged?
          refused_count.add(1)
          peer.reset(request.stream_id, H2::ErrorCode::RefusedStream)
          next
        end
        open_lock.synchronize { open_stream_id = request.stream_id }
        stream_id = request.stream_id
        path = request.path
        spawn do
          sleep 10.milliseconds
          # The stream counts as closed before its END_STREAM leaves.
          open_lock.synchronize { open_stream_id = 0 }
          peer.respond(stream_id, body: "ok #{path}")
        end
      end
    end
    client = h2c_client(server.port)
    list_of_bodies = get_concurrently(client, 10)
    list_of_bodies.should eq (1..10).map { |number| "ok /#{number}" }
    violation_count.get.should eq 0
    client.close
    server.close
  end

  it "merges trailers into the response headers" do
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings
      while request = peer.next_request
        peer.respond(request.stream_id, body: "with trailers", list_of_fields: [{"content-type", "text/plain"}],
          list_of_trailers: [{"x-checksum", "abc123"}])
      end
    end
    client = h2c_client(server.port)
    response = client.get("/trailers")
    response.body.should eq "with trailers"
    response.headers["Content-Type"].should eq "text/plain"
    response.headers["X-Checksum"].should eq "abc123"
    client.close
    server.close
  end

  it "stops an HPACK bomb at the header list limit, with bounded memory, and stays usable" do
    has_sent_bomb = Atomic(Int32).new(0)
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings
      while request = peer.next_request
        if has_sent_bomb.swap(1) == 0
          # One 3,900-byte field enters the dynamic table, then 100,000
          # one-byte references to it: about 104 KB on the wire that
          # decode to about 390 MB.
          large_value = "b" * 3_900
          list_of_headers = [HPACK::Header.new(":status", "200")]
          100_000.times { list_of_headers << HPACK::Header.new("x-bomb", large_value) }
          peer.respond_with_header_list(request.stream_id, list_of_headers)
        else
          peer.respond(request.stream_id, body: "ok #{request.path}")
        end
      end
    end
    client = h2c_client(server.port)
    GC.collect
    heap_before = GC.stats.heap_size
    error = expect_raises(Amber::HTTP2::Client::Error) { client.get("/bomb") }
    # A stream error (the decoder table is intact) or a connection error.
    error.is_a?(Amber::HTTP2::Client::StreamResetError | Amber::HTTP2::Client::ProtocolError).should be_true
    # The heap may also shrink (the collector returns memory), so the
    # growth is clamped at zero rather than subtracted as UInt64.
    heap_after = GC.stats.heap_size
    heap_growth = heap_after > heap_before ? heap_after - heap_before : 0_u64
    heap_growth.should be < 64_u64 * 1_048_576
    client.get("/after").body.should eq "ok /after"
    client.close
    server.close
  end
end

describe "RFC 8441 section 3, SETTINGS_ENABLE_CONNECT_PROTOCOL" do
  context "at the boundary: the peer advertises 1" do
    {false, true}.each do |repeats_setting|
      it "opens a session when the peer sends 1 #{repeats_setting ? "twice" : "once"}" do
        server = HTTP2HostileServer.new do |peer, _index|
          setting = H2::Setting.new(H2::SettingId::EnableConnectProtocol, 1_u32)
          peer.send_settings([setting])
          peer.send_settings([setting]) if repeats_setting
          while frame = peer.next_frame
            if frame.is_a?(H2::HeadersFrame)
              # A tunnel's request stream stays open during the handshake.
              peer.respond(frame.stream_id.to_i, body: "\x88\x00")
            else
              peer.take_request(frame)
            end
          end
        end
        client = h2c_client(server.port)
        begin
          session = client.open_websocket("/ws")
          session.receive?.should be_nil
          server.connection_count.get.should eq 1
        ensure
          client.close
          server.close
        end
      end
    end
  end

  context "just past the boundary: the peer omits the setting or sends 0" do
    {false, true}.each do |sends_zero|
      it "refuses extended CONNECT with #{sends_zero ? "zero" : "no setting"} and allows a GET" do
        server = HTTP2HostileServer.new do |peer, _index|
          if sends_zero
            peer.send_settings([H2::Setting.new(H2::SettingId::EnableConnectProtocol, 0_u32)])
          else
            peer.send_settings
          end
          answer_every_request(peer)
        end
        client = h2c_client(server.port)
        begin
          error = expect_raises(Amber::HTTP2::Client::ExtendedConnectUnavailableError) { client.open_websocket("/ws") }
          error.message.should eq "127.0.0.1:#{server.port} did not send SETTINGS_ENABLE_CONNECT_PROTOCOL 1"
          client.get("/ordinary").body.should eq "ok /ordinary"
          server.connection_count.get.should eq 1
        ensure
          client.close
          server.close
        end
      end
    end
  end

  context "just past the boundary: the peer retracts or exceeds the setting" do
    {0_u32, 2_u32}.each do |invalid|
      it "rejects 1 followed by #{invalid} with PROTOCOL_ERROR and uses a fresh connection" do
        server = HTTP2HostileServer.new do |peer, index|
          peer.send_settings([H2::Setting.new(H2::SettingId::EnableConnectProtocol, 1_u32)])
          if index == 0
            if peer.next_request
              peer.send_settings([H2::Setting.new(H2::SettingId::EnableConnectProtocol, invalid)])
              while frame = peer.next_frame
                break if frame.is_a?(H2::GoawayFrame)
                peer.take_request(frame)
              end
            end
          else
            answer_every_request(peer)
          end
        end
        client = h2c_client(server.port)
        begin
          error = expect_raises(Amber::HTTP2::Client::ProtocolError) { client.get("/before") }
          error.error_code.should eq H2::ErrorCode::ProtocolError
          detail = invalid == 0 ? "SETTINGS_ENABLE_CONNECT_PROTOCOL went from 1 to 0" : "SETTINGS EnableConnectProtocol of 2, not 0 or 1"
          error.message.should eq "HTTP/2 connection error ProtocolError: #{detail}"
          server.connection_count.get.should eq 1
          client.get("/after").body.should eq "ok /after"
          server.connection_count.get.should eq 2
        ensure
          client.close
          server.close
        end
      end
    end
  end
end
