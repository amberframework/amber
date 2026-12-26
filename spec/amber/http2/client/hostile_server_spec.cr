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

# A response header block of exactly *bytesize* bytes: `:status 200` and one
# literal field `x` whose value fills the rest.
private def response_block_of(bytesize : UInt32) : Bytes
  # 0x88, the literal marker, the name's length and byte, and a length
  # prefix of four bytes leave this much for the value.
  value_bytesize = bytesize - 8_u32
  io = IO::Memory.new
  io.write(Bytes[0x88, 0x00, 0x01, 0x78, 0x7f])
  rest = value_bytesize - 127_u32
  while rest >= 128_u32
    io.write_byte((rest % 128_u32 + 128_u32).to_u8)
    rest //= 128_u32
  end
  io.write_byte(rest.to_u8)
  value_bytesize.times { io.write_byte(0x61_u8) }
  io.to_slice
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

# The header block the client sends for an extended CONNECT opened with
# *headers*, as a peer that allows extended CONNECT decodes it.
private def extended_connect_fields(headers : HTTP::Headers) : Array(HPACK::Header)
  observed = Channel(Array(HPACK::Header)).new(1)
  server = HTTP2HostileServer.new do |peer, _index|
    peer.send_settings([H2::Setting.new(H2::SettingId::EnableConnectProtocol, 1_u32)])
    while frame = peer.next_frame
      if frame.is_a?(H2::HeadersFrame)
        peer.take_request(frame)
        observed.send(peer.open_request_headers(frame.stream_id.to_i) || [] of HPACK::Header)
        peer.respond(frame.stream_id.to_i, body: "\x88\x00")
      else
        peer.take_request(frame)
      end
    end
  end
  client = h2c_client(server.port)
  begin
    session = client.open_websocket("/ws", headers)
    session.receive?.should be_nil
    observed.receive
  ensure
    client.close
    server.close
  end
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
    error = expect_raises(Amber::HTTP2::Client::StreamRefusedError, /\AHTTP\/2 stream 5 was reset with RefusedStream\z/) { client.get("/always_refused") }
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
    error = expect_raises(Amber::HTTP2::Client::StreamResetError, /\AHTTP\/2 stream 1 was reset with InternalError\z/) { client.get("/reset") }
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
    error = expect_raises(Amber::HTTP2::Client::Error, /\AHTTP\/2 (stream 1 was reset with EnhanceYourCalm|connection error EnhanceYourCalm: .+)\z/) { client.get("/bomb") }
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

describe "HTTP/2 client retry and PING boundaries" do
  # RFC 9113 §8.7. The initial request is separate from the retry budget.
  it "returns the fourth response after three refusals" do
    count = Atomic(UInt8).new(0_u8)
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings
      while request = peer.next_request
        if count.add(1_u8) < 3
          peer.reset(request.stream_id, H2::ErrorCode::RefusedStream)
        else
          peer.respond(request.stream_id, body: "accepted")
        end
      end
    end
    client = h2c_client(server.port)
    begin
      client.max_retries = 3
      response = client.get("/retry")
      response.was_retried?.should be_true
      response.body.should eq "accepted"
      count.get.should eq 4
    ensure
      client.close
      server.close
    end
  end

  {0_u8, 3_u8}.each do |retries|
    it "ends after #{retries + 1} refusals with #{retries} retries" do
      count = Atomic(UInt8).new(0_u8)
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        while request = peer.next_request
          count.add(1_u8)
          peer.reset(request.stream_id, H2::ErrorCode::RefusedStream)
        end
      end
      client = h2c_client(server.port)
      begin
        client.max_retries = retries.to_i
        message = "HTTP/2 stream #{1 + 2 * retries} was reset with RefusedStream"
        error = expect_raises(Amber::HTTP2::Client::StreamRefusedError) { client.get("/retry") }
        error.message.should eq message
        error.error_code.should eq H2::ErrorCode::RefusedStream
        count.get.should eq retries + 1
      ensure
        client.close
        server.close
      end
    end
  end

  # RFC 9113 §6.7. The client checks liveness after one second of silence.
  # Each 300 ms wait has more than twice its length to spare against the
  # deadline it runs under, so a loaded runner cannot push it past.
  it "allows a 300 ms wait inside the read and PING deadlines" do
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings
      if request = peer.next_request
        sleep 300.milliseconds
        peer.respond(request.stream_id, body: "first")
      end
      if request = peer.next_request
        while frame = peer.next_frame
          if frame.is_a?(H2::PingFrame)
            sleep 300.milliseconds
            peer.write_frame(H2::PingFrame.new(frame.opaque_data, ack: true))
            peer.respond(request.stream_id, body: "after ACK")
            break
          end
        end
      end
      answer_every_request(peer)
    end
    client = h2c_client(server.port)
    begin
      client.ping_timeout = 1.second
      client.read_timeout = 1.second
      client.get("/first").body.should eq "first"
      # The second answer comes after a second of silence, the PING, and
      # the 300 ms wait: 1.3 s against a 3 s read deadline.
      client.read_timeout = 3.seconds
      client.get("/second").body.should eq "after ACK"
    ensure
      client.close
      server.close
    end
  end

  it "times out after a missing PING acknowledgment" do
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings
      while peer.next_frame
      end
    end
    client = h2c_client(server.port)
    begin
      client.ping_timeout = 500.milliseconds
      message = "The server did not acknowledge a PING within #{client.ping_timeout}"
      error = expect_raises(Amber::HTTP2::Client::TimeoutError) { client.get("/silent") }
      error.message.should eq message
    ensure
      client.close
      server.close
    end
  end
