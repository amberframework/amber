require "log/spec"
require "../../spec_helper"
require "../../support/http2_connection_fiber"
require "../../support/http2_test_client"

# Answers the paths the HTTP/2 specs use.
private class HTTP2SpecHandler
  include HTTP::Handler

  LARGE_CHUNK_BYTESIZE =    16_384
  LARGE_BODY_BYTESIZE  = 1_048_576

  # How many 16 KiB chunks the /large handler has handed to the response.
  getter large_chunks_written = Atomic(Int32).new(0)
  getter slow_started = Atomic(Int32).new(0)
  getter barrier_arrived = Atomic(Int32).new(0)
  property barrier_size = 100
  getter huge_started = Atomic(Int32).new(0)
  getter held_window_started = Channel(Nil).new(1)
  getter held_window_release = Channel(Nil).new(1)
  getter hang_started = Atomic(Int32).new(0)
  getter fail_late_started = Atomic(Int32).new(0)
  getter counted_calls = Atomic(Int32).new(0)
  # The name of the fiber that ran the last /fiber_name request.
  property served_by_fiber_name : String? = nil
  # Set once /reset_after_head saw a flush after its reset raise.
  getter flush_after_reset_raised = Atomic(Int32).new(0)
  # The output a handler wrongly kept after its request (see /keep_output).
  property kept_output : IO? = nil
  # Lets /large_after_drain go once the spec has started the drain.
  getter drain_started = Channel(Nil).new(1)
  # Lets /wait_for_large_written go once /large_after_drain has queued its body.
  getter large_written = Channel(Nil).new(1)

  def call(context : HTTP::Server::Context)
    request = context.request
    response = context.response
    case request.path
    when "/hello", "/"
      response.content_type = "text/plain"
      response.print "hello"
    when "/echo"
      body = request.body.try(&.gets_to_end) || ""
      response.content_type = "text/plain"
      response.headers["X-Method"] = request.method
      response.print "#{request.method} #{body}"
    when "/echo_late"
      # Reads the body only after the client sent all of it in separate
      # reads, so the connection keeps every DATA payload past the next
      # socket read into the buffer Mica lent it from.
      sleep 150.milliseconds
      body = request.body.try(&.gets_to_end) || ""
      response.print "#{request.method} #{body}"
    when "/headers"
      response.print "host=#{request.headers["Host"]?} cookie=#{request.headers["Cookie"]?} remote=#{!request.remote_address.nil?}"
    when "/response-te"
      response.headers["tE"] = request.headers["X-Response-TE"]? || "trailers"
      response.print "ok"
    when "/connection-fields"
      response.headers["X-End-To-End"] = "kept"
      response.headers["Keep-Alive"] = "timeout=5"
      response.headers["CoNNection"] = "keep-alive"
      response.headers["Transfer-Encoding"] = "chunked"
      response.headers["Upgrade"] = "h2c"
      response.headers["Proxy-Connection"] = "close"
      response.headers["TE"] = "trailers"
      response.print "ok"
    when "/connection-named"
      response.headers["Connection"] = request.headers["X-Response-Connection"]
      response.headers["X-Hop"] = "hop"
      response.headers["X-End-To-End"] = "kept"
      response.print "ok"
    when "/request_fields"
      # Each request field as the handler sees it, one name=values line each.
      request.headers.each { |name, list_of_values| response.print "#{name}=#{list_of_values.join("|")}\n" }
    when "/large"
      chunk = Bytes.new(LARGE_CHUNK_BYTESIZE, 'a'.ord.to_u8)
      (LARGE_BODY_BYTESIZE // LARGE_CHUNK_BYTESIZE).times do
        response.write(chunk)
        large_chunks_written.add(1)
      end
    when "/slow"
      slow_started.add(1)
      sleep 300.milliseconds
      response.print "slow done"
    when "/barrier"
      # Answers only once every request of the batch is in a handler at
      # the same time.
      barrier_arrived.add(1)
      deadline = Time.instant + 10.seconds
      while barrier_arrived.get < barrier_size && Time.instant < deadline
        sleep 1.millisecond
      end
      response.print "#{request.query_params["n"]?} saw #{barrier_arrived.get}"
    when "/reset_after_head"
      # A proxy whose upstream failed after the head went out: waits until
      # the sibling /slow is in its handler, sends the head and some body,
      # then resets only this stream.
      deadline = Time.instant + 5.seconds
      while slow_started.get == 0 && Time.instant < deadline
        sleep 1.millisecond
      end
      response.content_type = "text/plain"
      response.print "partial"
      response.flush
      if response.is_a?(Amber::HTTP2::StreamResponse)
        response.reset_stream_with_internal_error
      end
      begin
        response.print "more"
        response.flush
      rescue HTTP::Server::ClientError
        flush_after_reset_raised.add(1)
      end
    when "/empty"
      response.status_code = 204
    when "/fail"
      raise "handler\nfailure"
    when "/huge"
      # 64 MiB, for a client that stops reading.
      huge_started.add(1)
      chunk = Bytes.new(LARGE_CHUNK_BYTESIZE, 'a'.ord.to_u8)
      4096.times { response.write(chunk) }
    when "/large_after_drain"
      # Writes the body only once the drain is on, so the drain's PING
      # leaves before it and the drain ends while the body is still queued.
      select
      when drain_started.receive
      when timeout(5.seconds)
      end
      chunk = Bytes.new(LARGE_CHUNK_BYTESIZE, 'a'.ord.to_u8)
      (LARGE_BODY_BYTESIZE // LARGE_CHUNK_BYTESIZE).times { response.write(chunk) }
      large_written.send(nil)
    when "/wait_for_large_written"
      select
      when large_written.receive
      when timeout(10.seconds)
      end
      response.print "written"
    when "/partial-credit"
      body = request.body || raise "missing POST body"
      pair = Bytes.new(2)
      body.read_fully(pair[0, 1])
      held_window_started.send(nil)
      body.read_fully(pair[1, 1])
      response.write(pair)
    when "/read-window"
      body = request.body || raise "missing POST body"
      body.read_fully(Bytes.new(16_383))
      held_window_started.send(nil)
      held_window_release.receive
      body.read_fully(Bytes.new(1))
      held_window_started.send(nil)
      held_window_release.receive
      response.print "credited"
    when "/hold-window"
      held_window_started.send(nil)
      held_window_release.receive
      response.print "released"
    when "/hang"
      hang_started.add(1)
      sleep 2.seconds
      response.print "hang done"
    when "/fail_late"
      # Raises once the spec has had time to reset the stream.
      fail_late_started.add(1)
      sleep 300.milliseconds
      raise "handler failure after a reset"
    when "/informational"
      response.status_code = 103
    when "/cookie"
      response.cookies << HTTP::Cookie.new("session", "abc")
      response.headers["X-Once"] = "yes"
      response.status_code = 201
      response.print "cookie"
    when "/keep_output"
      # An application bug: the output outlives its request.
      self.kept_output = response.output
      response.print "a"
    when "/status_then_keep_output"
      # respond_with_status resets the response; the output kept afterward
      # is still this request's own.
      response.respond_with_status(:bad_request)
      self.kept_output = response.output
    when "/fiber_name"
      self.served_by_fiber_name = Fiber.current.name
      response.print "served"
    when "/counted"
      counted_calls.add(1)
      response.print "counted"
    else
      response.status_code = 404
      response.print "not found"
    end
  end
end

# Serves *handler* with a `DualProtocolServer` on a loopback port for the
# block, which gets the server, the port and a channel that receives once
# `listen` returns.
#
# With `AMBER_SERVER_REQUEST_SLOTS_ENABLED=true` (the suite's slots-on run)
# the server's responses take their buffers from a poisoned slot pool.
private def serving_http2(handler : HTTP::Handler, config : Amber::Configuration::HTTP2Config = Amber::Configuration::HTTP2Config.new, &)
  pool = nil
  if ENV["AMBER_SERVER_REQUEST_SLOTS_ENABLED"]? == "true"
    pool = Amber::Server::RequestSlotPool.new(64, Amber::Server::RequestSlotPool::DEFAULT_BUFFER_BYTESIZE, poison_on_release: true)
  end
  buffer_bytesize = pool ? pool.buffer_bytesize : Amber::Server::RequestSlotPool::DEFAULT_BUFFER_BYTESIZE
  server = Amber::HTTP2::DualProtocolServer.new(handler, config, pool, buffer_bytesize)
  address = server.bind_tcp("127.0.0.1", 0)
  listen_returned = Channel(Nil).new(1)
  spawn(name: "http2 spec server") do
    server.listen
    listen_returned.send(nil)
  end
  begin
    yield server, address.port, listen_returned
  ensure
    server.close unless server.closed?
  end
end

# Yields the loopback port and starts one `ServeConnection` per socket
# with the given *handler* and *inline_serve_limit*.
private def serving_http2_connections(handler : HTTP::Handler, inline_serve_limit : Time::Span, &)
  listener = TCPServer.new("127.0.0.1", 0)
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  spawn(name: "http2 spec listener") do
    while socket = listener.accept?
      connection = Amber::HTTP2::ServeConnection.new(socket, handler, policy, inline_serve_limit: inline_serve_limit)
      HTTP2ConnectionFiber.start(connection, "http2 spec connection")
    end
  end
  begin
    yield listener.local_address.port
  ensure
    listener.close
  end
end

private def h2c_client(port : Int32, initial_window_size : Int32 = 65_535) : HTTP2TestClient
  socket = TCPSocket.new("127.0.0.1", port)
  socket.tcp_nodelay = true
  HTTP2TestClient.new(socket, initial_window_size)
end

# Opens a stream and gets it reset: by the client's RST_STREAM (Rapid Reset),
# or by the server's own, which a WINDOW_UPDATE past 2^31-1 forces
# (MadeYouReset).
private def reset_a_stream(client : HTTP2TestClient, made_you_reset : Bool) : Nil
  stream_id = client.send_request("POST", "/echo", sends_body_later: true)
  if made_you_reset
    client.write_frame(Mica::HTTP2::WindowUpdateFrame.new(stream_id.to_u32, 0x7fff_ffff_u32))
    client.response(stream_id).reset_code.should eq Mica::HTTP2::ErrorCode::FlowControlError.value
  else
    client.send_reset(stream_id)
  end
end

# Opens an h2c connection that raises its windows to the maximum, asks for
# /huge and then never reads or sends again.
private def stalled_reader(port : Int32) : TCPSocket
  socket = TCPSocket.new("127.0.0.1", port)
  socket.recv_buffer_size = 4096
  list_of_settings = [::Mica::HTTP2::Setting.new(::Mica::HTTP2::SettingId::InitialWindowSize, 2_147_483_647_u32)]
  socket.write(::Mica::HTTP2::PREFACE)
  socket.write(::Mica::HTTP2::SettingsFrame.new(list_of_settings).to_slice(max_frame_size: 16_384))
  socket.write(::Mica::HTTP2::WindowUpdateFrame.new(0_u32, (2_147_483_647 - 65_535).to_u32).to_slice(max_frame_size: 16_384))
  list_of_headers = [::Mica::HPACK::Header.new(":method", "GET"), ::Mica::HPACK::Header.new(":scheme", "http"),
                     ::Mica::HPACK::Header.new(":authority", "localhost"), ::Mica::HPACK::Header.new(":path", "/huge")]
  block = ::Mica::HPACK::Encoder.new.encode(list_of_headers)
  socket.write(::Mica::HTTP2::HeadersFrame.new(1_u32, block, end_stream: true, end_headers: true).to_slice(max_frame_size: 16_384))
  socket.flush
  socket
end

# Keeps the log entries of the HTTP/2 server (why connections closed), for
# a spec's failure message.
private class HTTP2SpecLogBackend < Log::Backend
  @lock = Mutex.new
  @list_of_lines = [] of String

  def initialize
    super(:direct)
  end

  def write(entry : Log::Entry) : Nil
    @lock.synchronize { @list_of_lines << "#{entry.source}: #{entry.message}" }
  end

  def list_of_lines : Array(String)
    @lock.synchronize { @list_of_lines.dup }
  end
end

# Runs the block with the HTTP/2 server's debug log kept in a backend.
private def capturing_http2_log(&)
  backend = HTTP2SpecLogBackend.new
  Log.builder.bind("amber.http2.*", :debug, backend)
  begin
    yield backend
  ensure
    Log.builder.unbind("amber.http2.*", :debug, backend)
  end
end

private def wait_for_initial_http2_settings(client : HTTP2TestClient) : Nil
  select
  when client.settings_received.receive
  when timeout(5.seconds)
    fail "missing the server's initial HTTP/2 SETTINGS"
  end
end

private def http2_config(&) : Amber::Configuration::HTTP2Config
  config = Amber::Configuration::HTTP2Config.new
  yield config
  config
end

# Waits until the block returns true; false after *timeout*.
private def eventually(timeout : Time::Span = 5.seconds, &) : Bool
  deadline = Time.instant + timeout
  until yield
    return false if Time.instant > deadline
    sleep 5.milliseconds
  end
  true
end

private class StampHeaderPipe < Amber::Pipe::Base
  def call(context : HTTP::Server::Context)
    context.response.headers["X-Stamped-By"] = "spec pipe"
    call_next(context)
  end
end

private class HTTP2SpecController < Amber::Controller::Base
  def show : String
    response.content_type = "text/plain"
    "controller saw #{params[:id]}"
  end
end

# Keeps the exact HPACK prefix for GET / independent of the shared routes.
private class HPACKBudgetHandler
  include HTTP::Handler

  # Answers each request that passed the decoder's work limit.
  def call(context : HTTP::Server::Context) : Nil
    context.response.status_code = 404
    context.response.print "not found"
  end
end

# A connection that closes early never signals the SETTINGS channel.
private def wait_for_hpack_settings(client : HTTP2TestClient) : Nil
  select
  when client.settings_received.receive
  when timeout(5.seconds)
    fail "timed out waiting for the server's initial HTTP/2 SETTINGS"
  end
end

# RFC 7541 §7.3. Raise only the list cap so the decoder can reach its work
# limit. At the normal 16 KiB list cap it stops emitting fields first.
private def with_hpack_budget_client(&) : Nil
  config = http2_config { |settings| settings.max_header_list_bytes = 131_072 }
  serving_http2(HPACKBudgetHandler.new, config) do |_server, port|
    client = h2c_client(port)
    begin
      wait_for_hpack_settings(client)
      # GET http://a/ and one literal x with incremental indexing. Entry
      # 62 costs 1 + 2,668 + 32 = 2,701 decoded bytes. The literal's length
      # uses the seven-bit prefix followed by 2,541 in base 128.
      prefix = Bytes[0x82, 0x86, 0x84, 0x01, 0x01, 0x61]
      seed = prefix + Bytes[0x40, 0x01, 0x78, 0x7f, 0xed, 0x13] + Bytes.new(2_668, 0x61_u8)
      seed_id, _ = client.encode_request("GET", "/")
      client.write_frame(Mica::HTTP2::HeadersFrame.new(seed_id.to_u32, seed, end_stream: true, end_headers: true))
      client.response(seed_id).status.should eq 404
      # The prefix costs six encoded bytes and 42 + 43 + 38 + 11 decoded
      # bytes. 38 references cost 38 * 2,702. Together that is 102,816,
      # exactly 100,000 + 64 * 44. Each extra index adds only 64 allowance.
      block = prefix + Bytes.new(38, 0xbe_u8)
      block.size.should eq 44
      yield client, block
    ensure
      client.close
    end
  end
end

describe "Amber's RFC 7541 limits" do
  it "accepts an empty trailing field block after a request" do
    serving_http2(HTTP2SpecHandler.new) do |_server, port|
      client = h2c_client(port)
      begin
        stream_id = client.send_request("POST", "/echo", sends_body_later: true)
        client.write_frame(Mica::HTTP2::HeadersFrame.new(stream_id.to_u32, Bytes.empty, end_stream: true, end_headers: true))
        result = client.response(stream_id)
        result.status.should eq 200
        result.body_text.should eq "POST "
      ensure
        client.close
      end
    end
  end

  context "at the boundary: SETTINGS_HEADER_TABLE_SIZE (RFC 7541 §4.2)" do
    {0_u32, 65_536_u32}.each do |size|
      it "advertises #{size} bytes on the wire" do
        config = http2_config { |settings| settings.header_table_size = size.to_i32 }
        config.validate!
        Amber::HTTP2::ConnectionPolicy.limits_for(config).hpack_limits.max_table_bytes.should eq size
        serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
          client = h2c_client(port)
          begin
            wait_for_hpack_settings(client)
            setting = client.list_of_peer_settings.find { |field| field.id == Mica::HTTP2::SettingId::HeaderTableSize }
            setting.try(&.value).should eq size
          ensure
            client.close
          end
        end
      end
    end
  end

  context "just past the boundary: a table size outside the configured range" do
    {-1, 65_537}.each do |size|
      it "refuses #{size} bytes before opening a listener" do
        config = http2_config { |settings| settings.header_table_size = size }
        message = "Configuration errors:\n  - server.http2.header_table_size must be between 0 and 65536, got #{size}"
        error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
        error.message.should eq message
      end
    end
  end

  context "at the boundary: the last allowed indexed reference (RFC 7541 §7.3)" do
    it "receives the handler's 404 response at the work limit" do
      with_hpack_budget_client do |client, block|
        stream_id, _ = client.encode_request("GET", "/")
        client.write_frame(Mica::HTTP2::HeadersFrame.new(stream_id.to_u32, block, end_stream: true, end_headers: true))
        result = client.response(stream_id)
        result.status.should eq 404
        result.body_text.should eq "not found"
        client.list_of_goaways.should be_empty
      end
    end
  end

  context "just past the boundary: one extra indexed reference" do
    it "receives GOAWAY ENHANCE_YOUR_CALM without an HTTP status" do
      with_hpack_budget_client do |client, block|
        stream_id, _ = client.encode_request("GET", "/")
        client.write_frame(Mica::HTTP2::HeadersFrame.new(stream_id.to_u32, block + Bytes[0xbe], end_stream: true, end_headers: true))
        client.wait_until_closed(5.seconds).should be_true
        client.list_of_goaways.last.error_code.should eq Mica::HTTP2::ErrorCode::EnhanceYourCalm
        client.stream(stream_id).header(":status").should be_nil
      end
    end
  end
end

describe Amber::HTTP2::DualProtocolServer do
  describe "prior-knowledge h2c" do
    it "serves a GET" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        result = client.response(client.send_request("GET", "/hello"))
        result.status.should eq 200
        result.body_text.should eq "hello"
        result.header("content-type").should eq "text/plain"
        result.header("content-length").should eq "5"
        client.close
      end
    end

    it "serves a POST with a body the handler reads" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        body = ("x" * 40_000).to_slice
        result = client.response(client.send_request("POST", "/echo", [{"content-type", "text/plain"}], body: body))
        result.status.should eq 200
        result.header("x-method").should eq "POST"
        result.body_text.should eq "POST #{"x" * 40_000}"
        client.close
      end
    end

    it "gives the handler Host from :authority, joined cookies and the peer address" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        result = client.response(client.send_request("GET", "/headers", [{"cookie", "a=1"}, {"cookie", "b=2"}], authority: "example.test"))
        result.body_text.should eq "host=example.test cookie=a=1; b=2 remote=true"
        client.close
      end
    end

    it "answers a response with no body as one HEADERS frame with END_STREAM" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        result = client.response(client.send_request("GET", "/empty"))
        result.status.should eq 204
        result.has_ended?.should be_true
        result.body.size.should eq 0
        client.close
      end
    end

    it "answers 500 when the handler raises before writing" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        result = client.response(client.send_request("GET", "/fail"))
        result.status.should eq 500
        client.close
      end
    end

    it "logs a line break in the message of that exception as an escape" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        ::Log.capture("*", :error) do |logs|
          client.response(client.send_request("GET", "/fail")).status.should eq 500
          logs.check(:error, "Unhandled exception on HTTP::Handler")
          logs.entry.exception.try(&.message).should eq "handler\\nfailure"
        end
        client.close
      end
    end

    it "runs 100 concurrent streams on one connection" do
      handler = HTTP2SpecHandler.new
      handler.barrier_size = 100
      serving_http2(handler) do |_server, port|
        client = h2c_client(port)
        list_of_stream_ids = (1..100).map { |index| client.send_request("GET", "/barrier?n=#{index}") }
        list_of_stream_ids.each_with_index do |stream_id, index|
          result = client.response(stream_id)
          result.status.should eq 200
          result.body_text.should eq "#{index + 1} saw 100"
        end
        client.close
      end
    end

    it "keeps serving HTTP/1.1 on the same listener" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        h2_client = h2c_client(port)
        h2_client.response(h2_client.send_request("GET", "/hello")).body_text.should eq "hello"

        http1_client = HTTP::Client.new("127.0.0.1", port)
        response = http1_client.get("/hello")
        response.status_code.should eq 200
        response.body.should eq "hello"
        response.version.should eq "HTTP/1.1"
        # Keep-alive: a second request on the same HTTP/1.1 connection.
        http1_client.post("/echo", body: "again").body.should eq "POST again"
        http1_client.close
        h2_client.close
      end
    end

    it "serves HTTP/1.1 when a POST shares the preface's first letter" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        socket = TCPSocket.new("127.0.0.1", port)
        # Arrives in pieces, so the server reads on past its first look.
        socket << "P"
        socket.flush
        sleep 20.milliseconds
        socket << "OST /echo HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4\r\nConnection: close\r\n\r\nbody"
        socket.flush
        response = HTTP::Client::Response.from_io(socket)
        response.body.should eq "POST body"
        socket.close
      end
    end

    it "serves HTTP/2 when the preface arrives in pieces" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        socket = TCPSocket.new("127.0.0.1", port)
        socket.write(::Mica::HTTP2::PREFACE[0, 10])
        socket.flush
        sleep 20.milliseconds
        socket.write(::Mica::HTTP2::PREFACE[10, 14])
        client = HTTP2TestClient.new(socket, sends_preface: false)
        client.write_frame(::Mica::HTTP2::SettingsFrame.new)
        client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
        client.close
      end
    end

    it "treats the preface as HTTP/1.1 when h2c is off" do
      config = http2_config(&.serves_h2c = false)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        socket = TCPSocket.new("127.0.0.1", port)
        socket.write(::Mica::HTTP2::PREFACE)
        socket.flush
        socket.gets.to_s.should start_with("HTTP/1.1 ")
        socket.close
      end
    end

    it "serves only HTTP/1.1 when HTTP/2 is disabled" do
      config = http2_config(&.enabled = false)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        socket = TCPSocket.new("127.0.0.1", port)
        socket.write(::Mica::HTTP2::PREFACE)
        socket.flush
        socket.gets.to_s.should start_with("HTTP/1.1 ")
        socket.close
        HTTP::Client.get("http://127.0.0.1:#{port}/hello").body.should eq "hello"
      end
    end
  end

  describe "#bind_http2_only_tcp" do
    {
      "a preface whose 24th byte is wrong" => "#{String.new(::Mica::HTTP2::PREFACE[0, 23])}\r",
      "an HTTP/1.1 request"                => "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n",
    }.each do |name, opening|
      # RFC 9113 section 3.4 lets a server omit the GOAWAY for an invalid
      # preface, so the close is promised and the frame is not.
      it "serves HTTP/2 and closes #{name}, with PROTOCOL_ERROR on every GOAWAY received (§3.4)" do
        handler = CountHelloRequests.new
        serving_http2_only(handler) do |port|
          expect_hello_after_preface_and_empty_settings(port)
          handler.count_of_requests.get.should eq 1

          refused = http2_client_opening_with(port, opening.to_slice + settings_and_get_hello)
          refused.wait_until_closed(5.seconds).should be_true
          refused.list_of_goaways.reject { |frame| frame.error_code == ::Mica::HTTP2::ErrorCode::ProtocolError }.should be_empty
          handler.count_of_requests.get.should eq 1

          expect_hello_after_preface_and_empty_settings(port)
          handler.count_of_requests.get.should eq 2
        end
      end
    end
  end

  describe "flow control" do
    it "holds a large response back until the client opens its window" do
      handler = HTTP2SpecHandler.new
      serving_http2(handler) do |_server, port|
        client = h2c_client(port)
        client.opens_windows = false
        stream_id = client.send_request("GET", "/large")

        # The client's stream and connection windows are 65,535 bytes.
        eventually { client.received_data_bytesize.get == 65_535 }.should be_true
        sleep 200.milliseconds
        client.received_data_bytesize.get.should eq 65_535
        # The handler waits: what it has written fits the window plus its
        # 32 KiB output buffer and one chunk.
        handler.large_chunks_written.get.should be <= (65_535 + 32_768) // HTTP2SpecHandler::LARGE_CHUNK_BYTESIZE + 1
        client.stream(stream_id).has_ended?.should be_false

        client.send_window_update(stream_id, HTTP2SpecHandler::LARGE_BODY_BYTESIZE)
        client.send_window_update(0, HTTP2SpecHandler::LARGE_BODY_BYTESIZE)
        result = client.response(stream_id)
        result.has_ended?.should be_true
        result.body.size.should eq HTTP2SpecHandler::LARGE_BODY_BYTESIZE
        handler.large_chunks_written.get.should eq HTTP2SpecHandler::LARGE_BODY_BYTESIZE // HTTP2SpecHandler::LARGE_CHUNK_BYTESIZE
        client.close
      end
    end

    it "keeps a request body its handler reads only after later socket reads reused the read buffer" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        stream_id = client.send_request("POST", "/echo_late", sends_body_later: true)
        list_of_parts = ["first ", "second ", "third"]
        list_of_parts.each_with_index do |part, index|
          sleep 30.milliseconds
          client.write_frame(::Mica::HTTP2::DataFrame.new(stream_id.to_u32, part.to_slice, end_stream: index == list_of_parts.size - 1))
        end
        client.response(stream_id).body_text.should eq "POST first second third"
        client.close
      end
    end

    it "takes a request body larger than the stream window" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        # Sent with WINDOW_UPDATEs from the server as the handler reads.
        body = Bytes.new(200_000, 'b'.ord.to_u8)
        stream_id = 0
        spawn(name: "http2 spec large upload") { stream_id = client.send_request("POST", "/echo", body: body) }
        eventually { stream_id != 0 }.should be_true
        result = client.response(stream_id)
        result.status.should eq 200
        result.body.size.should eq "POST ".bytesize + 200_000
        client.close
      end
    end
  end

  describe "#close" do
    it "drains with two GOAWAYs and loses no accepted request" do
      handler = HTTP2SpecHandler.new
      serving_http2(handler) do |server, port, listen_returned|
        client = h2c_client(port)
        client.answers_pings = false
        list_of_stream_ids = (1..5).map { client.send_request("GET", "/slow") }
        eventually { handler.slow_started.get == 5 }.should be_true

        spawn(name: "http2 spec close") { server.close }
        first_goaway = client.goaway_received.receive
        first_goaway.last_stream_id.should eq 0x7fff_ffff
        first_goaway.error_code.should eq ::Mica::HTTP2::ErrorCode::NoError

        # Sent after the first GOAWAY, before the PING that times the
        # round trip comes back: the server still accepts it.
        late_stream_id = client.send_request("GET", "/hello")
        eventually { !client.list_of_unanswered_pings.empty? }.should be_true
        client.list_of_unanswered_pings.each { |opaque| client.answer_ping(opaque) }

        final_goaway = client.goaway_received.receive
        final_goaway.last_stream_id.should eq late_stream_id

        list_of_stream_ids.each do |stream_id|
          result = client.response(stream_id)
          result.status.should eq(200), "stream #{stream_id}: reset #{result.reset_code.inspect}, ended #{result.has_ended?}, " \
                                        "client closed #{client.is_closed?}, GOAWAYs #{client.list_of_goaways.map(&.last_stream_id)}"
          result.body_text.should eq "slow done"
        end
        client.response(late_stream_id).body_text.should eq "hello"

        client.wait_until_closed.should be_true
        select
        when listen_returned.receive
        when timeout(5.seconds)
          fail "listen did not return after the drain"
        end
        server.http2_connection_count.should eq 0
        expect_nothing_listening_on(port.to_u16)
      end
    end

    it "resets requests still open when the drain timeout passes" do
      config = http2_config(&.drain_timeout_seconds = 0.1)
      handler = HTTP2SpecHandler.new
      serving_http2(handler, config) do |server, port, listen_returned|
        client = h2c_client(port)
        stream_id = client.send_request("GET", "/slow")
        eventually { handler.slow_started.get == 1 }.should be_true
        server.close
        select
        when listen_returned.receive
        when timeout(5.seconds)
          fail "listen did not return after the drain timeout"
        end
        client.wait_until_closed.should be_true
        client.stream(stream_id).has_ended?.should be_false
      end
    end

    it "drains the healthy connections when another has ended with an error" do
      config = http2_config(&.ping_timeout_seconds = 30.0)
      handler = HTTP2SpecHandler.new
      serving_http2(handler, config) do |server, port, listen_returned|
        stalled = stalled_reader(port)
        eventually { handler.huge_started.get == 1 }.should be_true
        # A connection WINDOW_UPDATE of 0 is a connection error.
        stalled.write(Bytes[0, 0, 4, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        stalled.flush
        sleep 100.milliseconds

        client = h2c_client(port)
        stream_id = client.send_request("GET", "/slow")
        eventually { handler.slow_started.get == 1 }.should be_true
        server.close
        client.goaway_received.receive.error_code.should eq ::Mica::HTTP2::ErrorCode::NoError
        result = client.response(stream_id)
        result.status.should eq 200
        result.body_text.should eq "slow done"
        select
        when listen_returned.receive
        when timeout(5.seconds)
          fail "listen did not return after the drain"
        end
        eventually { server.http2_connection_count == 0 }.should be_true
        stalled.close
      end
    end

    it "sends the whole body to a client that reads slowly during the drain" do
      capturing_http2_log do |server_log|
        handler = HTTP2SpecHandler.new
        server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new)
        listener = TCPServer.new("127.0.0.1", 0)
        # A small send buffer, which accepted sockets inherit, keeps most of
        # the body in the connection's own queue rather than the kernel's.
        listener.send_buffer_size = 16_384
        server.bind(listener)
        port = listener.local_address.port
        listen_returned = Channel(Nil).new(1)
        spawn(name: "http2 spec server") do
          server.listen
          listen_returned.send(nil)
        end
        begin
          socket = TCPSocket.new("127.0.0.1", port)
          socket.recv_buffer_size = 16_384
          write_lock = Mutex.new
          send_bytes = ->(bytes : Bytes) { write_lock.synchronize { socket.write(bytes); socket.flush } }
          list_of_settings = [::Mica::HTTP2::Setting.new(::Mica::HTTP2::SettingId::InitialWindowSize, 16_777_216_u32)]
          send_bytes.call(::Mica::HTTP2::PREFACE)
          send_bytes.call(::Mica::HTTP2::SettingsFrame.new(list_of_settings).to_slice(max_frame_size: 16_384))
          send_bytes.call(::Mica::HTTP2::WindowUpdateFrame.new(0_u32, 16_777_216_u32).to_slice(max_frame_size: 16_384))
          list_of_headers = [::Mica::HPACK::Header.new(":method", "GET"), ::Mica::HPACK::Header.new(":scheme", "http"),
                             ::Mica::HPACK::Header.new(":authority", "localhost"), ::Mica::HPACK::Header.new(":path", "/large_after_drain")]
          encoder = ::Mica::HPACK::Encoder.new
          send_bytes.call(::Mica::HTTP2::HeadersFrame.new(1_u32, encoder.encode(list_of_headers), end_stream: true, end_headers: true).to_slice(max_frame_size: 16_384))
          # A second request open until the body is queued, so the body goes
          # through the connection's queue and the drain ends while most of it
          # is still there.
          list_of_headers[3] = ::Mica::HPACK::Header.new(":path", "/wait_for_large_written")
          send_bytes.call(::Mica::HTTP2::HeadersFrame.new(3_u32, encoder.encode(list_of_headers), end_stream: true, end_headers: true).to_slice(max_frame_size: 16_384))

          received_bytesize = 0
          has_ended = false
          read_error = nil
          write_error = nil
          list_of_goaways = [] of String
          reader_done = Channel(Nil).new(1)
          spawn(name: "http2 spec slow reader") do
            parser = ::Mica::HTTP2::FrameParser.new(limits: ::Mica::HTTP2::FrameLimits::CLIENT, expect_preface: false)
            buffer = Bytes.new(16_384)
            read_count = 0
            loop do
              count = socket.read(buffer)
              break if count == 0
              # Now and then a PING of its own, as browsers do: bytes that
              # reach the server while it closes.
              read_count += 1
              if read_count % 10 == 0 && write_error.nil?
                begin
                  send_bytes.call(::Mica::HTTP2::PingFrame.new(read_count.to_u64).to_slice(max_frame_size: 16_384))
                rescue error : IO::Error
                  # Recorded; the client goes on reading what the server sent.
                  write_error = "#{error.class}: #{error.message}"
                end
              end
              parser.feed(buffer[0, count]) do |frame|
                if frame.is_a?(::Mica::HTTP2::DataFrame) && frame.stream_id == 1
                  received_bytesize += frame.data.size
                  has_ended = true if frame.end_stream?
                elsif frame.is_a?(::Mica::HTTP2::PingFrame) && !frame.ack? && write_error.nil?
                  begin
                    send_bytes.call(::Mica::HTTP2::PingFrame.new(frame.opaque_data, ack: true).to_slice(max_frame_size: 16_384))
                  rescue error : IO::Error
                    write_error = "#{error.class}: #{error.message}"
                  end
                elsif frame.is_a?(::Mica::HTTP2::GoawayFrame)
                  list_of_goaways << "last stream #{frame.last_stream_id}, #{frame.error_code}"
                end
              end
              # About 320 KB/s: slow, but reading.
              sleep 50.milliseconds
            end
          rescue error : IO::Error
            read_error = "#{error.class}: #{error.message}"
          ensure
            # The client closes once the server has ended, as browsers do.
            socket.close
            reader_done.send(nil)
          end

          sleep 100.milliseconds
          server.close
          handler.drain_started.send(nil)
          select
          when reader_done.receive
          when timeout(30.seconds)
            fail "the slow client did not see the connection end"
          end
          outcome = "received #{received_bytesize} of #{HTTP2SpecHandler::LARGE_BODY_BYTESIZE} bytes, END_STREAM #{has_ended}, " \
                    "read error #{read_error.inspect}, write error #{write_error.inspect}, GOAWAYs #{list_of_goaways}, " \
                    "server log: #{server_log.list_of_lines}"
          received_bytesize.should eq(HTTP2SpecHandler::LARGE_BODY_BYTESIZE), outcome
          has_ended.should be_true, outcome
          read_error.should be_nil, outcome
          select
          when listen_returned.receive
          when timeout(5.seconds)
            fail "listen did not return after the drain"
          end
        ensure
          server.close unless server.closed?
        end
      end
    end

    it "closes a connection whose client stopped reading" do
      config = http2_config do |settings|
        settings.ping_timeout_seconds = 30.0
        settings.drain_timeout_seconds = 0.2
      end
      handler = HTTP2SpecHandler.new
      serving_http2(handler, config) do |server, port, listen_returned|
        stalled = stalled_reader(port)
        eventually { handler.huge_started.get == 1 }.should be_true
        server.close
        select
        when listen_returned.receive
        when timeout(5.seconds)
          fail "listen did not return after the drain timeout"
        end
        eventually { server.http2_connection_count == 0 }.should be_true
        stalled.close
      end
    end
  end

  describe "timeouts" do
    it "closes an idle connection with GOAWAY" do
      config = http2_config(&.idle_timeout_seconds = 0.2)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        client = h2c_client(port)
        client.response(client.send_request("GET", "/hello")).status.should eq 200
        client.wait_until_closed(5.seconds).should be_true
        client.list_of_goaways.last.error_code.should eq ::Mica::HTTP2::ErrorCode::NoError
        client.list_of_goaways.last.last_stream_id.should eq 1
      end
    end

    it "closes a connection that sends no SETTINGS after the preface" do
      config = http2_config(&.preface_timeout_seconds = 0.2)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        socket = TCPSocket.new("127.0.0.1", port)
        socket.write(::Mica::HTTP2::PREFACE)
        socket.flush
        client = HTTP2TestClient.new(socket, sends_preface: false)
        client.wait_until_closed(5.seconds).should be_true
      end
    end

    it "closes a connection whose preface never completes" do
      config = http2_config(&.preface_timeout_seconds = 0.2)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        socket = TCPSocket.new("127.0.0.1", port)
        socket.write(::Mica::HTTP2::PREFACE[0, 5])
        socket.flush
        socket.read_timeout = 5.seconds
        socket.read(Bytes.new(16)).should eq 0
        socket.close
      end
    end

    it "keeps an HTTP/1.1 client whose first request comes after the preface timeout" do
      config = http2_config(&.preface_timeout_seconds = 0.2)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        socket = TCPSocket.new("127.0.0.1", port)
        sleep 500.milliseconds
        socket << "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"
        socket.flush
        socket.read_timeout = 5.seconds
        response = HTTP::Client::Response.from_io(socket)
        response.status_code.should eq 200
        response.body.should eq "hello"
        socket.close
      end
    end

    it "closes a connection whose HEADERS frame stops partway" do
      config = http2_config(&.header_timeout_seconds = 0.3)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        client = h2c_client(port)
        # SETTINGS are exchanged and a request is served first.
        client.response(client.send_request("GET", "/hello")).status.should eq 200
        # A HEADERS frame that announces 100 bytes and sends 1.
        client.write_bytes(Bytes[0, 0, 100, 1, 4, 0, 0, 0, 3, 0x82])
        client.wait_until_closed(3.seconds).should be_true
      end
    end

    it "keeps a connection whose last frame was a complete PRIORITY frame" do
      config = http2_config(&.header_timeout_seconds = 0.2)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        client = h2c_client(port)
        client.response(client.send_request("GET", "/hello")).status.should eq 200
        # PRIORITY on the closed stream 1: a whole frame with no event.
        client.write_bytes(Bytes[0, 0, 5, 2, 0, 0, 0, 0, 1, 0, 0, 0, 0, 15])
        sleep 700.milliseconds
        client.is_closed?.should be_false
        client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
        client.close
      end
    end

    it "closes a connection whose client answers no PING while a request is open" do
      config = http2_config(&.ping_timeout_seconds = 0.3)
      handler = HTTP2SpecHandler.new
      serving_http2(handler, config) do |_server, port|
        client = h2c_client(port)
        client.answers_pings = false
        # The watchdog goes back to sleep toward the idle timeout first.
        client.response(client.send_request("GET", "/hello")).status.should eq 200
        sleep 600.milliseconds
        client.send_request("GET", "/hang")
        eventually { handler.hang_started.get == 1 }.should be_true
        client.wait_until_closed(3.seconds).should be_true
        client.list_of_unanswered_pings.should_not be_empty
        client.list_of_goaways.last.error_code.should eq ::Mica::HTTP2::ErrorCode::NoError
      end
    end

    it "closes a connection whose client stopped reading after the PING timeout" do
      config = http2_config(&.ping_timeout_seconds = 0.3)
      handler = HTTP2SpecHandler.new
      serving_http2(handler, config) do |server, port|
        stalled = stalled_reader(port)
        eventually { handler.huge_started.get == 1 }.should be_true
        server.http2_connection_count.should eq 1
        eventually(5.seconds) { server.http2_connection_count == 0 }.should be_true
        stalled.close
      end
    end
  end

  describe "a lone request" do
    it "is served by the connection's reader, with no handler fiber of its own" do
      handler = HTTP2SpecHandler.new
      serving_http2(handler) do |_server, port|
        client = h2c_client(port)
        client.response(client.send_request("GET", "/fiber_name")).body_text.should eq "served"
        handler.served_by_fiber_name.should_not eq "amber.http2.stream"
        client.close
      end
    end

    it "lets the connection go on reading while its handler works" do
      handler = HTTP2SpecHandler.new
      serving_http2(handler) do |_server, port|
        client = h2c_client(port)
        # /hang (2 seconds) is alone, so the reader serves it itself.
        hang_stream_id = client.send_request("GET", "/hang")
        eventually { handler.hang_started.get == 1 }.should be_true
        hello_stream_id = client.send_request("GET", "/hello")
        client.response(hello_stream_id, timeout: 1.second).body_text.should eq "hello"
        client.response(hang_stream_id).body_text.should eq "hang done"
        client.close
      end
    end

    it "hands reading off at once when it must wait for window, so the next request is not held back" do
      # The inline serve limit is far longer than the spec waits, so only the
      # hand-off at /large's window wait lets /hello through: without it the
      # reader stays inside /large for the whole limit.
      serving_http2_connections(HTTP2SpecHandler.new, inline_serve_limit: 60.seconds) do |port|
        client = h2c_client(port, 0)
        # A zero window: /large, served by the reader, waits for window at its
        # first DATA frame, after its headers have left.
        large_stream_id = client.send_request("GET", "/large")
        eventually(5.seconds) { client.stream(large_stream_id).status == 200 }.should be_true
        hello_stream_id = client.send_request("GET", "/hello")
        # The window holds back its body too; its headers leave at once.
        eventually(5.seconds) { client.stream(hello_stream_id).status == 200 }.should be_true
        client.send_reset(hello_stream_id)
        client.send_reset(large_stream_id)
        client.close
      end
    end

    it "tears the connection down at once when the client leaves while a lone request waits for window" do
      config = http2_config(&.ping_timeout_seconds = 30.0)
      serving_http2(HTTP2SpecHandler.new, config) do |server, port|
        client = h2c_client(port, 0)
        client.send_request("GET", "/large")
        sleep 300.milliseconds
        server.http2_connection_count.should eq 1
        client.close
        eventually(1.second) { server.http2_connection_count == 0 }.should be_true
      end
    end

    it "stops counting the connection once the client leaves, while a lone request's handler still runs" do
      config = http2_config(&.ping_timeout_seconds = 30.0)
      handler = HTTP2SpecHandler.new
      serving_http2(handler, config) do |server, port|
        client = h2c_client(port)
        client.send_request("GET", "/hang")
        eventually { handler.hang_started.get == 1 }.should be_true
        sleep 200.milliseconds
        client.close
        # /hang sleeps 2 seconds; the connection is gone well before.
        eventually(1.second) { server.http2_connection_count == 0 }.should be_true
      end
    end

    it "serves a request whose body arrives after its headers in a handler fiber" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        stream_id = client.send_request("POST", "/echo", sends_body_later: true)
        sleep 50.milliseconds
        client.send_body(stream_id, "late body".to_slice)
        result = client.response(stream_id)
        result.body_text.should eq "POST late body"
        client.close
      end
    end
  end

  describe "streams" do
    it "resets the stream with INTERNAL_ERROR when the final status is informational" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        result = client.response(client.send_request("GET", "/informational"))
        result.reset_code.should eq ::Mica::HTTP2::ErrorCode::InternalError.value
        client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
        client.close
      end
    end

    it "resets one stream with INTERNAL_ERROR after its head while a sibling completes (resets_one_stream_after_its_head_while_a_sibling_completes)" do
      handler = HTTP2SpecHandler.new
      serving_http2(handler) do |_server, port|
        client = h2c_client(port)
        sibling_id = client.send_request("GET", "/slow")
        reset_id = client.send_request("GET", "/reset_after_head")
        reset = client.response(reset_id)
        reset.status.should eq 200
        reset.body_text.should eq "partial"
        reset.has_ended?.should be_false
        reset.reset_code.should eq ::Mica::HTTP2::ErrorCode::InternalError.value
        sibling = client.response(sibling_id)
        sibling.status.should eq 200
        sibling.body_text.should eq "slow done"
        sibling.reset_code.should be_nil
        sibling.has_ended?.should be_true
        eventually { handler.flush_after_reset_raised.get == 1 }.should be_true
        # The connection carries on.
        client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
        client.list_of_goaways.should be_empty
        client.close
      end
    end

    it "keeps serving after the client resets a stream whose handler then raises" do
      handler = HTTP2SpecHandler.new
      serving_http2(handler) do |_server, port|
        client = h2c_client(port)
        stream_id = client.send_request("GET", "/fail_late")
        eventually { handler.fail_late_started.get == 1 }.should be_true
        client.send_reset(stream_id)
        sleep 500.milliseconds
        result = client.stream(stream_id)
        result.status.should eq 0
        result.has_ended?.should be_false
        client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
        client.close
      end
    end

    it "starts no handler for a request reset in the same read (Rapid Reset)" do
      handler = HTTP2SpecHandler.new
      serving_http2(handler) do |_server, port|
        client = h2c_client(port)
        5.times { client.send_request_and_reset("/counted") }
        client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
        handler.counted_calls.get.should eq 0
        client.close
      end
    end

    it "carries no header or cookie of one response into the next" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        first = client.response(client.send_request("GET", "/cookie"))
        first.status.should eq 201
        first.header("set-cookie").should_not be_nil
        first.header("x-once").should eq "yes"
        second = client.response(client.send_request("GET", "/hello"))
        second.status.should eq 200
        second.header("set-cookie").should be_nil
        second.header("x-once").should be_nil
        client.close
      end
    end

    it "lets an output kept after its request write into no later request" do
      handler = HTTP2SpecHandler.new
      serving_http2(handler) do |_server, port|
        first_client = h2c_client(port)
        first_client.response(first_client.send_request("GET", "/keep_output")).body_text.should eq "a"
        kept_output = handler.kept_output.should_not be_nil

        other_client = h2c_client(port)
        stream_id = other_client.send_request("GET", "/slow")
        eventually { handler.slow_started.get == 1 }.should be_true
        expect_raises(IO::Error, /\AClosed stream\z/) { kept_output.print "SECRET-OF-A;" }
        other_client.response(stream_id).body_text.should eq "slow done"
        first_client.close
        other_client.close
      end
    end

    it "lets an output kept after respond_with_status write into no later request" do
      handler = HTTP2SpecHandler.new
      serving_http2(handler) do |_server, port|
        first_client = h2c_client(port)
        first_client.response(first_client.send_request("GET", "/status_then_keep_output")).status.should eq 400
        kept_output = handler.kept_output.should_not be_nil

        other_client = h2c_client(port)
        stream_id = other_client.send_request("GET", "/slow")
        eventually { handler.slow_started.get == 1 }.should be_true
        expect_raises(IO::Error, /\AClosed stream\z/) { kept_output.print "SECRET-OF-A;" }
        other_client.response(stream_id).body_text.should eq "slow done"
        first_client.close
        other_client.close
      end
    end

    it "answers Expect: 100-continue with a 100 before the body is read" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        stream_id = client.send_request("POST", "/echo", [{"expect", "100-continue"}], sends_body_later: true)
        select
        when client.stream(stream_id).informational_received.receive
        when timeout(3.seconds)
          fail "no 100 (Continue) arrived"
        end
        client.send_body(stream_id, "ping".to_slice)
        result = client.response(stream_id)
        result.list_of_statuses.should eq [100, 200]
        result.body_text.should eq "POST ping"
        client.close
      end
    end
  end

  describe "request fields" do
    it "answers a repeated Expect: 100-continue as HTTP/1.1 does, with no 100" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        stream_id = client.send_request("POST", "/echo", [{"expect", "100-continue"}, {"expect", "100-continue"}], sends_body_later: true)
        client.send_body(stream_id, "ping".to_slice)
        result = client.response(stream_id)
        result.list_of_statuses.should eq [200]
        result.body_text.should eq "POST ping"
        client.close
      end
    end

    it "keeps every value of a repeated field in order, and :authority as Host" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        list_of_fields = [{"accept", "text/html"}, {"x-trace", "a"}, {"accept", "*/*"}, {"accept", "text/plain"}]
        result = client.response(client.send_request("GET", "/request_fields", list_of_fields, authority: "example.test"))
        result.status.should eq 200
        result.body_text.lines.sort.should eq ["Host=example.test", "accept=text/html|*/*|text/plain", "x-trace=a"]
        client.close
      end
    end

    it "decodes each request on a connection into the list the one before gave back, keeping only its own fields" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        list_of_bodies = [
          [{"x-first", "1"}, {"accept", "a"}, {"accept", "b"}, {"x-only-first", "yes"}],
          [{"x-second", "2"}],
          [] of {String, String},
          [{"accept", "c"}, {"x-third", "3"}],
        ].map do |list_of_fields|
          client.response(client.send_request("GET", "/request_fields", list_of_fields)).body_text.lines.sort
        end
        list_of_bodies.should eq [
          ["Host=localhost", "accept=a|b", "x-first=1", "x-only-first=yes"],
          ["Host=localhost", "x-second=2"],
          ["Host=localhost"],
          ["Host=localhost", "accept=c", "x-third=3"],
        ]
        client.close
      end
    end

    it "refuses a field HTTP/2 allows exactly when HTTP::Headers#add refuses it, as before" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        {"x(name" => "v", "x-control" => "a\u0001b"}.each do |name, value|
          # Crystal 1.20's #add takes the non-token name and refuses the control byte; later versions refuse both.
          is_refused_by_add = begin
            HTTP::Headers.new.add(name, value)
            false
          rescue ArgumentError
            true
          end
          result = client.response(client.send_request("GET", "/hello", [{name, value}]))
          if is_refused_by_add
            result.reset_code.should eq Mica::HTTP2::ErrorCode::ProtocolError.value
          else
            result.body_text.should eq "hello"
          end
        end
        client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
        client.close
      end
    end
  end

  describe "the Amber pipeline" do
    it "runs pipes and controllers for an HTTP/2 request" do
      Amber::Server.router.draw :http2_spec do
        get "/http2/items/:id", HTTP2SpecController, :show
      end
      pipeline = Amber::Pipe::Pipeline.new
      pipeline.build :http2_spec do
        plug StampHeaderPipe.new
      end
      pipeline.prepare_pipelines

      serving_http2(pipeline) do |_server, port|
        client = h2c_client(port)
        result = client.response(client.send_request("GET", "/http2/items/42"))
        result.status.should eq 200
        result.header("x-stamped-by").should eq "spec pipe"
        result.body_text.should eq "controller saw 42"
        client.close
      end
    end
  end
end

describe "HTTP/2 server limits from RFC 9113" do
  it "answers a POST with no body and one with the largest default DATA frame (§4.2)" do
    serving_http2(HTTP2SpecHandler.new) do |_server, port|
      client = h2c_client(port)
      begin
        {0_u16, 16_384_u16}.each do |size|
          body = "x" * size
          stream_id = client.send_request_with_body_at_once("POST", "/echo", [{"content-length", size.to_s}], body.to_slice)
          response = client.response(stream_id)
          response.status.should eq 200
          response.body_text.should eq "POST #{body}"
        end
      ensure
        client.close
      end
    end
  end

  context "at the boundary: a complete request (§§8.1.1, 8.2.1, 8.2.2)" do
    it "accepts empty and visible fields, trailers and the exact declared length" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        begin
          empty = client.send_request("GET", "/hello", [{"content-length", "0"}, {"a", ""}])
          client.response(empty).status.should eq 200
          fields = [{"content-length", "10"}, {"te", "trailers"}]
          request = client.send_request_with_body_at_once("POST", "/echo", fields, "0123456789".to_slice)
          result = client.response(request)
          result.status.should eq 200
          result.body_text.should eq "POST 0123456789"
          # All visible ASCII bytes, with SP and HTAB only in the interior.
          visible = String.build do |io|
            (0x21_u8..0x7e_u8).each do |byte|
              io << byte.chr
              io << " \t" if byte == 0x40_u8
            end
          end
          # RFC 9113 §8.2.2 excludes five names. Exercise every regular
          # field in the fixture, including the permitted TE value.
          regular = [{"a", visible}, {"accept", "text/plain"}, {"accept-encoding", "identity"},
                     {"accept-language", "en"}, {"cache-control", "no-cache"}, {"content-type", "text/plain"},
                     {"if-none-match", "*"}, {"te", "trailers"}, {"user-agent", "http2-spec"}, {"x-trace", "ok"}]
          stream_id = client.send_request("GET", "/request_fields", regular)
          received = client.response(stream_id)
          received.status.should eq 200
          expected = regular.map { |key, value| "#{key}=#{value}" }
          expected << "Host=localhost"
          received.body_text.lines.sort.should eq expected.sort
        ensure
          client.close
        end
      end
    end
  end

  context "just past the boundary: an invalid request is a stream error" do
    it "refuses a missing or excess DATA byte with PROTOCOL_ERROR (§8.1.1)" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        begin
          {9_u8, 11_u8}.each do |size|
            stream_id = client.send_request_with_body_at_once("POST", "/echo", [{"content-length", "10"}], Bytes.new(size, 0x61_u8))
            result = client.response(stream_id)
            result.reset_code.should eq Mica::HTTP2::ErrorCode::ProtocolError.value
            result.header(":status").should be_nil
          end
          client.response(client.send_request("GET", "/hello")).status.should eq 200
        ensure
          client.close
        end
      end
    end

    # RFC 9113 §§8.2.1, 8.2.2 and 8.3.1.
    { {"A", "a"}, {"a", "trailing "}, {"a", "line\nfeed"}, {"te", "gzip"}, {"connection", "close"},
     {"keep-alive", "timeout=1"}, {"proxy-connection", "close"}, {"transfer-encoding", "chunked"},
     {"upgrade", "h2c"}, {":path", "/again"}, {"host", "other.test"} }.each do |field|
      it "refuses #{field.inspect} with PROTOCOL_ERROR and keeps serving" do
        serving_http2(HTTP2SpecHandler.new) do |_server, port|
          client = h2c_client(port)
          begin
            result = client.response(client.send_request("GET", "/hello", [field]))
            result.header(":status").should be_nil
            result.reset_code.should eq Mica::HTTP2::ErrorCode::ProtocolError.value
            client.response(client.send_request("GET", "/hello")).status.should eq 200
          ensure
            client.close
          end
        end
      end
    end

    it "refuses a 16,385-byte frame at its header (§4.2)" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        begin
          wait_for_initial_http2_settings(client)
          client.write_bytes(Bytes[0x00, 0x40, 0x01, 0x00, 0x01, 0, 0, 0, 1])
          client.wait_until_closed(5.seconds).should be_true
          client.list_of_goaways.last.error_code.should eq Mica::HTTP2::ErrorCode::FrameSizeError
        ensure
          client.close
        end
      end
    end
  end

  context "at the boundary: SETTINGS and flow control (§§5.1.2, 6.5.2 and 6.9.1)" do
    it "advertises the largest configured values" do
      config = http2_config do |settings|
        settings.max_concurrent_streams = 1_000_000
        settings.initial_window_size = Amber::Configuration::HTTP2Config::LARGEST_BYTE_COUNT
        settings.connection_window_size = Amber::Configuration::HTTP2Config::LARGEST_BYTE_COUNT
      end
      config.validate!
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        client = h2c_client(port)
        begin
          wait_for_initial_http2_settings(client)
          settings = client.list_of_peer_settings
          settings.find { |field| field.id == Mica::HTTP2::SettingId::InitialWindowSize }.try(&.value).should eq 2_147_483_647_u32
          settings.find { |field| field.id == Mica::HTTP2::SettingId::MaxConcurrentStreams }.try(&.value).should eq 1_000_000_u32
          eventually do
            client.@window_lock.synchronize { client.@connection_send_window == 2_147_483_647_i64 }
          end.should be_true
          client.count_of_window_updates_received.get.should eq 1
        ensure
          client.close
        end
      end
    end

    it "reads ten bytes through a one-byte stream window with no initial connection update" do
      config = http2_config do |settings|
        settings.initial_window_size = 1
        settings.connection_window_size = 65_535
      end
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        client = h2c_client(port)
        begin
          wait_for_initial_http2_settings(client)
          client.list_of_peer_settings.find { |field| field.id == Mica::HTTP2::SettingId::InitialWindowSize }.try(&.value).should eq 1_u32
          client.response(client.send_request("GET", "/hello")).status.should eq 200
          client.count_of_window_updates_received.get.should eq 0
          client.@window_lock.synchronize { client.@connection_send_window }.should eq 65_535_i64
          result = client.response(client.send_request("POST", "/echo", body: "0123456789".to_slice))
          result.status.should eq 200
          result.body_text.should eq "POST 0123456789"
        ensure
          client.close
        end
      end
    end
  end

  it "refuses max_concurrent_streams at 0 when the settings are validated directly" do
    config = http2_config { |settings| settings.max_concurrent_streams = 0 }
    message = "Configuration errors:\n  - server.http2.max_concurrent_streams must be between 1 and 1000000, got 0"
    error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
    error.message.should eq message
  end

  it "refuses max_concurrent_streams at 1000001 when the settings are validated directly" do
    config = http2_config { |settings| settings.max_concurrent_streams = 1000001 }
    message = "Configuration errors:\n  - server.http2.max_concurrent_streams must be between 1 and 1000000, got 1000001"
    error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
    error.message.should eq message
  end

  it "refuses initial_window_size at 0 when the settings are validated directly" do
    config = http2_config { |settings| settings.initial_window_size = 0 }
    message = "Configuration errors:\n  - server.http2.initial_window_size must be between 1 and 2147483647, got 0"
    error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
    error.message.should eq message
  end

  it "refuses connection_window_size at 65534 when the settings are validated directly" do
    config = http2_config { |settings| settings.connection_window_size = 65534 }
    message = "Configuration errors:\n  - server.http2.connection_window_size must be between 65535 and 2147483647, got 65534"
    error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
    error.message.should eq message
  end

  it "refuses max_streams_per_connection at 0 when the settings are validated directly" do
    config = http2_config { |settings| settings.max_streams_per_connection = 0 }
    message = "Configuration errors:\n  - server.http2.max_streams_per_connection must be positive, got 0"
    error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
    error.message.should eq message
  end

  it "refuses preface_timeout_seconds at 0.0 when the settings are validated directly" do
    config = http2_config { |settings| settings.preface_timeout_seconds = 0.0 }
    message = "Configuration errors:\n  - server.http2.preface_timeout_seconds must be positive, got 0.0"
    error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
    error.message.should eq message
  end

  it "refuses idle_timeout_seconds at 0.0 when the settings are validated directly" do
    config = http2_config { |settings| settings.idle_timeout_seconds = 0.0 }
    message = "Configuration errors:\n  - server.http2.idle_timeout_seconds must be positive, got 0.0"
    error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
    error.message.should eq message
  end

  it "refuses ping_timeout_seconds at 0.0 when the settings are validated directly" do
    config = http2_config { |settings| settings.ping_timeout_seconds = 0.0 }
    message = "Configuration errors:\n  - server.http2.ping_timeout_seconds must be positive, got 0.0"
    error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
    error.message.should eq message
  end

  it "refuses drain_timeout_seconds at 0.0 when the settings are validated directly" do
    config = http2_config { |settings| settings.drain_timeout_seconds = 0.0 }
    message = "Configuration errors:\n  - server.http2.drain_timeout_seconds must be positive, got 0.0"
    error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
    error.message.should eq message
  end

  it "accepts one millisecond for each server deadline" do
    config = http2_config do |settings|
      settings.preface_timeout_seconds = 0.001
      settings.ping_timeout_seconds = 0.001
      settings.idle_timeout_seconds = 0.001
      settings.drain_timeout_seconds = 0.001
    end
    config.validate!
    policy = Amber::HTTP2::ConnectionPolicy.new(config)
    policy.preface_timeout.should eq 1.millisecond
    policy.ping_timeout.should eq 1.millisecond
    policy.write_timeout.should eq 1.millisecond
    policy.idle_timeout.should eq 1.millisecond
    policy.drain_timeout.should eq 1.millisecond
  end
end

describe "RFC 9113 connection transitions" do
  it "replays all 23 preface bytes at EOF (§3.4)" do
    first_byte = IO::Memory.new("G".to_slice)
    Amber::HTTP2::PrefaceDetection.detect(first_byte, true).http2?.should be_false
    first_byte.pos.should eq 0
    preface = Mica::HTTP2::PREFACE
    input = IO::Memory.new(preface[0, 23])
    detection = Amber::HTTP2::PrefaceDetection.detect(input, true)
    detection.http2?.should be_false
    detection.list_of_early_bytes.should eq preface[0, 23]
    serving_http2(HTTP2SpecHandler.new) do |_server, port|
      socket = TCPSocket.new("127.0.0.1", port)
      begin
        socket.read_timeout = 3.seconds
        socket.write(preface[0, 23])
        socket.flush
        socket.close_write
        socket.gets_to_end.should start_with "HTTP/1.1 400"
      ensure
        socket.close
      end
    end
  end

  it "closes a client stuck at 23 preface bytes (§3.4)" do
    config = http2_config(&.preface_timeout_seconds = 0.2)
    serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
      socket = TCPSocket.new("127.0.0.1", port)
      begin
        socket.read_timeout = 2.seconds
        started = Time.instant
        socket.write(Mica::HTTP2::PREFACE[0, 23])
        socket.flush
        socket.read(Bytes.new(1)).should eq 0
        elapsed = Time.instant - started
        elapsed.should be >= 150.milliseconds
        elapsed.should be < 1.second
      ensure
        socket.close
      end
    end
  end

  it "accepts the preface and SETTINGS together at 300 ms under a 500 ms deadline (§3.4)" do
    config = http2_config { |settings| settings.preface_timeout_seconds = 0.5 }
    serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
      socket = TCPSocket.new("127.0.0.1", port)
      begin
        sleep 300.milliseconds
        client = HTTP2TestClient.new(socket)
        wait_for_initial_http2_settings(client)
        client.response(client.send_request("GET", "/hello")).status.should eq 200
      ensure
        socket.close
      end
    end
  end

  it "accepts SETTINGS at 300 ms, then serves another request inside the idle deadline (§§3.4, 9.1)" do
    config = http2_config do |settings|
      settings.preface_timeout_seconds = 0.5
      settings.idle_timeout_seconds = 0.5
    end
    serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
      socket = TCPSocket.new("127.0.0.1", port)
      socket.write(Mica::HTTP2::PREFACE)
      socket.flush
      sleep 300.milliseconds
      socket.write(Mica::HTTP2::SettingsFrame.new([] of Mica::HTTP2::Setting).to_slice(max_frame_size: 16_384))
      socket.flush
      client = HTTP2TestClient.new(socket, sends_preface: false)
      begin
        client.response(client.send_request("GET", "/hello")).status.should eq 200
        sleep 300.milliseconds
        second_id = client.send_request("GET", "/hello")
        client.response(second_id).status.should eq 200
        client.wait_until_closed(3.seconds).should be_true
        client.list_of_goaways.last.error_code.should eq Mica::HTTP2::ErrorCode::NoError
        client.list_of_goaways.last.last_stream_id.should eq second_id
      ensure
        client.close
      end
    end
  end

  it "refuses the second stream while the first still has an open request body (§5.1.2)" do
    config = http2_config(&.max_concurrent_streams = 1)
    serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
      client = h2c_client(port)
      begin
        wait_for_initial_http2_settings(client)
        first_id = client.send_request("POST", "/echo", sends_body_later: true)
        second_id = client.send_request("GET", "/hello")
        client.response(second_id).reset_code.should eq Mica::HTTP2::ErrorCode::RefusedStream.value
        client.send_body(first_id, "x".to_slice)
        first = client.response(first_id)
        first.status.should eq 200
        first.body_text.should eq "POST x"
        client.response(client.send_request("GET", "/hello")).status.should eq 200
      ensure
        client.close
      end
    end
  end

  it "keeps the five-second DATA deadline when another stream gains credit (§6.9.1)" do
    serving_http2(HTTP2SpecHandler.new) do |_server, port|
      client = h2c_client(port)
      begin
        wait_for_initial_http2_settings(client)
        stream_id = client.send_request("POST", "/echo", sends_body_later: true)
        client.stream_send_window(stream_id).should eq 65_535_i64
        client.@window_lock.synchronize { client.@stream_send_windows[stream_id] = 0_i64 }
        other_id = client.send_request("POST", "/echo", sends_body_later: true)
        client.stream_send_window(other_id).should eq 65_535_i64
        expired = Channel(HTTP2TestClient::Timeout).new(1)
        started = Time.instant
        spawn do
          client.send_body(stream_id, "x".to_slice)
        rescue error : HTTP2TestClient::Timeout
          expired.send(error)
        end
        select
        when expired.receive
          fail "the sender timed out before the unrelated credit"
        when timeout(2.seconds)
        end
        # Model two WINDOW_UPDATEs for the other stream. The notification
        # channel holds one item, so the sender must consume at least one.
        2_u8.times do
          client.@window_lock.synchronize { client.@stream_send_windows[other_id] += 1_i64 }
          select
          when client.@window_opened.send(nil)
          when timeout(1.second)
            fail "the blocked sender did not consume a credit notification"
          end
        end
        client.stream_send_window(other_id).should eq 65_537_i64
        client.stream_send_window(stream_id).should eq 0_i64
        select
        when error = expired.receive
          elapsed = Time.instant - started
          elapsed.should be >= 4900.milliseconds
          elapsed.should be < 6500.milliseconds
          error.message.should eq "timed out waiting for send credit on stream #{stream_id}"
        when timeout(5.seconds)
          fail "unrelated credit extended the DATA deadline"
        end
        client.stream_send_window(stream_id).should eq 0_i64
        client.@window_lock.synchronize { client.@stream_send_windows[stream_id] = 1_i64 }
        client.send_body(stream_id, "x".to_slice)
        client.response(stream_id).body_text.should eq "POST x"
        client.@window_lock.synchronize { client.@stream_send_windows[other_id] -= 2_i64 }
        client.send_body(other_id, "y".to_slice)
        client.response(other_id).body_text.should eq "POST y"
      ensure
        client.close
      end
    end
  end

  it "renews the DATA deadline only after sending the first of two bytes (§6.9.1)" do
    handler = HTTP2SpecHandler.new
    serving_http2(handler) do |_server, port|
      client = h2c_client(port)
      begin
        wait_for_initial_http2_settings(client)
        stream_id = client.send_request("POST", "/partial-credit", sends_body_later: true)
        client.stream_send_window(stream_id).should eq 65_535_i64
        client.@window_lock.synchronize { client.@stream_send_windows[stream_id] = 0_i64 }
        outcome = Channel(String).new(1)
        spawn do
          client.send_body(stream_id, "xy".to_slice)
          outcome.send("sent")
        rescue error : HTTP2TestClient::Timeout
          outcome.send(error.message || "timeout")
        end
        # The one-slot channel must drain once before we start the clock.
        2_u8.times do
          select
          when client.@window_opened.send(nil)
          when timeout(1.second)
            fail "the two-byte sender did not reach its credit wait"
          end
        end
        # Two seconds into the first five-second wait, one byte of credit.
        sleep 2.seconds
        client.stream_send_window(stream_id).should eq 0_i64
        credited_at = Time.instant
        client.@window_lock.synchronize { client.@stream_send_windows[stream_id] = 1_i64 }
        select
        when client.@window_opened.send(nil)
        when timeout(1.second)
          fail "a window notification remained pending"
        end
        select
        when handler.held_window_started.receive
        when timeout(1.second)
          fail "the handler did not receive the first DATA byte"
        end
        client.stream_send_window(stream_id).should eq 0_i64
        # No credit for the second byte. A wait renewed when the first byte
        # was sent gives up no sooner than five seconds after the credit; the
        # first wait would have given up about three seconds after it. Only
        # that lower bound is checked, so a slow runner can only add time.
        result, gave_up_at = select
        when value = outcome.receive
          {value, Time.instant}
        when timeout(15.seconds)
          fail "the sender never gave up waiting for the second byte's credit"
        end
        result.should eq "timed out waiting for send credit on stream #{stream_id}"
        (gave_up_at - credited_at).should be >= 5.seconds
      ensure
        client.close
      end
    end
  end

  it "wakes a blocked DATA sender on close and preserves closure for later sends (§6.9.1)" do
    serving_http2(HTTP2SpecHandler.new) do |_server, port|
      client = h2c_client(port)
      begin
        wait_for_initial_http2_settings(client)
        next_id = client.send_request("POST", "/echo", sends_body_later: true)
        client.stream_send_window(next_id).should eq 65_535_i64
        client.@window_lock.synchronize { client.@stream_send_windows[next_id] = 0_i64 }
        stopped = Channel(IO::Error).new(1)
        spawn do
          client.send_body(next_id, "x".to_slice)
        rescue error : IO::Error
          stopped.send(error)
        end
        # Only send_body drains this one-slot channel. A second notification
        # can enter only after the sender has reached its zero-window wait.
        2_u8.times do
          select
          when client.@window_opened.send(nil)
          when timeout(1.second)
            fail "the sender never reached the zero-window wait"
          end
        end
        select
        when stopped.receive
          fail "the sender stopped before the connection closed"
        when timeout(100.milliseconds)
        end
        client.stream_send_window(next_id).should eq 0_i64
        client.close
        select
        when error = stopped.receive
          error.message.should eq "connection closed waiting for send credit on stream #{next_id}"
        when timeout(1.second)
          fail "close did not wake the blocked DATA sender within one second"
        end
        client.stream_send_window(next_id).should eq 0_i64
        client.wait_until_closed(5.seconds).should be_true
        closed = expect_raises(IO::Error) do
          client.send_body(next_id, "x".to_slice)
        end
        closed.message.should eq "connection closed waiting for send credit on stream #{next_id}"
        client.wait_until_closed(5.seconds).should be_true
      ensure
        client.close
      end
    end
  end

  {1_u8, 3_u8}.each do |limit|
    it "sends GOAWAY at request #{limit} and ignores the next stream (§6.8)" do
      handler = HTTP2SpecHandler.new
      config = http2_config do |settings|
        settings.max_streams_per_connection = limit.to_i
        # The stream cap sends GOAWAY. The idle deadline closes the socket.
        settings.idle_timeout_seconds = 0.5
      end
      serving_http2(handler, config) do |_server, port|
        client = h2c_client(port)
        begin
          (limit - 1_u8).times do
            client.response(client.send_request("GET", "/counted")).status.should eq 200
          end
          client.list_of_goaways.should be_empty
          last_id, last_frame = client.encode_request("GET", "/counted")
          next_id, next_frame = client.encode_request("GET", "/counted")
          client.write_bytes(last_frame)
          client.response(last_id).status.should eq 200
          eventually { !client.list_of_goaways.empty? }.should be_true
          client.write_bytes(next_frame)
          client.wait_until_closed(3.seconds).should be_true
          client.list_of_goaways.last.error_code.should eq Mica::HTTP2::ErrorCode::NoError
          client.list_of_goaways.last.last_stream_id.should eq 2 * limit - 1
          client.stream(next_id).header(":status").should be_nil
          handler.counted_calls.get.should eq limit
        ensure
          client.close
        end
      end
    end
  end

  it "omits TE from responses even with no Connection field (§8.2.2)" do
    serving_http2(HTTP2SpecHandler.new) do |_server, port|
      client = h2c_client(port)
      begin
        {"trailers", "gzip"}.each do |value|
          stream_id = client.send_request("GET", "/response-te", [{"x-response-te", value}])
          response = client.response(stream_id)
          response.status.should eq 200
          response.header("te").should be_nil
          response.body_text.should eq "ok"
        end
        ordinary = client.response(client.send_request("GET", "/hello"))
        ordinary.header("te").should be_nil
        ordinary.body_text.should eq "hello"
      ensure
        client.close
      end
    end
  end

  it "drops connection-specific response fields and preserves end-to-end fields (§8.2.2)" do
    serving_http2(HTTP2SpecHandler.new) do |_server, port|
      client = h2c_client(port)
      begin
        response = client.response(client.send_request("GET", "/connection-fields"))
        response.status.should eq 200
        response.header("x-end-to-end").should eq "kept"
        response.header("te").should be_nil
        {"keep-alive", "connection", "transfer-encoding", "upgrade", "proxy-connection"}.each do |field|
          response.header(field).should be_nil
        end
      ensure
        client.close
      end
    end
  end

  # RFC 9110 §7.6.1: a field the handler named in `Connection` is
  # connection-specific, so HTTP/2 leaves it out with `Connection` itself.
  context "a response field named in Connection (§8.2.2)" do
    {"X-Hop", "close, x-HOP", "close,\tx-hop ,keep-alive", "a, , X-Hop"}.each do |connection|
      it "drops x-hop when Connection is #{connection.inspect}" do
        serving_http2(HTTP2SpecHandler.new) do |_server, port|
          client = h2c_client(port)
          begin
            response = client.response(client.send_request("GET", "/connection-named", [{"x-response-connection", connection}]))
            response.status.should eq 200
            response.header("x-hop").should be_nil
            response.header("connection").should be_nil
            response.header("x-end-to-end").should eq "kept"
            response.body_text.should eq "ok"
          ensure
            client.close
          end
        end
      end
    end

    {"close", "X-Hop-Not", "\"X-Hop\"", "X-Hop;x=1"}.each do |connection|
      it "keeps x-hop when Connection is #{connection.inspect}, which does not name it" do
        serving_http2(HTTP2SpecHandler.new) do |_server, port|
          client = h2c_client(port)
          begin
            response = client.response(client.send_request("GET", "/connection-named", [{"x-response-connection", connection}]))
            response.status.should eq 200
            response.header("x-hop").should eq "hop"
            response.header("connection").should be_nil
          ensure
            client.close
          end
        end
      end
    end
  end

  it "answers a required path and refuses a missing path on its own stream (§8.3.1)" do
    serving_http2(HTTP2SpecHandler.new) do |_server, port|
      client = h2c_client(port)
      begin
        # The three indexed static fields are GET, http and /.
        minimum, _ = client.encode_request("GET", "/")
        client.write_frame(Mica::HTTP2::HeadersFrame.new(minimum.to_u32, Bytes[0x82, 0x86, 0x84], end_stream: true, end_headers: true))
        client.response(minimum).status.should eq 200
        # Write a literal authority and host here. The normal encoder
        # would otherwise rely on its unsent dynamic-table entries.
        accepted, _ = client.encode_request("GET", "/")
        matching = Bytes[0x82, 0x86, 0x84, 0x01, 0x01, 0x61, 0x0f, 0x17, 0x01, 0x41]
        client.write_frame(Mica::HTTP2::HeadersFrame.new(accepted.to_u32, matching, end_stream: true, end_headers: true))
        client.response(accepted).status.should eq 200
        stream_id, _ = client.encode_request("GET", "/")
        # Indexed GET, indexed http, and the literal authority a.
        block = Bytes[0x82, 0x86, 0x01, 0x01, 0x61]
        client.write_frame(Mica::HTTP2::HeadersFrame.new(stream_id.to_u32, block, end_stream: true, end_headers: true))
        refused = client.response(stream_id)
        refused.header(":status").should be_nil
        refused.reset_code.should eq Mica::HTTP2::ErrorCode::ProtocolError.value
      ensure
        client.close
      end
    end
  end
end

describe "RFC 9113 limits after the initial exchange" do
  it "ends a connection with no SETTINGS within the preface deadline and grace (§3.4)" do
    config = http2_config(&.preface_timeout_seconds = 0.5)
    serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
      socket = TCPSocket.new("127.0.0.1", port)
      started = Time.instant
      socket.write(Mica::HTTP2::PREFACE)
      socket.flush
      # Read without an automatic SETTINGS ACK. A client that sends an
      # ACK as its first frame would be making a different protocol error.
      begin
        bound = 500.milliseconds + Amber::HTTP2::ServeConnection::CLOSE_GRACE_PERIOD
        socket.read_timeout = bound
        frames = socket.gets_to_end.to_slice
        elapsed = Time.instant - started
        elapsed.should be >= 400.milliseconds
        elapsed.should be <= bound
        parser = Mica::HTTP2::FrameParser.new(limits: Mica::HTTP2::FrameLimits::CLIENT, expect_preface: false)
        goaways = [] of Mica::HTTP2::GoawayFrame
        parser.feed(frames) { |frame| goaways << frame if frame.is_a?(Mica::HTTP2::GoawayFrame) }
        goaways.last.error_code.should eq Mica::HTTP2::ErrorCode::NoError
      ensure
        socket.close
      end
    end
  end

  it "keeps a stream alive when a PING is acknowledged inside the deadline (§6.7)" do
    config = http2_config(&.ping_timeout_seconds = 0.5)
    serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
      client = h2c_client(port)
      begin
        client.answers_pings = false
        stream_id = client.send_request("POST", "/echo", sends_body_later: true)
        eventually { !client.list_of_unanswered_pings.empty? }.should be_true
        sleep 300.milliseconds
        client.answer_ping(client.list_of_unanswered_pings.last)
        client.answers_pings = true
        sleep 300.milliseconds
        client.send_body(stream_id, "ok".to_slice)
        client.response(stream_id).body_text.should eq "POST ok"
        client.list_of_goaways.should be_empty
      ensure
        client.close
      end
    end
  end

  it "finishes the slow handler within a half-second drain (§6.8)" do
    handler = HTTP2SpecHandler.new
    config = http2_config(&.drain_timeout_seconds = 0.5)
    serving_http2(handler, config) do |server, port|
      client = h2c_client(port)
      begin
        stream_id = client.send_request("GET", "/slow")
        eventually { handler.slow_started.get == 1 }.should be_true
        spawn(name: "drain after admission") { server.close }
        result = client.response(stream_id)
        result.status.should eq 200
        result.body_text.should eq "slow done"
        client.wait_until_closed(3.seconds).should be_true
        client.list_of_goaways.last.error_code.should eq Mica::HTTP2::ErrorCode::NoError
        client.list_of_goaways.last.last_stream_id.should eq stream_id
      ensure
        client.close
      end
    end
  end

  it "resets an unfinished stream at the half-second drain deadline (§6.8)" do
    handler = HTTP2SpecHandler.new
    config = http2_config(&.drain_timeout_seconds = 0.5)
    serving_http2(handler, config) do |server, port|
      client = h2c_client(port)
      begin
        stream_id = client.send_request("GET", "/hang")
        eventually { handler.hang_started.get == 1 }.should be_true
        spawn(name: "drain past timeout") { server.close }
        client.wait_until_closed(3.seconds).should be_true
        client.stream(stream_id).reset_code.should eq Mica::HTTP2::ErrorCode::Cancel.value
        client.list_of_goaways.last.error_code.should eq Mica::HTTP2::ErrorCode::NoError
      ensure
        client.close
      end
    end
  end

  it "credits a MiB of discarded request DATA before resetting the next byte (§8.1)" do
    # Both update thresholds divide the payload into complete batches.
    config = http2_config do |settings|
      settings.initial_window_size = 65_536
      settings.connection_window_size = 65_536
    end
    serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
      client = h2c_client(port)
      begin
        chunk = Bytes.new(16_384, 0x62_u8)
        {0_u32, 1_048_576_u32, 1_048_577_u32}.each do |bytesize|
          stream_id = client.send_request("POST", "/hello", sends_body_later: true)
          client.response(stream_id).status.should eq 200
          # A round trip makes the handler's return observable before DATA.
          client.response(client.send_request("GET", "/hello")).status.should eq 200
          client.stream_send_window(stream_id).should eq 65_536_i64
          client.@window_lock.synchronize { client.@connection_send_window }.should eq 65_536_i64
          if bytesize > 0
            64.times { client.send_body(stream_id, chunk, ends_stream: false) }
            client.response(client.send_request("GET", "/hello")).status.should eq 200
            client.stream(stream_id).reset_code.should be_nil
            client.stream_send_window(stream_id).should eq 65_536_i64
            client.@window_lock.synchronize { client.@connection_send_window }.should eq 65_536_i64
          end
          if bytesize > 1_048_576
            client.send_body(stream_id, "x".to_slice, ends_stream: false)
            eventually { !client.stream(stream_id).reset_code.nil? }.should be_true
            client.stream(stream_id).reset_code.should eq Mica::HTTP2::ErrorCode::NoError.value
          else
            client.send_body(stream_id, Bytes.empty)
            client.response(client.send_request("GET", "/hello")).status.should eq 200
            client.stream(stream_id).reset_code.should be_nil
          end
        end
      ensure
        client.close
      end
    end
  end

  it "counts stream resets in the same window across a successful GET (§10.5)" do
    serving_http2(HTTP2SpecHandler.new) do |_server, port|
      client = h2c_client(port)
      begin
        client.response(client.send_request("GET", "/hello")).status.should eq 200
        client.list_of_goaways.should be_empty
        100.times do
          stream_id = client.send_request("POST", "/echo", sends_body_later: true)
          client.send_reset(stream_id)
        end
        client.response(client.send_request("GET", "/hello")).status.should eq 200
        client.list_of_goaways.should be_empty
        client.send_reset(client.send_request("POST", "/echo", sends_body_later: true))
        client.wait_until_closed(3.seconds).should be_true
        client.list_of_goaways.last.error_code.should eq Mica::HTTP2::ErrorCode::EnhanceYourCalm
      ensure
        client.close
      end
    end
  end

  {false, true}.each do |made_you_reset|
    it "accepts 200 stream resets in a window and ends the connection at the 201st (#{made_you_reset ? "MadeYouReset" : "Rapid Reset"}, §10.5)" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        begin
          # Enough answered streams that the count alone decides, not the
          # share of streams that were reset.
          202.times { client.response(client.send_request("GET", "/hello")).status.should eq 200 }
          200.times { reset_a_stream(client, made_you_reset) }
          client.response(client.send_request("GET", "/hello")).status.should eq 200
          client.list_of_goaways.should be_empty
          reset_a_stream(client, made_you_reset)
          client.wait_until_closed(10.seconds).should be_true
          goaway = client.list_of_goaways.last
          goaway.error_code.should eq Mica::HTTP2::ErrorCode::EnhanceYourCalm
          String.new(goaway.debug_data).should eq "More than 200 stream resets in a window"
        ensure
          client.close
        end
      end
    end
  end
end

describe "HTTP/2 header block accounting (RFC 9113 §10.5)" do
  { {16_u8, 32_768_u32}, {17_u8, 32_768_u32}, {16_u8, 32_769_u32} }.each do |continuations, bytesize|
    it "handles #{bytesize} encoded bytes across #{continuations} continuations" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        begin
          # Finish SETTINGS before the uninterrupted header sequence (RFC 9113 §4.3).
          wait_for_initial_http2_settings(client)
          stream_id, _ = client.encode_request("GET", "/")
          # Six pseudo-header bytes, seven literal-prefix bytes and a
          # 32,755-byte value. Header list size alone earns a 431.
          prefix = Bytes[0x82, 0x86, 0x84, 0x01, 0x01, 0x61, 0x00, 0x01, 0x78, 0x7f, 0xf4, 0xfe, 0x01]
          block = prefix + Bytes.new(32_755, 0x61_u8)
          block.size.should eq 32_768
          client.write_frame(Mica::HTTP2::HeadersFrame.new(stream_id.to_u32, block[0, 16_384], end_stream: true, end_headers: false))
          16.times do |i|
            part = block[16_384 + i * 1_024, 1_024]
            part = part + Bytes[0x82] if i == 15 && bytesize > 32_768
            client.write_frame(Mica::HTTP2::ContinuationFrame.new(stream_id.to_u32, part, end_headers: i == 15 && continuations == 16))
          end
          if continuations > 16
            client.write_frame(Mica::HTTP2::ContinuationFrame.new(stream_id.to_u32, Bytes.empty, end_headers: true))
          end
          if continuations == 16 && bytesize == 32_768
            client.response(stream_id).status.should eq 431
            client.list_of_goaways.should be_empty
            client.response(send_header_block(client, Bytes[0x82, 0x86, 0x84])).body_text.should eq "hello"
          else
            client.wait_until_closed(3.seconds).should be_true
            client.list_of_goaways.last.error_code.should eq Mica::HTTP2::ErrorCode::EnhanceYourCalm
            client.stream(stream_id).header(":status").should be_nil
          end
        ensure
          client.close
        end
      end
    end
  end
end

describe "HTTP/2 unread window (RFC 9113 §6.9.1)" do
  it "allows 65,535 unread bytes and resets just the stream on the next byte" do
    handler = HTTP2SpecHandler.new
    serving_http2(handler) do |_server, port|
      client = h2c_client(port)
      begin
        stream_id = client.send_request("POST", "/hold-window", sends_body_later: true)
        select
        when handler.held_window_started.receive
        when timeout(5.seconds)
          fail "the handler did not start"
        end
        client.send_body(stream_id, Bytes.new(65_535, 0x61_u8), ends_stream: false)
        # A successful round trip places the following observation after
        # the last DATA frame has been handled by the reader.
        client.response(client.send_request("GET", "/hello")).status.should eq 200
        client.stream(stream_id).reset_code.should be_nil
        client.stream_send_window(stream_id).should eq 0
        client.write_frame(Mica::HTTP2::DataFrame.new(stream_id.to_u32, Bytes[0x62], end_stream: false))
        client.response(stream_id).reset_code.should eq Mica::HTTP2::ErrorCode::FlowControlError.value
        client.response(client.send_request("GET", "/hello")).status.should eq 200
      ensure
        handler.held_window_release.send(nil)
        client.close
      end
    end
  end
end

describe "HTTP/2 wire-level credit and keepalive" do
  it "sends exactly one 16,384-byte update at the acknowledgment threshold (§6.9.1)" do
    # Amber batches 16 KiB. Mica sends at half the advertised stream
    # window, so choose a window that makes both edges coincide.
    config = http2_config do |settings|
      settings.initial_window_size = 32_768
      settings.connection_window_size = 65_535
    end
    handler = HTTP2SpecHandler.new
    serving_http2(handler, config) do |_server, port|
      client = h2c_client(port)
      begin
        wait_for_initial_http2_settings(client)
        updates = client.count_of_window_updates_received.get
        stream_id = client.send_request("POST", "/read-window", sends_body_later: true)
        client.send_body(stream_id, Bytes.new(16_385, 0x62_u8), ends_stream: false)
        select
        when handler.held_window_started.receive
        when timeout(3.seconds)
          fail "the handler never reached 16,383 bytes"
        end
        client.stream_send_window(stream_id).should eq 16_383
        client.count_of_window_updates_received.get.should eq updates
        handler.held_window_release.send(nil)
        select
        when handler.held_window_started.receive
        when timeout(3.seconds)
          fail "the handler never reached 16,384 bytes"
        end
        eventually { client.stream_send_window(stream_id) == 32_767 }.should be_true
        client.count_of_window_updates_received.get.should eq updates + 1
        handler.held_window_release.send(nil)
        client.response(stream_id).body_text.should eq "credited"
        client.send_body(stream_id, Bytes.empty)
      ensure
        handler.held_window_release.close
        client.close
      end
    end
  end

  it "sends GOAWAY NO_ERROR after a half-second PING deadline without an ACK (§6.7)" do
    config = http2_config(&.ping_timeout_seconds = 0.5)
    serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
      client = h2c_client(port)
      begin
        client.answers_pings = false
        client.send_request("POST", "/echo", sends_body_later: true)
        client.wait_until_closed(3.seconds).should be_true
        client.list_of_unanswered_pings.size.should eq 1
        client.list_of_goaways.last.error_code.should eq Mica::HTTP2::ErrorCode::NoError
      ensure
        client.close
      end
    end
  end
end

# Serves every connection to a loopback port with a bare `ServeConnection`
# under *policy*, handing each server-side connection to
# *accepted_connections*, for the block, which gets the port.
private def serving_http2_connections_under(policy : Amber::HTTP2::ConnectionPolicy,
                                            accepted_connections : Channel(Amber::HTTP2::ServeConnection), &)
  listener = TCPServer.new("127.0.0.1", 0)
  spawn(name: "http2 spec listener") do
    while socket = listener.accept?
      connection = Amber::HTTP2::ServeConnection.new(socket, HTTP2SpecHandler.new, policy)
      accepted_connections.send(connection)
      HTTP2ConnectionFiber.start(connection, "http2 spec connection")
    end
  end
  begin
    yield listener.local_address.port
  ensure
    listener.close
  end
end

module Amber::HTTP2
  describe "a connection with every timeout at one day, the longest accepted" do
    it "serves requests, and the deadline watchdog queues its day-long next check and keeps watching it" do
      config = http2_config do |settings|
        settings.preface_timeout_seconds = 86_400.0
        settings.idle_timeout_seconds = 86_400.0
        settings.header_timeout_seconds = 86_400.0
        settings.ping_timeout_seconds = 86_400.0
        settings.drain_timeout_seconds = 86_400.0
      end
      config.validate!
      policy = ConnectionPolicy.new(config)
      policy.idle_timeout.should eq 1.day
      accepted_connections = Channel(ServeConnection).new(1)
      serving_http2_connections_under(policy, accepted_connections) do |port|
        client = h2c_client(port)
        begin
          client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
          connection = SpecSignal.receive_or_fail(accepted_connections, "the server's HTTP/2 connection")
          # The watchdog's looks at the inline serve pass within about 100 ms;
          # the next one it queues is a day-long timeout away, added to
          # `Time.instant` in `DeadlineWatchdog#check`. A raise there would
          # end the watchdog fiber and drop the connection from its queue.
          settled = eventually do
            next_due_at = connection.watchdog_due_at
            !next_due_at.nil? && next_due_at - Time.instant > 1.hour && DeadlineWatchdog::INSTANCE.watches?(connection)
          end
          settled || fail "the watchdog never queued a day-long check of the connection"
          DeadlineWatchdog::INSTANCE.watches?(connection).should be_true
          client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
          client.list_of_goaways.should be_empty
        ensure
          client.close
        end
      end
    end
  end
end

private class RequestTrailersSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    body = context.request.body.try(&.gets_to_end) || ""
    trailer_value = context.request.headers["x-trailer"]? || "absent"
    context.response.content_type = "text/plain"
    context.response.print "body=#{body} trailer=#{trailer_value}"
  end
end

describe "Amber::HTTP2::DualProtocolServer push refusal and request trailers" do
  it "refuses a client PUSH_PROMISE frame with GOAWAY PROTOCOL_ERROR (§6.6)" do
    serving_http2(HTTP2SpecHandler.new) do |_server, port|
      client = h2c_client(port)
      begin
        wait_for_initial_http2_settings(client)
        client.write_frame(Mica::HTTP2::PushPromiseFrame.new(1_u32, 3_u32, Bytes.empty))
        client.wait_until_closed(5.seconds).should be_true
        client.list_of_goaways.last.error_code.should eq Mica::HTTP2::ErrorCode::ProtocolError
      ensure
        client.close
      end
    end
  end

  it "ends the request body cleanly on incoming request trailers without merging them into request.headers (§8.1)" do
    serving_http2(RequestTrailersSpecHandler.new) do |_server, port|
      client = h2c_client(port)
      begin
        stream_id = client.send_request("POST", "/trailers", [{"te", "trailers"}], sends_body_later: true)
        client.send_body(stream_id, "payload".to_slice, ends_stream: false)
        trailer_block = Mica::HPACK::Encoder.new.encode([Mica::HPACK::Header.new("x-trailer", "ignored", never_indexed: true)])
        client.write_frame(Mica::HTTP2::HeadersFrame.new(stream_id.to_u32, trailer_block, end_stream: true, end_headers: true))
        result = client.response(stream_id)
        result.status.should eq 200
        result.body_text.should eq "body=payload trailer=absent"
        client.list_of_goaways.should be_empty
      ensure
        client.close
      end
    end
  end
end

# Answers every request with "hello" and counts them, so a spec sees a
# request that reached the handler although its connection was refused.
private class CountHelloRequests
  include HTTP::Handler

  getter count_of_requests = Atomic(UInt32).new(0_u32)

  def call(context : HTTP::Server::Context) : Nil
    count_of_requests.add(1_u32)
    context.response.print "hello"
  end
end

# Serves *handler* on a loopback port bound with `bind_http2_only_tcp` for
# the block, which gets the port.
private def serving_http2_only(handler : HTTP::Handler, config : Amber::Configuration::HTTP2Config = Amber::Configuration::HTTP2Config.new, &)
  server = Amber::HTTP2::DualProtocolServer.new(handler, config)
  address = server.bind_http2_only_tcp("127.0.0.1", 0)
  spawn(name: "http2-only spec server") { server.listen }
  begin
    yield address.port
  ensure
    server.close
  end
end

# Opens a connection whose first bytes are *opening*.
private def http2_client_opening_with(port : Int32, opening : Bytes) : HTTP2TestClient
  client = HTTP2TestClient.new(TCPSocket.new("127.0.0.1", port), sends_preface: false)
  client.write_bytes(opening)
  client
end

# An empty SETTINGS frame and GET /hello on stream 1: what a client sends
# after its preface, so a server that let a wrong preface pass would run it.
private def settings_and_get_hello : Bytes
  list_of_headers = [::Mica::HPACK::Header.new(":method", "GET"), ::Mica::HPACK::Header.new(":scheme", "http"),
                     ::Mica::HPACK::Header.new(":authority", "localhost"), ::Mica::HPACK::Header.new(":path", "/hello")]
  block = ::Mica::HPACK::Encoder.new.encode(list_of_headers)
  ::Mica::HTTP2::SettingsFrame.new.to_slice(max_frame_size: 16_384) +
    ::Mica::HTTP2::HeadersFrame.new(1_u32, block, end_stream: true, end_headers: true).to_slice(max_frame_size: 16_384)
end

# Opens a connection with the smallest valid client preface, the 24 bytes
# and an empty SETTINGS frame, and expects "hello" from GET /hello.
private def expect_hello_after_preface_and_empty_settings(port : Int32) : Nil
  client = http2_client_opening_with(port, ::Mica::HTTP2::PREFACE)
  begin
    client.write_frame(::Mica::HTTP2::SettingsFrame.new)
    result = client.response(client.send_request("GET", "/hello"))
    result.status.should eq 200
    result.body_text.should eq "hello"
  ensure
    client.close
  end
end

# Sends *opening*, reads until the server closes, and returns the time that
# took and every GOAWAY received. The socket is bare because
# HTTP2TestClient would acknowledge the server's SETTINGS, and those bytes
# would continue the opening.
private def time_and_goaways_until_close(port : Int32, opening : Bytes) : {Time::Span, Array(::Mica::HTTP2::GoawayFrame)}
  silent = TCPSocket.new("127.0.0.1", port)
  begin
    silent.read_timeout = 5.seconds
    started_at = Time.instant
    silent.write(opening)
    silent.flush
    received = IO::Memory.new
    IO.copy(silent, received)
    elapsed = Time.instant - started_at

    parser = ::Mica::HTTP2::FrameParser.new(limits: ::Mica::HTTP2::FrameLimits::CLIENT, expect_preface: false)
    list_of_goaways = [] of ::Mica::HTTP2::GoawayFrame
    parser.feed(received.to_slice) do |frame|
      list_of_goaways << frame if frame.is_a?(::Mica::HTTP2::GoawayFrame)
    end
    {elapsed, list_of_goaways}
  ensure
    silent.close
  end
end

describe "Amber::HTTP2::DualProtocolServer#bind_http2_only_tcp after a valid preface" do
  it "closes a connection that sends no SETTINGS at the preface deadline with GOAWAY NO_ERROR and serves the next client (§3.4)" do
    handler = CountHelloRequests.new
    serving_http2_only(handler, http2_config(&.preface_timeout_seconds = 0.2)) do |port|
      elapsed, list_of_goaways = time_and_goaways_until_close(port, ::Mica::HTTP2::PREFACE)
      elapsed.should be >= 150.milliseconds
      list_of_goaways.map(&.error_code).should eq [::Mica::HTTP2::ErrorCode::NoError]
      handler.count_of_requests.get.should eq 0

      expect_hello_after_preface_and_empty_settings(port)
      handler.count_of_requests.get.should eq 1
    end
  end

  # The preface deadline lies beyond the read timeout of 5 seconds, so only
  # the shorter header deadline can close the connection in time.
  it "closes a connection that stops inside the preface at a shorter header deadline with GOAWAY NO_ERROR and serves the next client (§3.4)" do
    handler = CountHelloRequests.new
    config = http2_config do |settings|
      settings.preface_timeout_seconds = 30.0
      settings.header_timeout_seconds = 0.2
    end
    serving_http2_only(handler, config) do |port|
      elapsed, list_of_goaways = time_and_goaways_until_close(port, ::Mica::HTTP2::PREFACE[0, 23])
      elapsed.should be >= 150.milliseconds
      list_of_goaways.map(&.error_code).should eq [::Mica::HTTP2::ErrorCode::NoError]
      handler.count_of_requests.get.should eq 0

      expect_hello_after_preface_and_empty_settings(port)
      handler.count_of_requests.get.should eq 1
    end
  end

  {"after the whole preface" => ::Mica::HTTP2::PREFACE, "inside the preface" => ::Mica::HTTP2::PREFACE[0, 23]}.each do |place, first_bytes|
    it "closes a connection that falls silent #{place} at a shorter idle deadline with GOAWAY NO_ERROR (§3.4)" do
      handler = CountHelloRequests.new
      # The other two deadlines lie beyond the read timeout of 5 seconds.
      config = http2_config do |settings|
        settings.preface_timeout_seconds = 30.0
        settings.header_timeout_seconds = 30.0
        settings.idle_timeout_seconds = 0.3
      end
      serving_http2_only(handler, config) do |port|
        elapsed, list_of_goaways = time_and_goaways_until_close(port, first_bytes)
        elapsed.should be >= 250.milliseconds
        list_of_goaways.map(&.error_code).should eq [::Mica::HTTP2::ErrorCode::NoError]
        handler.count_of_requests.get.should eq 0
      end
    end
  end

  # SETTINGS is part of the preface, so its GOAWAY may be omitted too (§3.4).
  it "closes a connection whose first frame after the preface is not SETTINGS, with PROTOCOL_ERROR on every GOAWAY received (§3.4)" do
    handler = CountHelloRequests.new
    serving_http2_only(handler) do |port|
      ping = ::Mica::HTTP2::PingFrame.new(1_u64).to_slice(max_frame_size: 16_384)
      refused = http2_client_opening_with(port, ::Mica::HTTP2::PREFACE + ping + settings_and_get_hello)
      refused.wait_until_closed(5.seconds).should be_true
      refused.list_of_goaways.reject { |frame| frame.error_code == ::Mica::HTTP2::ErrorCode::ProtocolError }.should be_empty
      handler.count_of_requests.get.should eq 0

      expect_hello_after_preface_and_empty_settings(port)
      handler.count_of_requests.get.should eq 1
    end
  end

  # PING carries 8 bytes (§6.7); this one declares and sends 7.
  it "closes a connection whose first frame after the preface has an invalid length, with FRAME_SIZE_ERROR on every GOAWAY received (§4.2)" do
    handler = CountHelloRequests.new
    serving_http2_only(handler) do |port|
      short_ping = Bytes[0, 0, 7, 6, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7]
      refused = http2_client_opening_with(port, ::Mica::HTTP2::PREFACE + short_ping + settings_and_get_hello)
      refused.wait_until_closed(5.seconds).should be_true
      refused.list_of_goaways.reject { |frame| frame.error_code == ::Mica::HTTP2::ErrorCode::FrameSizeError }.should be_empty
      handler.count_of_requests.get.should eq 0

      expect_hello_after_preface_and_empty_settings(port)
      handler.count_of_requests.get.should eq 1
    end
  end

  # The refusals above may arrive without a frame. This one always brings
  # its GOAWAY, so it shows that the client reads the code Amber sends.
  it "answers DATA on stream 0 with GOAWAY PROTOCOL_ERROR and serves the next client (§6.1)" do
    handler = CountHelloRequests.new
    serving_http2_only(handler) do |port|
      client = http2_client_opening_with(port, ::Mica::HTTP2::PREFACE)
      client.write_frame(::Mica::HTTP2::SettingsFrame.new)
      wait_for_initial_http2_settings(client)
      client.write_bytes(Bytes[0, 0, 1, 0, 0, 0, 0, 0, 0, 0x61])
      client.wait_until_closed(5.seconds).should be_true
      client.list_of_goaways.map(&.error_code).should eq [::Mica::HTTP2::ErrorCode::ProtocolError]
      handler.count_of_requests.get.should eq 0

      expect_hello_after_preface_and_empty_settings(port)
      handler.count_of_requests.get.should eq 1
    end
  end
end

# Opens the client's next stream with *block* as its whole header block and
# END_STREAM; returns the stream id. A spec that uses this sends every
# request with it: the client's own encoder counts on the server having
# seen each block it encoded.
private def send_header_block(client : HTTP2TestClient, block : Bytes) : Int32
  stream_id, _ = client.encode_request("GET", "/")
  client.write_frame(Mica::HTTP2::HeadersFrame.new(stream_id.to_u32, block, end_stream: true, end_headers: true))
  stream_id
end

# Encodes *list_of_fields* in order as a header block that leaves the
# server's header table unchanged.
private def standalone_header_block(list_of_fields : Array({String, String})) : Bytes
  Mica::HPACK::Encoder.new.encode(list_of_fields.map { |name, value| Mica::HPACK::Header.new(name, value, never_indexed: true) })
end

# Serves the internal-server preset and sends one GET whose header block is
# 131,072 encoded bytes in HEADERS and 64 CONTINUATION frames, for the
# block, which gets the client and the stream id. *added_bytes* end the 64th
# CONTINUATION frame; an empty 65th ends the header block when *has_a_65th_frame*.
private def with_internal_preset_header_block(added_bytes : Bytes, has_a_65th_frame : Bool, &) : Nil
  config = http2_config(&.limits=(Amber::Configuration::HTTP2Config::LIMITS_INTERNAL_SERVER))
  serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
    client = h2c_client(port)
    begin
      wait_for_initial_http2_settings(client)
      stream_id, _ = client.encode_request("GET", "/")
      # GET, http, / and the authority a, then the field x with a
      # 131,059-byte value.
      block = Bytes[0x82, 0x86, 0x84, 0x01, 0x01, 0x61, 0x00, 0x01, 0x78, 0x7f, 0xf4, 0xfe, 0x07] + Bytes.new(131_059, 0x61_u8)
      block.size.should eq 131_072
      client.write_frame(Mica::HTTP2::HeadersFrame.new(stream_id.to_u32, block[0, 16_384], end_stream: true, end_headers: false))
      64.times do |index|
        is_64th_frame = index == 63
        part = block[16_384 + index * 1_792, 1_792]
        part += added_bytes if is_64th_frame
        client.write_frame(Mica::HTTP2::ContinuationFrame.new(stream_id.to_u32, part, end_headers: is_64th_frame && !has_a_65th_frame))
      end
      client.write_frame(Mica::HTTP2::ContinuationFrame.new(stream_id.to_u32, Bytes.empty, end_headers: true)) if has_a_65th_frame
      yield client, stream_id
    ensure
      client.close
    end
  end
end

describe "HTTP/2 header blocks under the internal-server preset (RFC 9113 §§6.10 and 10.5)" do
  context "at the boundary: 131,072 encoded bytes in HEADERS and 64 CONTINUATION frames" do
    it "takes the block, answers 431 for its decoded size and keeps serving the connection" do
      with_internal_preset_header_block(Bytes.empty, has_a_65th_frame: false) do |client, stream_id|
        client.response(stream_id).status.should eq 431
        client.response(send_header_block(client, Bytes[0x82, 0x86, 0x84])).body_text.should eq "hello"
        client.list_of_goaways.should be_empty
      end
    end
  end

  context "just past the boundary: one more encoded byte, or one more CONTINUATION frame" do
    { {"131,073 bytes in 64 CONTINUATION frames", Bytes[0x82], false},
     {"131,072 bytes in 65 CONTINUATION frames", Bytes.empty, true} }.each do |description, added_bytes, has_a_65th_frame|
      it "ends the connection with GOAWAY ENHANCE_YOUR_CALM for #{description}" do
        with_internal_preset_header_block(added_bytes, has_a_65th_frame) do |client, stream_id|
          client.wait_until_closed(5.seconds).should be_true
          client.list_of_goaways.map(&.error_code).should eq [Mica::HTTP2::ErrorCode::EnhanceYourCalm]
          client.stream(stream_id).header(":status").should be_nil
        end
      end
    end
  end
end

# Hands each request body to the spec, waits for a release, then answers
# with the count of the bytes left to read. A request with no body gets
# "hello".
private class HeldRequestBodySpecHandler
  include HTTP::Handler

  getter held_bodies = Channel(Amber::HTTP2::RequestBody).new(2)
  getter release = Channel(Nil).new(2)

  def call(context : HTTP::Server::Context) : Nil
    body = context.request.body
    if body.is_a?(Amber::HTTP2::RequestBody)
      held_bodies.send(body)
      release.receive?
      context.response.print body.gets_to_end.bytesize
    else
      context.response.print "hello"
    end
  end
end

# Spends a 65,535-byte connection window on two streams whose own windows
# are 40,000 bytes, 32,768 bytes on the first and 32,767 on the second, while
# both handlers hold their bodies unread; then runs the block, which gets
# the client, the handler and both stream ids.
private def with_a_spent_connection_window(&) : Nil
  config = http2_config do |settings|
    settings.initial_window_size = 40_000
    settings.connection_window_size = 65_535
  end
  handler = HeldRequestBodySpecHandler.new
  serving_http2(handler, config) do |_server, port|
    client = h2c_client(port)
    begin
      wait_for_initial_http2_settings(client)
      first_id = client.send_request("POST", "/held", sends_body_later: true)
      second_id = client.send_request("POST", "/held", sends_body_later: true)
      2.times { SpecSignal.receive_or_fail(handler.held_bodies, "a held request body") }
      client.send_body(first_id, Bytes.new(32_768, 0x61_u8), ends_stream: false)
      client.send_body(second_id, Bytes.new(32_767, 0x62_u8), ends_stream: false)
      # The answer shows that the server has read every DATA frame before it.
      client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
      yield client, handler, first_id, second_id
    ensure
      handler.release.close
      client.close
    end
  end
end

private def connection_send_window(client : HTTP2TestClient) : Int64
  client.@window_lock.synchronize { client.@connection_send_window }
end

describe "HTTP/2 connection window shared by two streams (RFC 9113 §§5.2 and 6.9.1)" do
  context "at the boundary: 65,535 unread bytes, the whole connection window" do
    it "keeps both streams open with no connection credit, and returns all of it once the handlers have read" do
      with_a_spent_connection_window do |client, handler, first_id, second_id|
        connection_send_window(client).should eq 0
        client.stream_send_window(first_id).should eq 7_232
        client.stream_send_window(second_id).should eq 7_233
        client.count_of_window_updates_received.get.should eq 0
        client.list_of_goaways.should be_empty

        # Both streams are still open, so the credit comes from the reads.
        2.times { handler.release.send(nil) }
        eventually { connection_send_window(client) == 65_535 }.should be_true

        {first_id, second_id}.each { |stream_id| client.write_frame(Mica::HTTP2::DataFrame.new(stream_id.to_u32, Bytes.empty, end_stream: true)) }
        client.response(first_id).body_text.should eq "32768"
        client.response(second_id).body_text.should eq "32767"
      end
    end
  end

  context "just past the boundary: one more byte, which the stream's own window still allows" do
    it "ends the connection with GOAWAY FLOW_CONTROL_ERROR and resets neither stream" do
      with_a_spent_connection_window do |client, _handler, first_id, second_id|
        client.write_frame(Mica::HTTP2::DataFrame.new(first_id.to_u32, Bytes[0x61], end_stream: false))
        client.wait_until_closed(5.seconds).should be_true
        client.list_of_goaways.map(&.error_code).should eq [Mica::HTTP2::ErrorCode::FlowControlError]
        {first_id, second_id}.each do |stream_id|
          client.stream(stream_id).reset_code.should be_nil
          client.stream(stream_id).header(":status").should be_nil
        end
      end
    end
  end
end

describe "HTTP/2 flow credit for a DATA frame the handler has begun to read (RFC 9113 §6.9)" do
  it "credits the whole frame at its first byte, keeps the rest in the view, and counts only the next frame as pending" do
    # Half of this window is one 16,384-byte frame, so each frame's credit
    # goes out at once.
    config = http2_config(&.initial_window_size=(32_768_u32))
    handler = HeldRequestBodySpecHandler.new
    serving_http2(handler, config) do |_server, port|
      client = h2c_client(port)
      begin
        wait_for_initial_http2_settings(client)
        stream_id = client.send_request("POST", "/held", sends_body_later: true)
        body = SpecSignal.receive_or_fail(handler.held_bodies, "the held request body")
        client.send_body(stream_id, Bytes.new(32_768, 0x61_u8), ends_stream: false)
        client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
        # The connection copies the frames out of its read buffer before it
        # reads the socket again.
        eventually { body.@lent_chunk_count == 0 }.should be_true
        {body.@view.size, body.@buffered_bytesize}.should eq({0, 32_768})
        client.stream_send_window(stream_id).should eq 0

        # The handler waits, so this fiber is the body's only reader.
        body.read_byte.should eq 0x61_u8
        {body.@view.size, body.@buffered_bytesize}.should eq({16_383, 16_384})
        eventually { client.stream_send_window(stream_id) == 16_384 }.should be_true

        body.read_fully(Bytes.new(16_383))
        {body.@view.size, body.@buffered_bytesize}.should eq({0, 16_384})
        client.stream_send_window(stream_id).should eq 16_384

        body.read_fully(Bytes.new(16_384))
        {body.@view.size, body.@buffered_bytesize}.should eq({0, 0})
        eventually { client.stream_send_window(stream_id) == 32_768 }.should be_true

        client.write_frame(Mica::HTTP2::DataFrame.new(stream_id.to_u32, Bytes.empty, end_stream: true))
        handler.release.send(nil)
        client.response(stream_id).body_text.should eq "0"
      ensure
        handler.release.close
        client.close
      end
    end
  end
end

describe "HTTP/2 request field checks before dispatch (RFC 9113 §§8.2.1 and 8.3.1)" do
  complete_request = [{":method", "GET"}, {":scheme", "http"}, {":authority", "example.test"}, {":path", "/counted"}]

  context "at the boundary: method, scheme and path before the first regular field" do
    it "gives the handler Host from :authority" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        begin
          list_of_fields = complete_request.first(3) + [{":path", "/request_fields"}, {"accept", "*/*"}]
          result = client.response(send_header_block(client, standalone_header_block(list_of_fields)))
          result.status.should eq 200
          result.body_text.lines.sort.should eq ["Host=example.test", "accept=*/*"]
        ensure
          client.close
        end
      end
    end
  end

  context "just past the boundary: one pseudo-field missing, repeated or late" do
    {
      {"no :method", complete_request.reject { |name, _| name == ":method" }},
      {"no :scheme", complete_request.reject { |name, _| name == ":scheme" }},
      {"no :path", complete_request.reject { |name, _| name == ":path" }},
      {":method twice", complete_request + [{":method", "GET"}]},
      {":scheme twice", complete_request + [{":scheme", "http"}]},
      {":authority twice", complete_request + [{":authority", "example.test"}]},
      {":path twice", complete_request + [{":path", "/counted"}]},
      {"a regular field first", [{"accept", "*/*"}] + complete_request},
    }.each do |description, list_of_fields|
      it "resets a request with #{description} before any handler runs, and serves the next stream" do
        handler = HTTP2SpecHandler.new
        serving_http2(handler) do |_server, port|
          client = h2c_client(port)
          begin
            refused = client.response(send_header_block(client, standalone_header_block(list_of_fields)))
            refused.reset_code.should eq Mica::HTTP2::ErrorCode::ProtocolError.value
            refused.header(":status").should be_nil
            handler.counted_calls.get.should eq 0

            accepted = client.response(send_header_block(client, standalone_header_block(complete_request)))
            accepted.status.should eq 200
            accepted.body_text.should eq "counted"
            handler.counted_calls.get.should eq 1
            client.list_of_goaways.should be_empty
          ensure
            client.close
          end
        end
      end
    end
  end

  context "just past the boundary: a field value with one byte HTTP/2 refuses" do
    {
      {"a NUL", "a\u0000b"}, {"a CR", "a\rb"}, {"an LF", "a\nb"},
      {"a leading space", " a"}, {"a leading tab", "\ta"},
      {"a trailing space", "a "}, {"a trailing tab", "a\t"},
    }.each do |description, value|
      it "resets a request whose value has #{description} before any handler runs, and serves the stream beside it" do
        handler = HTTP2SpecHandler.new
        serving_http2(handler) do |_server, port|
          client = h2c_client(port)
          begin
            sibling_id = client.send_request("POST", "/echo", sends_body_later: true)
            refused = client.response(client.send_request("GET", "/counted", [{"x-note", value}]))
            refused.reset_code.should eq Mica::HTTP2::ErrorCode::ProtocolError.value
            refused.header(":status").should be_nil

            client.send_body(sibling_id, "ping".to_slice)
            sibling = client.response(sibling_id)
            sibling.status.should eq 200
            sibling.body_text.should eq "POST ping"
            handler.counted_calls.get.should eq 0
            client.list_of_goaways.should be_empty
          ensure
            client.close
          end
        end
      end
    end
  end

  context "at the boundary: a field name with 0x21 and 0x7e, the first and last visible bytes" do
    it "gives the handler the field" do
      serving_http2(HTTP2SpecHandler.new) do |_server, port|
        client = h2c_client(port)
        begin
          list_of_fields = complete_request.first(3) + [{":path", "/request_fields"}, {"x!~note", "a"}]
          result = client.response(send_header_block(client, standalone_header_block(list_of_fields)))
          result.status.should eq 200
          result.body_text.lines.sort.should eq ["Host=example.test", "x!~note=a"]
        ensure
          client.close
        end
      end
    end
  end

  context "just past the boundary: a field name with one byte HTTP/2 refuses" do
    {
      {"a NUL", "x\u0000note"}, {"a space", "x note"}, {"the byte 0x7f", "x\u007Fnote"},
      {"the byte 0x80", "x\x80note"}, {"the byte 0xff", "x\xFFnote"}, {"a colon after the first byte", "x:note"},
    }.each do |description, name|
      it "resets a request whose field name has #{description} before any handler runs, and serves the next stream" do
        handler = HTTP2SpecHandler.new
        serving_http2(handler) do |_server, port|
          client = h2c_client(port)
          begin
            refused = client.response(send_header_block(client, standalone_header_block(complete_request + [{name, "a"}])))
            refused.reset_code.should eq Mica::HTTP2::ErrorCode::ProtocolError.value
            refused.header(":status").should be_nil
            handler.counted_calls.get.should eq 0

            accepted = client.response(send_header_block(client, standalone_header_block(complete_request)))
            accepted.status.should eq 200
            handler.counted_calls.get.should eq 1
            client.list_of_goaways.should be_empty
          ensure
            client.close
          end
        end
      end
    end
  end
end