end

describe "HTTP/2 client field limits" do
  it "forwards only te trailers and uses Host as the authority (§8.2.2)" do
    observed = Channel(Array(HPACK::Header)).new(2)
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings
      while request = peer.next_request
        observed.send(request.list_of_headers)
        peer.respond(request.stream_id)
      end
    end
    client = h2c_client(server.port)
    begin
      headers = HTTP::Headers{"Host" => "example.test", "TE" => "trailers"}
      client.get("/valid", headers).status_code.should eq 200
      accepted = observed.receive
      accepted.find { |field| field.name == ":authority" }.try(&.value).should eq "example.test"
      accepted.find { |field| field.name == "te" }.try(&.value).should eq "trailers"
      accepted.find { |field| field.name == "host" }.should be_nil
      dropped = HTTP::Headers{"TE" => "gzip", "Connection" => "close", "Transfer-Encoding" => "chunked"}
      client.get("/drop", dropped).status_code.should eq 200
      sent = observed.receive
      {"te", "connection", "transfer-encoding"}.each do |field_name|
        sent.find { |field| field.name == field_name }.should be_nil
      end
    ensure
      client.close
      server.close
    end
  end

  # RFC 9113 §8.2.2: `te` carries only `trailers`; RFC 9110 §5.6.1 makes it
  # a list compared by coding name in any case.
  context "at the boundary: a TE list that names trailers" do
    {
      HTTP::Headers{"TE" => "trailers"}, HTTP::Headers{"TE" => "Trailers"}, HTTP::Headers{"TE" => "TRAILERS"},
      HTTP::Headers{"TE" => "trailers, deflate"}, HTTP::Headers{"TE" => "deflate;q=0.5, trailers"}, HTTP::Headers{"TE" => " , trailers ,"},
      HTTP::Headers{"TE" => "trailers", "Connection" => "TE"}, HTTP::Headers{"TE" => "Trailers, deflate", "Connection" => "close, te"},
    }.each do |request_headers|
      it "sends te: trailers once for #{request_headers.to_a.inspect}" do
        observed = Channel(Array(HPACK::Header)).new(1)
        server = HTTP2HostileServer.new do |peer, _index|
          peer.send_settings
          while request = peer.next_request
            observed.send(request.list_of_headers)
            peer.respond(request.stream_id)
          end
        end
        client = h2c_client(server.port)
        begin
          client.get("/te", request_headers).status_code.should eq 200
          observed.receive.select { |field| field.name == "te" }.map(&.value).should eq ["trailers"]
        ensure
          client.close
          server.close
        end
      end
    end
  end

  context "just past the boundary: a TE list without the trailers coding" do
    {"deflate", "trailersx", "x-trailers", "deflate;x=\"trailers\"", "trailers;x=\"a"}.each do |value|
      it "sends no te for #{value.inspect}" do
        observed = Channel(Array(HPACK::Header)).new(1)
        server = HTTP2HostileServer.new do |peer, _index|
          peer.send_settings
          while request = peer.next_request
            observed.send(request.list_of_headers)
            peer.respond(request.stream_id)
          end
        end
        client = h2c_client(server.port)
        begin
          client.get("/te", HTTP::Headers{"TE" => value}).status_code.should eq 200
          observed.receive.find { |field| field.name == "te" }.should be_nil
        ensure
          client.close
          server.close
        end
      end
    end
  end

  # RFC 9110 §7.6.1: a field named in `Connection` is connection-specific.
  {"X-Hop", "close, x-HOP", "\tx-hop ,keep-alive"}.each do |connection|
    it "drops the field #{connection.inspect} names and keeps the others (§8.2.2)" do
      observed = Channel(Array(HPACK::Header)).new(1)
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        while request = peer.next_request
          observed.send(request.list_of_headers)
          peer.respond(request.stream_id)
        end
      end
      client = h2c_client(server.port)
      begin
        headers = HTTP::Headers{"Connection" => connection, "X-Hop" => "hop", "X-Hop-Not" => "kept"}
        client.get("/named", headers).status_code.should eq 200
        sent = observed.receive
        sent.find { |field| field.name == "x-hop" }.should be_nil
        sent.find { |field| field.name == "x-hop-not" }.try(&.value).should eq "kept"
      ensure
        client.close
        server.close
      end
    end
  end

  {"X-Hop-Not", "\"X-Hop\"", "X-Hop;x=1"}.each do |connection|
    it "keeps x-hop when Connection is #{connection.inspect}, which does not name it" do
      observed = Channel(Array(HPACK::Header)).new(1)
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        while request = peer.next_request
          observed.send(request.list_of_headers)
          peer.respond(request.stream_id)
        end
      end
      client = h2c_client(server.port)
      begin
        client.get("/named", HTTP::Headers{"Connection" => connection, "X-Hop" => "hop"}).status_code.should eq 200
        observed.receive.find { |field| field.name == "x-hop" }.try(&.value).should eq "hop"
      ensure
        client.close
        server.close
      end
    end
  end

  {"te" => "gzip", "connection" => "close", "transfer-encoding" => "chunked"}.each do |field_name, value|
    it "drops #{field_name} on its own (§8.2.2)" do
      observed = Channel(Array(HPACK::Header)).new(1)
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        while request = peer.next_request
          observed.send(request.list_of_headers)
          peer.respond(request.stream_id)
        end
      end
      client = h2c_client(server.port)
      begin
        client.get("/drop/#{field_name}", HTTP::Headers{field_name => value}).status_code.should eq 200
        observed.receive.find { |field| field.name == field_name }.should be_nil
      ensure
        client.close
        server.close
      end
    end
  end

  it "accepts exactly 65,536 header-list bytes and refuses the next byte (§10.5.1)" do
    recovered_on = Channel(UInt32).new(1)
    server = HTTP2HostileServer.new do |peer, index|
      peer.send_settings
      while request = peer.next_request
        # :status 200 costs 42 and x costs 33 before its value.
        fields = [HPACK::Header.new(":status", "200")]
        recovered_on.send(index.to_u32) if request.path == "/after"
        case request.path
        when "/edge"
          fields << HPACK::Header.new("x", "a" * 65_461)
        when "/past"
          fields << HPACK::Header.new("x", "a" * 65_462)
        end
        peer.respond_with_header_list(request.stream_id, fields)
      end
    end
    client = h2c_client(server.port)
    begin
      client.get("/status").status_code.should eq 200
      client.get("/edge").headers["x"].bytesize.should eq 65_461
      error = expect_raises(Amber::HTTP2::Client::StreamResetError) do
        client.get("/past")
      end
      error.message.should eq "HTTP/2 stream 5 was reset with EnhanceYourCalm"
      error.error_code.should eq H2::ErrorCode::EnhanceYourCalm
      client.get("/after").status_code.should eq 200
      select
      when peer_index = recovered_on.receive
        peer_index.should eq 0_u32
      when timeout(5.seconds)
        fail "missing the recovery request on the original HTTP/2 peer"
      end
      server.connection_count.get.should eq 1
    ensure
      client.close
      server.close
    end
  end
end

describe "RFC 9113 §5.1.2 client stream admission" do
  it "holds request 101 until the first of 100 streams finishes before SETTINGS" do
    full = Channel(Nil).new(1)
    release = Channel(Nil).new(1)
    server = HTTP2HostileServer.new do |peer, _index|
      # Withhold both server SETTINGS and its ACK until 100 requests have
      # arrived. A SETTINGS ACK alone cannot be the server's first frame.
      requests = [] of HTTP2HostileServer::Request
      while frame = peer.next_frame
        next if frame.is_a?(H2::SettingsFrame)
        if request = peer.take_request(frame)
          requests << request
          break if requests.size == 100
        end
      end
      full.send(nil)
      release.receive
      peer.send_settings([H2::Setting.new(H2::SettingId::MaxConcurrentStreams, 100_u32)])
      peer.write_frame(H2::SettingsFrame.new(ack: true))
      requests.each { |request| peer.respond(request.stream_id, body: "ok #{request.path}") }
      answer_every_request(peer)
    end
    client = h2c_client(server.port)
    replies = Channel(Array(String)).new(1)
    begin
      spawn(name: "101 requests before peer settings") { replies.send(get_concurrently(client, 101)) }
      select
      when full.receive
      when timeout(5.seconds)
        fail "the server never received 100 request headers"
      end
      connection = client.@connection_lock.synchronize { client.@connection } || fail("missing client connection")
      deadline = Time.instant + 3.seconds
      until connection.@lock.synchronize { connection.@list_of_slot_waiters.size == 1 }
        fail "request 101 did not wait for a slot" if Time.instant > deadline
        sleep 1.millisecond
      end
      connection.@lock.synchronize { connection.@core.open_stream_count }.should eq 100
      connection.@lock.synchronize { connection.@core.peer_max_concurrent_streams }.should be_nil
      release.send(nil)
      replies.receive.should eq (1..101).map { |number| "ok /#{number}" }
      connection.@lock.synchronize { connection.@list_of_slot_waiters.empty? }.should be_true
      connection.@lock.synchronize { connection.@core.open_stream_count }.should eq 0
    ensure
      select
      when release.send(nil)
      else
      end
      client.close
      server.close
    end
  end

  it "removes a timed-out waiter at a peer limit of zero" do
    server = HTTP2HostileServer.new do |peer, _index|
      # The first request has already left the client when the limit
      # becomes zero. The next one must wait without opening a stream.
      while frame = peer.next_frame
        next if frame.is_a?(H2::SettingsFrame)
        if request = peer.take_request(frame)
          peer.send_settings([H2::Setting.new(H2::SettingId::MaxConcurrentStreams, 0_u32)])
          peer.write_frame(H2::SettingsFrame.new(ack: true))
          peer.respond(request.stream_id, body: "first")
          break
        end
      end
      answer_every_request(peer)
    end
    client = h2c_client(server.port)
    begin
      client.get("/first").body.should eq "first"
      connection = client.@connection_lock.synchronize { client.@connection } || fail("missing client connection")
      connection.@lock.synchronize { connection.@core.peer_max_concurrent_streams }.should eq 0
      client.read_timeout = 200.milliseconds
      message = "No HTTP/2 stream became free within the read timeout of #{client.read_timeout}"
      connection.@lock.synchronize { connection.@list_of_slot_waiters.empty? }.should be_true
      connection.@lock.synchronize { connection.@core.open_stream_count }.should eq 0
      result = Channel(Exception).new(1)
      started = Time.instant
      spawn(name: "GET with no HTTP/2 stream slots") do
        begin
          client.get("/wait")
          result.send(Exception.new("a zero stream limit allowed the request"))
        rescue error
          result.send(error)
        end
      end
      until connection.@lock.synchronize { connection.@list_of_slot_waiters.size == 1 }
        select
        when early = result.receive
          fail "request finished before registering a waiter: #{early.message}"
        else
          fail "no stream waiter registered" if Time.instant - started >= client.read_timeout
          sleep 1.millisecond
        end
      end
      connection.@lock.synchronize { connection.@core.open_stream_count }.should eq 0
      select
      when early = result.receive
        fail "request finished before the read deadline: #{early.message}"
      when timeout(50.milliseconds)
        connection.@lock.synchronize { connection.@list_of_slot_waiters.size }.should eq 1
      end
      error = select
      when outcome = result.receive
        outcome
      when timeout(1.second)
        fail "the zero-stream waiter missed its read deadline"
      end
      elapsed = Time.instant - started
      elapsed.should be >= 190.milliseconds
      elapsed.should be < 1.second
      error.should be_a(Amber::HTTP2::Client::TimeoutError)
      error.message.should eq message
      connection.@lock.synchronize { connection.@list_of_slot_waiters.empty? }.should be_true
      connection.@lock.synchronize { connection.@core.open_stream_count }.should eq 0
    ensure
      client.close
      server.close
    end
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

  it "leaves a field named in Connection out of the extended CONNECT (RFC 9113 §8.2.2)" do
    sent = extended_connect_fields(HTTP::Headers{"Connection" => "X-Hop", "X-Hop" => "hop", "X-Kept" => "kept"})
    sent.find { |field| field.name == "x-hop" }.should be_nil
    sent.find { |field| field.name == "connection" }.should be_nil
    sent.find { |field| field.name == "x-kept" }.try(&.value).should eq "kept"
  end

  context "at the boundary: the TE of an extended CONNECT names trailers (RFC 9113 §8.2.2)" do
    {
      HTTP::Headers{"TE" => "trailers"}, HTTP::Headers{"TE" => "Trailers, deflate"}, HTTP::Headers{"TE" => "deflate;q=0.5, TRAILERS"},
      HTTP::Headers{"TE" => "trailers", "Connection" => "TE"},
    }.each do |request_headers|
      it "sends one te: trailers for #{request_headers.to_a.inspect}" do
        sent = extended_connect_fields(request_headers)
        sent.select { |field| field.name == "te" }.map(&.value).should eq ["trailers"]
      end
    end
  end

  context "just past the boundary: the TE of an extended CONNECT does not name trailers" do
    {"gzip", "trailersx", "deflate;x=\"trailers\""}.each do |te|
      it "sends no te for TE #{te.inspect}" do
        sent = extended_connect_fields(HTTP::Headers{"TE" => te})
        sent.any? { |field| field.name == "te" }.should be_false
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

# Extended CONNECT keeps its request open. Read HEADERS directly, then
# answer the first excess attempt so a retry regression terminates.
private def refusing_websocket_peer(refusals : UInt8, &record_attempt : -> UInt8) : HTTP2HostileServer
  HTTP2HostileServer.new do |peer, _index|
    peer.send_settings([H2::Setting.new(H2::SettingId::EnableConnectProtocol, 1_u32)])
    while frame = peer.next_frame
      if frame.is_a?(H2::HeadersFrame)
        if record_attempt.call < refusals
          peer.reset(frame.stream_id.to_i, H2::ErrorCode::RefusedStream)
        else
          peer.respond(frame.stream_id.to_i, body: "\x88\x00")
        end
      else
        peer.take_request(frame)
      end
    end
  end
end

# Exercise the same decision as both transports at the last legal retry
# without making two billion requests. Only the spec exposes the seam.
class Amber::HTTP2::Client
  # Checks the next attempt against the configured retry budget.
  def next_retry_for_spec(attempt : UInt32) : UInt32?
    next_retry(attempt, max_retries)
  end
end

describe "HTTP/2 client retry budgets at the transport boundary" do
  context "at the boundary: the last legal retry" do
    it "uses the final retry and stops on the next refusal" do
      client = Amber::HTTP2::Client.new("localhost", max_retries: Int32::MAX)
      begin
        client.next_retry_for_spec(2_147_483_646_u32).should eq 2_147_483_647_u32
        client.next_retry_for_spec(2_147_483_647_u32).should be_nil
      ensure
        client.close
      end
    end
  end

  {0, 3, Int32::MAX}.each do |budget|
    it "opens a WebSocket after #{budget == 0 ? 0 : 3} refusals with a budget of #{budget}" do
      refusals = budget == 0 ? 0_u8 : 3_u8
      count = Atomic(UInt8).new(0_u8)
      server = refusing_websocket_peer(refusals) { count.add(1_u8) }
      client = h2c_client(server.port)
      begin
        client.max_retries = budget
        count.get.should eq 0
        session = client.open_websocket("/ws")
        session.receive?.should be_nil
        count.get.should eq refusals + 1
        server.connection_count.get.should eq 1
      ensure
        client.close
        server.close
      end
    end
  end

  {0_u8, 3_u8}.each do |budget|
    it "returns the last WebSocket refusal after exactly #{budget} retries" do
      count = Atomic(UInt8).new(0_u8)
      server = refusing_websocket_peer(budget + 1_u8) { count.add(1_u8) }
      client = h2c_client(server.port)
      begin
        client.max_retries = budget.to_i
        count.get.should eq 0
        error = expect_raises(Amber::HTTP2::Client::StreamRefusedError) { client.open_websocket("/ws") }
        error.message.should eq "HTTP/2 stream #{1 + 2 * budget} was reset with RefusedStream"
        error.error_code.should eq H2::ErrorCode::RefusedStream
        count.get.should eq budget + 1
        server.connection_count.get.should eq 1
      ensure
        client.close
        server.close
      end
    end
  end
end

# Answers each extended CONNECT with *status* and every other request with
# its path, on a connection that allows extended CONNECT.
private def websocket_peer_answering(status : UInt16) : HTTP2HostileServer
  HTTP2HostileServer.new do |peer, _index|
    peer.send_settings([H2::Setting.new(H2::SettingId::EnableConnectProtocol, 1_u32)])
    while frame = peer.next_frame
      request = peer.take_request(frame)
      # The DATA frame that ends a tunnel completes its request too; its
      # HEADERS frame has been answered already.
      next unless frame.is_a?(H2::HeadersFrame)
      if request
        peer.respond(request.stream_id, body: "ok #{request.path}")
      else
        # An accepted tunnel gets a WebSocket close frame.
        peer.respond(frame.stream_id.to_i, status.to_i, body: status < 300 ? "\x88\x00" : "")
      end
    end
  end
end

describe "RFC 8441 sections 4 and 5, the extended CONNECT of a WebSocket" do
  it "sends the five pseudo-fields and version 13, and leaves out the caller's Sec-WebSocket-Key" do
    sent = extended_connect_fields(HTTP::Headers{"Host" => "example.test", "Sec-WebSocket-Key" => "dGhlIHNhbXBsZSBub25jZQ=="})
    sent.map { |field| {field.name, field.value} }.should eq [
      {":method", "CONNECT"}, {":protocol", "websocket"}, {":scheme", "http"}, {":authority", "example.test"},
      {":path", "/ws"}, {"sec-websocket-version", "13"},
    ]
  end

  context "at the boundary: the first and last success status" do
    {200_u16, 299_u16}.each do |status|
      it "opens a session on #{status}, then serves a GET on the same connection" do
        server = websocket_peer_answering(status)
        client = h2c_client(server.port)
        begin
          session = client.open_websocket("/ws")
          session.receive?.should be_nil
          client.get("/after").body.should eq "ok /after"
          server.connection_count.get.should eq 1
        ensure
          client.close
          server.close
        end
      end
    end
  end

  context "just past the boundary: status 300" do
    it "raises WebSocketRefusedError in place of a session, then serves a GET on the same connection" do
      server = websocket_peer_answering(300_u16)
      client = h2c_client(server.port)
      begin
        error = expect_raises(Amber::HTTP2::Client::WebSocketRefusedError) { client.open_websocket("/ws") }
        error.message.should eq "The server refused the WebSocket with 300"
        error.status.should eq HTTP::Status::MULTIPLE_CHOICES
        client.get("/after").body.should eq "ok /after"
        server.connection_count.get.should eq 1
      ensure
        client.close
        server.close
      end
    end
  end
end

describe "HTTP/2 client CLIENT limits (RFC 9113 sections 6.5.2 and 10.5)" do
  it "advertises the CLIENT SETTINGS and raises the connection window to 16,777,216 bytes" do
    observed = Channel({Array({H2::SettingId, UInt32}), UInt32}).new(1)
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings
      list_of_settings = [] of {H2::SettingId, UInt32}
      while frame = peer.next_frame
        if frame.is_a?(H2::SettingsFrame) && !frame.ack?
          list_of_settings = frame.list_of_settings.map { |setting| {setting.id, setting.value} }
        elsif frame.is_a?(H2::WindowUpdateFrame) && frame.stream_id == 0
          observed.send({list_of_settings, frame.increment})
        end
        if request = peer.take_request(frame)
          peer.respond(request.stream_id)
        end
      end
    end
    client = h2c_client(server.port)
    begin
      client.get("/").status_code.should eq 200
      list_of_settings, increment = observed.receive
      list_of_settings.sort_by(&.[0].value).should eq [
        {H2::SettingId::EnablePush, 0_u32},
        {H2::SettingId::MaxConcurrentStreams, 100_u32},
        {H2::SettingId::InitialWindowSize, 1_048_576_u32},
        {H2::SettingId::MaxHeaderListSize, 65_536_u32},
      ]
      # 16,777,216 less the 65,535 every connection starts with.
      increment.should eq 16_711_681_u32
    ensure
      client.close
      server.close
    end
  end

  {0_u8, 1_u8}.each do |over|
    it "#{over == 0 ? "accepts" : "refuses"} an HPACK table size update to #{4096 + over}" do
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        if request = peer.next_request
          # A dynamic table size update to 4096 + over, then `:status 200`.
          block = Bytes[0x3f, 0xe1_u8 + over, 0x1f, 0x88]
          peer.write_frame(H2::HeadersFrame.new(request.stream_id.to_u32, block, end_stream: true, end_headers: true))
        end
        while peer.next_frame
        end
      end
      client = h2c_client(server.port)
      begin
        if over == 0
          client.get("/table").status_code.should eq 200
        else
          error = expect_raises(Amber::HTTP2::Client::ProtocolError) { client.get("/table") }
          error.message.should eq "HTTP/2 connection error CompressionError: Dynamic table size update to 4097 is over the advertised maximum 4096"
        end
      ensure
        client.close
        server.close
      end
    end
  end

  { {64_u8, 131_072_u32}, {65_u8, 131_072_u32}, {64_u8, 131_073_u32} }.each do |continuations, bytesize|
    it "handles a response header block of #{bytesize} bytes across #{continuations} continuations" do
      server = HTTP2HostileServer.new do |peer, _index|
        peer.send_settings
        if request = peer.next_request
          stream_id = request.stream_id.to_u32
          block = response_block_of(bytesize)
          peer.write_frame(H2::HeadersFrame.new(stream_id, block[0, 16_384], end_stream: true, end_headers: false))
          64.times do |i|
            start = 16_384 + i * 1_792
            size = i == 63 ? block.size - start : 1_792
            peer.write_frame(H2::ContinuationFrame.new(stream_id, block[start, size], end_headers: i == 63 && continuations == 64))
          end
          peer.write_frame(H2::ContinuationFrame.new(stream_id, Bytes.empty, end_headers: true)) if continuations > 64
        end
        answer_every_request(peer)
      end
      client = h2c_client(server.port)
      begin
        if continuations == 64 && bytesize == 131_072
          # The frames are within the limits; the decoded list is over
          # 65,536 bytes, which ends the stream and keeps the connection.
          error = expect_raises(Amber::HTTP2::Client::StreamResetError) { client.get("/block") }
          error.message.should eq "HTTP/2 stream 1 was reset with EnhanceYourCalm"
          client.get("/next").body.should eq "ok /next"
          server.connection_count.get.should eq 1
        else
          error = expect_raises(Amber::HTTP2::Client::ProtocolError) { client.get("/block") }
          reason = continuations > 64 ? "Header block has more than 64 CONTINUATION frames" : "Header block of 131073 bytes so far is over max_header_block_bytes (131072)"
          error.message.should eq "HTTP/2 connection error EnhanceYourCalm: #{reason}"
        end
      ensure
        client.close
        server.close
      end
    end
  end

  it "accepts 200 stream resets in a window and ends the connection at the 201st" do
    goaways = Channel({H2::ErrorCode?, String}).new(1)
    server = HTTP2HostileServer.new do |peer, _index|
      peer.send_settings
      while frame = peer.next_frame
        if frame.is_a?(H2::GoawayFrame)
          goaways.send({frame.error_code, String.new(frame.debug_data)})
        elsif request = peer.take_request(frame)
          if request.path == "/reset"
            peer.reset(request.stream_id, H2::ErrorCode::Cancel)
          else
            peer.respond(request.stream_id)
          end
        end
      end
    end
    client = h2c_client(server.port)
    begin
      # Enough answered streams that the count alone decides, not the share
      # of streams that were reset.
      202.times { client.get("/answered").status_code.should eq 200 }
      200.times { expect_raises(Amber::HTTP2::Client::StreamResetError) { client.get("/reset") } }
      client.get("/answered").status_code.should eq 200
      server.connection_count.get.should eq 1
      expect_raises(Amber::HTTP2::Client::StreamResetError) { client.get("/reset") }
      select
      when goaway = goaways.receive
        goaway.should eq({H2::ErrorCode::EnhanceYourCalm, "More than 200 stream resets in a window"})
      when timeout(10.seconds)
        fail "no GOAWAY after the 201st reset"
      end
    ensure
      client.close
      server.close
    end
  end

  {998_u16, 999_u16}.each do |priority_count|
    it "#{priority_count == 998 ? "accepts 1,000" : "refuses 1,001"} control frames in a window" do
      server = HTTP2HostileServer.new do |peer, _index|
        # The SETTINGS frame and the acknowledgment of the client's are two.
        peer.send_settings
        if request = peer.next_request
          priority = H2::PriorityFrame.new(3_u32, H2::Priority.new(0_u32, 15_u8))
          priority_count.times { peer.write_frame(priority) }
          peer.respond(request.stream_id, body: "ok") if priority_count == 998
        end
        while peer.next_frame
        end
      end
      client = h2c_client(server.port)
      begin
        if priority_count == 998
          client.get("/control").body.should eq "ok"
        else
          error = expect_raises(Amber::HTTP2::Client::ProtocolError) { client.get("/control") }
          error.message.should eq "HTTP/2 connection error EnhanceYourCalm: More than 1000 control frames in a window"
        end
      ensure
        client.close
        server.close
      end
    end
  end
end

describe "HTTP/2 client connect and idle timeouts (RFC 9113 section 9.1)" do
  it "keeps a connection with an open stream, closes it once idle and dials again" do
    goaways = Channel(H2::ErrorCode?).new(2)
    server = HTTP2HostileServer.new do |peer, index|
      peer.send_settings
      while frame = peer.next_frame
        if frame.is_a?(H2::GoawayFrame)
          goaways.send(frame.error_code)
        elsif request = peer.take_request(frame)
          # Twice the idle timeout, with the stream open.
          sleep 600.milliseconds if request.path == "/slow"
          peer.respond(request.stream_id, body: "connection #{index}")
        end
      end
    end
    client = h2c_client(server.port)
    begin
      client.idle_timeout = 300.milliseconds
      started_at = Time.instant
      client.get("/slow").body.should eq "connection 0"
      select
      when error_code = goaways.receive
        error_code.should eq H2::ErrorCode::NoError
        # 600 ms with the stream open, then the whole idle timeout.
        (Time.instant - started_at).should be >= 900.milliseconds
      when timeout(10.seconds)
        fail "the idle connection stayed open"
      end
      client.get("/next").body.should eq "connection 1"
    ensure
      client.close
      server.close
    end
  end

  it "raises TimeoutError when the TCP connection takes longer than connect_timeout" do
    # A listener that never accepts stops answering once its queue is full.
    listener = TCPServer.new("127.0.0.1", 0, backlog: 1)
    list_of_queued_sockets = [] of TCPSocket
    port = listener.local_address.port
    client = h2c_client(port)
    begin
      is_full = false
      200.times do
        list_of_queued_sockets << TCPSocket.new("127.0.0.1", port, connect_timeout: 200.milliseconds)
      rescue IO::TimeoutError
        is_full = true
        break
      end
      is_full.should be_true
      client.connect_timeout = 300.milliseconds
      error = expect_raises(Amber::HTTP2::Client::TimeoutError) { client.get("/") }
      error.message.should eq "Connecting to 127.0.0.1:#{port} took longer than #{client.connect_timeout}"
    ensure
      client.close
      list_of_queued_sockets.each(&.close)
      listener.close
    end
  end
end
