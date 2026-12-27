require "../../../spec_helper"

# Answers the paths the client specs use.
private class ClientSpecHandler
  include HTTP::Handler

  CHUNK_BYTESIZE = 16_384
  PLAIN_TEXT     = "Amber speaks HTTP/2. " * 400

  # Handler calls running at once, and the most seen together.
  getter running = Atomic(Int32).new(0)
  getter most_running = Atomic(Int32).new(0)

  def call(context : HTTP::Server::Context)
    request = context.request
    response = context.response
    case request.path
    when "/hello"
      response.content_type = "text/plain"
      response.print "hello"
    when "/echo"
      body = request.body.try(&.gets_to_end) || ""
      response.headers["X-Method"] = request.method
      response.headers["X-Body-Bytesize"] = body.bytesize.to_s
      response.headers["X-Content-Length"] = request.headers["Content-Length"]? || "none"
      response.print body
    when "/request_headers"
      response.print "authority=#{request.headers["Host"]?} accept-encoding=#{request.headers["Accept-Encoding"]?} " \
                     "custom=#{request.headers["X-Custom"]?} cookie=#{request.headers["Cookie"]?}"
    when "/large"
      bytesize = request.query_params["bytesize"].to_i
      written = 0
      while written < bytesize
        count = Math.min(CHUNK_BYTESIZE, bytesize - written)
        offset = written
        response.write(Bytes.new(count) { |index| ((offset + index) % 251).to_u8 })
        written += count
      end
    when "/empty"
      response.status_code = 204
    when "/not_modified"
      response.status_code = 304
      response.headers["ETag"] = %("v1")
    when "/gzip"
      response.headers["Content-Encoding"] = "gzip"
      response.write(::Mica::Gzip.encode(PLAIN_TEXT.to_slice))
    when "/deflate"
      response.headers["Content-Encoding"] = "deflate"
      response.write(::Mica::Zlib.encode(PLAIN_TEXT.to_slice))
    when "/br"
      response.headers["Content-Encoding"] = "br"
      response.write(::Mica::Brotli.encode(PLAIN_TEXT.to_slice))
    when "/counted"
      now_running = running.add(1) + 1
      loop do
        most = most_running.get
        break if now_running <= most
        break if most_running.compare_and_set(most, now_running)[1]
      end
      sleep 20.milliseconds
      running.sub(1)
      response.print "n=#{request.query_params["n"]?}"
    else
      response.status_code = 404
      response.print "not found"
    end
  end
end

# Serves *handler* with a `DualProtocolServer` on a loopback port for the
# block, which gets the port.
private def serving_client_spec(handler : HTTP::Handler, config : Amber::Configuration::HTTP2Config = Amber::Configuration::HTTP2Config.new, &)
  server = Amber::HTTP2::DualProtocolServer.new(handler, config)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "http2 client spec server") { server.listen }
  begin
    yield address.port
  ensure
    server.close unless server.closed?
  end
end

private def h2c_client(port : Int32) : Amber::HTTP2::Client
  Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true)
end

private def large_body(bytesize : Int32) : Bytes
  Bytes.new(bytesize) { |index| (index % 251).to_u8 }
end

describe Amber::HTTP2::Client do
  describe "#get" do
    it "fetches a response over h2c with prior knowledge" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        response = client.get("/hello")
        response.status_code.should eq 200
        response.body.should eq "hello"
        response.headers["Content-Type"].should eq "text/plain"
        response.version.should eq "HTTP/2"
        client.protocol.should eq Amber::HTTP2::Client::Protocol::HTTP2
        client.close
      end
    end

    it "sends :authority from the origin and the caller's fields with lowercase names" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        headers = HTTP::Headers{"X-Custom" => "yes", "Connection" => "keep-alive", "Cookie" => "a=1"}
        response = client.get("/request_headers", headers: headers)
        response.body.should eq "authority=127.0.0.1:#{port} accept-encoding=gzip, deflate, br custom=yes cookie=a=1"
        client.close
      end
    end

    it "reads a 3 MiB response, past the stream and connection windows it opened" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        bytesize = 3 * 1_048_576
        response = client.get("/large?bytesize=#{bytesize}")
        response.status_code.should eq 200
        response.body.to_slice.should eq large_body(bytesize)
        client.close
      end
    end

    it "streams the body through body_io in the block form" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        bytesize = 2 * 1_048_576
        total = 0
        client.get("/large?bytesize=#{bytesize}") do |response|
          buffer = Bytes.new(4096)
          while (count = response.body_io.read(buffer)) > 0
            total += count
          end
        end
        total.should eq bytesize
        client.get("/hello").body.should eq "hello"
        client.close
      end
    end

    it "keeps the connection usable after a block that leaves the body unread" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        client.get("/large?bytesize=#{2 * 1_048_576}") do |response|
          response.body_io.read(Bytes.new(10))
        end
        client.get("/hello").body.should eq "hello"
        client.close
      end
    end

    it "carries 100 concurrent requests on one connection" do
      handler = ClientSpecHandler.new
      serving_client_spec(handler) do |port|
        client = h2c_client(port)
        results = Channel(String).new(100)
        100.times do |index|
          spawn { results.send(client.get("/counted?n=#{index}").body) }
        end
        list_of_bodies = Array.new(100) { results.receive }
        list_of_bodies.sort.should eq (0...100).map { |index| "n=#{index}" }.sort
        handler.most_running.get.should be > 1
        client.close
      end
    end

    it "waits for a free stream when the server allows one at a time" do
      handler = ClientSpecHandler.new
      config = Amber::Configuration::HTTP2Config.new
      config.max_concurrent_streams = 1
      serving_client_spec(handler, config) do |port|
        client = h2c_client(port)
        # A first request learns the server's limit.
        client.get("/hello").body.should eq "hello"
        results = Channel(String).new(20)
        20.times do |index|
          spawn { results.send(client.get("/counted?n=#{index}").body) }
        end
        Array.new(20) { results.receive }.size.should eq 20
        handler.most_running.get.should eq 1
        client.close
      end
    end
  end

  describe "#post" do
    it "sends a 200 KiB body, waiting for the server's windows" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        body = String.new(large_body(200 * 1024).map { |byte| (byte % 26 + 97).to_u8 })
        response = client.post("/echo", body: body)
        response.status_code.should eq 200
        response.headers["X-Method"].should eq "POST"
        response.headers["X-Content-Length"].should eq (200 * 1024).to_s
        response.body.should eq body
        client.close
      end
    end

    it "streams a body from an IO" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        reader, writer = IO.pipe
        spawn do
          10.times { writer.write(Bytes.new(10_000, 'z'.ord.to_u8)) }
          writer.close
        end
        response = client.post("/echo", body: reader)
        response.headers["X-Body-Bytesize"].should eq "100000"
        response.headers["X-Content-Length"].should eq "none"
        client.close
      end
    end

    it "sends content-length 0 for a POST without a body" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        response = client.post("/echo")
        response.headers["X-Content-Length"].should eq "0"
        response.body.should eq ""
        client.close
      end
    end
  end

  describe "#head" do
    it "returns the headers without a body" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        response = client.head("/hello")
        response.status_code.should eq 200
        response.body.should eq ""
        client.close
      end
    end
  end

  describe "#exec" do
    context "at the boundary: the configured response budget" do
      it "buffers zero bytes of a 200 response and exactly a thousand bytes at the raised cap" do
        serving_client_spec(ClientSpecHandler.new) do |port|
          client = h2c_client(port)
          begin
            client.max_response_body_bytesize = 0_i64
            empty = client.get("/large?bytesize=0")
            empty.status_code.should eq 200
            empty.body?.should eq ""
            client.max_response_body_bytesize = 1_000_i64
            client.get("/large?bytesize=1000").body.to_slice.should eq large_body(1_000)
          ensure
            client.close
          end
        end
      end
    end

    context "just past the boundary: one more response byte" do
      it "refuses the first byte at zero and the thousand-and-first byte at a thousand" do
        serving_client_spec(ClientSpecHandler.new) do |port|
          client = h2c_client(port)
          begin
            client.max_response_body_bytesize = 0_i64
            error = expect_raises(Amber::HTTP2::Client::ResponseTooLargeError) { client.get("/large?bytesize=1") }
            error.message.should eq "The response body is larger than max_response_body_bytesize (0 bytes)"
            client.max_response_body_bytesize = 1_000_i64
            error = expect_raises(Amber::HTTP2::Client::ResponseTooLargeError) { client.get("/large?bytesize=1001") }
            error.message.should eq "The response body is larger than max_response_body_bytesize (1000 bytes)"
            client.get("/hello").body.should eq "hello"
          ensure
            client.close
          end
        end
      end
    end

    it "returns 204 and 304 without a body" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        empty = client.get("/empty")
        empty.status_code.should eq 204
        empty.body?.should be_nil
        not_modified = client.get("/not_modified")
        not_modified.status_code.should eq 304
        not_modified.headers["ETag"].should eq %("v1")
        not_modified.body?.should be_nil
        client.close
      end
    end

    it "decodes gzip, deflate and Brotli responses" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        {"/gzip", "/deflate", "/br"}.each do |path|
          response = client.get(path)
          response.body.should eq ClientSpecHandler::PLAIN_TEXT
          response.headers["Content-Encoding"]?.should be_nil
        end
        client.close
      end
    end

    it "leaves a coded response as it is when the caller set Accept-Encoding" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        response = client.get("/gzip", headers: HTTP::Headers{"Accept-Encoding" => "gzip"})
        response.headers["Content-Encoding"].should eq "gzip"
        response.body.to_slice.should eq ::Mica::Gzip.encode(ClientSpecHandler::PLAIN_TEXT.to_slice)
        client.close
      end
    end

    it "leaves a coded response as it is when decompress is off" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        client.decompress = false
        response = client.get("/request_headers")
        response.body.should contain "accept-encoding= "
        client.close
      end
    end

    it "opens a new connection after close" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = h2c_client(port)
        client.get("/hello").body.should eq "hello"
        client.close
        client.get("/hello").body.should eq "hello"
        client.close
      end
    end
  end

  describe "#protocol" do
    it "speaks HTTP/1.1 in plaintext without h2c, with the same response shape" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port)
        client.protocol.should be_nil
        response = client.get("/hello")
        response.body.should eq "hello"
        response.version.should eq "HTTP/1.1"
        client.protocol.should eq Amber::HTTP2::Client::Protocol::HTTP1_1
        client.post("/echo", body: "ping").body.should eq "ping"
        client.get("/br").body.should eq ClientSpecHandler::PLAIN_TEXT
        client.get("/empty").status_code.should eq 204
        client.close
      end
    end
  end

  describe ".new" do
    context "at the boundary: the largest values of the public signed options" do
      it "preserves both limits without truncating either" do
        client = Amber::HTTP2::Client.new("localhost", max_retries: Int32::MAX, max_response_body_bytesize: Int64::MAX)
        client.max_retries.should be_a(UInt32)
        client.max_retries.should eq Int32::MAX
        client.max_response_body_bytesize.should be_a(UInt64)
        client.max_response_body_bytesize.should eq Int64::MAX
      end
    end

    context "just past the boundary: a negative read deadline" do
      it "refuses a negative span before connecting" do
        error = expect_raises(ArgumentError) do
          Amber::HTTP2::Client.new("localhost", read_timeout: -1.nanosecond)
        end
        error.message.should eq "read_timeout must be positive"
      end
    end

    it "takes an http URI" do
      client = Amber::HTTP2::Client.new(URI.parse("http://example.com:8080/x"))
      client.host.should eq "example.com"
      client.port.should eq 8080
      client.uses_tls?.should be_false
    end

    it "raises a connection failure for a closed port" do
      server = TCPServer.new("127.0.0.1", 0)
      port = server.local_address.port
      server.close
      client = h2c_client(port)
      refusal = "Error connecting to '127.0.0.1:#{port}': Connection refused"
      {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
        expect_raises(Amber::HTTP2::Client::ConnectionFailedError, "Connecting to 127.0.0.1:#{port} failed: #{refusal}") { client.get("/") }
      {% else %}
        # Before Crystal 1.22.0 a refusal that arrives after `connect(2)`
        # returned `EINPROGRESS` is misreported on macOS (see
        # `ClosedPortHelper#expect_nothing_listening_on`): before 1.21.1
        # `TCPSocket.new` returns an unconnected socket and the client's
        # `tcp_nodelay=` fails with EINVAL (crystal-lang/crystal#17436); in
        # 1.21.1 the error names a stale errno (crystal-lang/crystal#17619).
        # A refusal `connect(2)` reports at once still comes through.
        late_refusal_causes = {% if compare_versions(Crystal::VERSION, "1.21.1") >= 0 %}
                                ["Error connecting to '127.0.0.1:#{port}': Operation now in progress",
                                 "Error connecting to '127.0.0.1:#{port}': Resource temporarily unavailable"]
                              {% else %}
                                ["setsockopt 1: Invalid argument"]
                              {% end %}
        error = expect_raises(Amber::HTTP2::Client::ConnectionFailedError) { client.get("/") }
        ([refusal] + late_refusal_causes).map { |cause| "Connecting to 127.0.0.1:#{port} failed: #{cause}" }.should contain(error.message)
      {% end %}
    end
  end
end

describe Amber::HTTP2::Client do
  # RFC 9113 §8.7. The local limit is checked before opening a socket.
  describe "#max_retries=" do
    it "accepts a valid max_retries before opening a connection" do
      client = Amber::HTTP2::Client.new("localhost", max_retries: 3)
      client.max_retries.should eq 3
      client.protocol.should be_nil
    end

    context "at the boundary: 0" do
      it "accepts the lowest usable max_retries" do
        client = Amber::HTTP2::Client.new("localhost")
        client.max_retries = 0
        client.max_retries.should eq 0
      end
    end

    context "just past the boundary: -1" do
      it "rejects an invalid initial max_retries" do
        error = expect_raises(ArgumentError) do
          Amber::HTTP2::Client.new("localhost", max_retries: -1)
        end
        error.message.should eq "max_retries must be nonnegative"
      end

      it "preserves the previous max_retries when assignment fails" do
        client = Amber::HTTP2::Client.new("localhost", max_retries: 3)
        error = expect_raises(ArgumentError) { client.max_retries = -1 }
        error.message.should eq "max_retries must be nonnegative"
        client.max_retries.should eq 3
      end
    end
  end

  # RFC 9113 §10.5. The local limit is checked before opening a socket.
  describe "#max_response_body_bytesize=" do
    it "accepts a valid max_response_body_bytesize before opening a connection" do
      client = Amber::HTTP2::Client.new("localhost", max_response_body_bytesize: 1_000_i64)
      client.max_response_body_bytesize.should eq 1_000_i64
      client.protocol.should be_nil
    end

    context "at the boundary: 0_i64" do
      it "accepts the lowest usable max_response_body_bytesize" do
        client = Amber::HTTP2::Client.new("localhost")
        client.max_response_body_bytesize = 0_i64
        client.max_response_body_bytesize.should eq 0_i64
      end
    end

    context "just past the boundary: -1_i64" do
      it "rejects an invalid initial max_response_body_bytesize" do
        error = expect_raises(ArgumentError) do
          Amber::HTTP2::Client.new("localhost", max_response_body_bytesize: -1_i64)
        end
        error.message.should eq "max_response_body_bytesize must be nonnegative"
      end

      it "preserves the previous max_response_body_bytesize when assignment fails" do
        client = Amber::HTTP2::Client.new("localhost", max_response_body_bytesize: 1_000_i64)
        error = expect_raises(ArgumentError) { client.max_response_body_bytesize = -1_i64 }
        error.message.should eq "max_response_body_bytesize must be nonnegative"
        client.max_response_body_bytesize.should eq 1_000_i64
      end
    end
  end

  # RFC 9113 §6.7. The local limit is checked before opening a socket.
  describe "#read_timeout=" do
    it "accepts a valid read_timeout before opening a connection" do
      client = Amber::HTTP2::Client.new("localhost", read_timeout: 500.milliseconds)
      client.read_timeout.should eq 500.milliseconds
      client.protocol.should be_nil
    end

    context "at the boundary: 1.nanosecond" do
      it "accepts the lowest usable read_timeout" do
        client = Amber::HTTP2::Client.new("localhost")
        client.read_timeout = 1.nanosecond
        client.read_timeout.should eq 1.nanosecond
      end
    end

    context "at the boundary: the largest supported read timeout" do
      it "uses the maximum on a real request at construction and after assignment" do
        serving_client_spec(ClientSpecHandler.new) do |port|
          maximum = 2_147_483_647.milliseconds
          client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, read_timeout: maximum)
          begin
            client.request_timeout.should be_nil
            client.read_timeout.should eq maximum
            client.get("/hello").body.should eq "hello"
            client.read_timeout = 1.nanosecond
            client.read_timeout = maximum
            client.read_timeout.should eq maximum
            client.get("/hello").status_code.should eq 200
          ensure
            client.close
          end
        end
      end
    end

    {2_147_483_647.milliseconds + 1.nanosecond, Time::Span::MAX}.each do |too_long|
      it "refuses #{too_long} at construction and preserves the last valid timeout" do
        expected = "read_timeout must be at most 2147483647 milliseconds"
        initial = expect_raises(ArgumentError) do
          Amber::HTTP2::Client.new("localhost", read_timeout: too_long)
        end
        initial.message.should eq expected
        client = Amber::HTTP2::Client.new("localhost", read_timeout: 1.second)
        assigned = expect_raises(ArgumentError) { client.read_timeout = too_long }
        assigned.message.should eq expected
        client.read_timeout.should eq 1.second
        client.protocol.should be_nil
      end
    end

    context "just past the boundary: 0.seconds" do
      it "rejects an invalid initial read_timeout" do
        error = expect_raises(ArgumentError) do
          Amber::HTTP2::Client.new("localhost", read_timeout: 0.seconds)
        end
        error.message.should eq "read_timeout must be positive"
      end

      it "preserves the previous read_timeout when assignment fails" do
        client = Amber::HTTP2::Client.new("localhost", read_timeout: 500.milliseconds)
        error = expect_raises(ArgumentError) { client.read_timeout = 0.seconds }
        error.message.should eq "read_timeout must be positive"
        client.read_timeout.should eq 500.milliseconds
      end
    end
  end

  it "rejects a negative read timeout" do
    client = Amber::HTTP2::Client.new("localhost")
    error = expect_raises(ArgumentError) { client.read_timeout = -1.nanosecond }
    error.message.should eq "read_timeout must be positive"
  end
end

require "../../../support/http2_hostile_server"

# Lets a spec count how often the watchdog of a connection looks at its
# deadlines.
class Amber::HTTP2::Client::Connection
  getter spec_count_of_deadline_checks : UInt32 = 0_u32

  private def check_deadlines : Time::Span?
    @spec_count_of_deadline_checks += 1_u32
    previous_def
  end
end

class Amber::HTTP2::Client
  def spec_count_of_deadline_checks : UInt32
    connection = @connection_lock.synchronize { @connection }
    raise "the client has no HTTP/2 connection" unless connection
    connection.spec_count_of_deadline_checks
  end
end

# When a server read a GOAWAY, and the frame.
private record GoawayArrival, frame : Mica::HTTP2::GoawayFrame, arrived_at : Time::Instant

# A server that answers "ok", after *slow_answer_time* for the path `/slow`,
# and sends each GOAWAY it reads to *arrivals*.
private def goaway_watching_server(arrivals : Channel(GoawayArrival), slow_answer_time : Time::Span = Time::Span.zero) : HTTP2HostileServer
  HTTP2HostileServer.new do |peer, _index|
    peer.send_settings
    while frame = peer.next_frame
      arrivals.send(GoawayArrival.new(frame, Time.instant)) if frame.is_a?(Mica::HTTP2::GoawayFrame)
      if request = peer.take_request(frame)
        sleep slow_answer_time if request.path == "/slow"
        peer.respond(request.stream_id, body: "ok")
      end
    end
  end
end

private def wait_for_goaway(arrivals : Channel(GoawayArrival)) : GoawayArrival
  select
  when arrival = arrivals.receive
    arrival
  when timeout(5.seconds)
    fail "no GOAWAY arrived within 5 s"
  end
end

# RFC 9113 section 9.1: a client may close an idle connection, and sends
# GOAWAY first. The PING timeout stays at its default of 20 s, far past the
# 5 s these examples wait.
describe "Amber::HTTP2::Client idle timeout" do
  it "sends GOAWAY at the idle timeout after the last response, and the next request opens a new connection" do
    arrivals = Channel(GoawayArrival).new(4)
    server = goaway_watching_server(arrivals)
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true, idle_timeout: 300.milliseconds)
    begin
      started_at = Time.instant
      client.get("/").body.should eq "ok"
      arrival = wait_for_goaway(arrivals)
      arrival.frame.error_code.should eq Mica::HTTP2::ErrorCode::NoError
      (arrival.arrived_at - started_at).should be >= 300.milliseconds
      client.get("/").body.should eq "ok"
      server.connection_count.get.should eq 2
    ensure
      client.close
      server.close
    end
  end

  it "keeps the connection for a request that starts before the idle timeout and ends after it" do
    arrivals = Channel(GoawayArrival).new(4)
    server = goaway_watching_server(arrivals, slow_answer_time: 700.milliseconds)
    client = Amber::HTTP2::Client.new("127.0.0.1", server.port, h2c: true, idle_timeout: 800.milliseconds)
    begin
      client.get("/").body.should eq "ok"
      sleep 200.milliseconds
      started_at = Time.instant
      client.get("/slow").body.should eq "ok"
      server.connection_count.get.should eq 1
      # The idle time counts again from the end of the second request.
      arrival = wait_for_goaway(arrivals)
      (arrival.arrived_at - started_at).should be >= 1.5.seconds
    ensure
      client.close
      server.close
    end
  end

  it "leaves the watchdog asleep while another request is still open" do
    server = goaway_watching_server(Channel(GoawayArrival).new(4))
    client = h2c_client(server.port)
    begin
      client.get("/held") do |_response|
        client.get("/").body.should eq "ok"
        sleep 50.milliseconds
        count = client.spec_count_of_deadline_checks
        5.times { client.get("/").body.should eq "ok" }
        sleep 50.milliseconds
        client.spec_count_of_deadline_checks.should eq count
      end
    ensure
      client.close
      server.close
    end
  end
end

private LONGEST_CLIENT_TIMEOUT = 2_147_483_647.milliseconds

describe "Amber::HTTP2::Client timeout values" do
  {% for setting in %w(connect_timeout read_timeout idle_timeout ping_timeout response_head_timeout body_read_timeout request_timeout) %}
    {1.nanosecond, LONGEST_CLIENT_TIMEOUT}.each do |value|
      it "takes {{ setting.id }} #{value} in the constructor and through the setter" do
        Amber::HTTP2::Client.new("localhost", {{ setting.id }}: value).{{ setting.id }}.should eq value
        client = Amber::HTTP2::Client.new("localhost")
        client.{{ setting.id }} = value
        client.{{ setting.id }}.should eq value
      end
    end

    { {-1.nanosecond, "{{ setting.id }} must be positive"},
     {Time::Span.zero, "{{ setting.id }} must be positive"},
     {LONGEST_CLIENT_TIMEOUT + 1.nanosecond, "{{ setting.id }} must be at most 2147483647 milliseconds"},
     {Time::Span::MAX, "{{ setting.id }} must be at most 2147483647 milliseconds"},
    }.each do |value, message|
      it "refuses {{ setting.id }} #{value} in the constructor, and in the setter, which keeps the last value" do
        error = expect_raises(ArgumentError) { Amber::HTTP2::Client.new("localhost", {{ setting.id }}: value) }
        error.message.should eq message
        client = Amber::HTTP2::Client.new("localhost", {{ setting.id }}: 1.second)
        error = expect_raises(ArgumentError) { client.{{ setting.id }} = value }
        error.message.should eq message
        client.{{ setting.id }}.should eq 1.second
      end
    end
  {% end %}

  {% for setting in %w(response_head_timeout body_read_timeout request_timeout) %}
    it "takes nil for {{ setting.id }}, its default" do
      Amber::HTTP2::Client.new("localhost").{{ setting.id }}.should be_nil
      client = Amber::HTTP2::Client.new("localhost", {{ setting.id }}: 1.second)
      client.{{ setting.id }} = nil
      client.{{ setting.id }}.should be_nil
      Amber::HTTP2::Client.new("localhost", {{ setting.id }}: nil).{{ setting.id }}.should be_nil
    end
  {% end %}

  # A property only: the constructor has no such option.
  {1.nanosecond, LONGEST_CLIENT_TIMEOUT}.each do |value|
    it "takes http1_idle_timeout #{value}" do
      client = Amber::HTTP2::Client.new("localhost")
      client.http1_idle_timeout.should eq 30.seconds
      client.http1_idle_timeout = value
      client.http1_idle_timeout.should eq value
    end
  end

  { {-1.nanosecond, "http1_idle_timeout must be positive"},
   {Time::Span.zero, "http1_idle_timeout must be positive"},
   {LONGEST_CLIENT_TIMEOUT + 1.nanosecond, "http1_idle_timeout must be at most 2147483647 milliseconds"},
   {Time::Span::MAX, "http1_idle_timeout must be at most 2147483647 milliseconds"},
  }.each do |value, message|
    it "refuses http1_idle_timeout #{value} and keeps the last value" do
      client = Amber::HTTP2::Client.new("localhost")
      client.http1_idle_timeout = 1.second
      error = expect_raises(ArgumentError) { client.http1_idle_timeout = value }
      error.message.should eq message
      client.http1_idle_timeout.should eq 1.second
    end
  end

  {false, true}.each do |uses_h2c|
    it "answers requests with every timeout at its largest value (h2c: #{uses_h2c})" do
      serving_client_spec(ClientSpecHandler.new) do |port|
        longest = LONGEST_CLIENT_TIMEOUT
        client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: uses_h2c, connect_timeout: longest, read_timeout: longest,
          request_timeout: longest, response_head_timeout: longest, body_read_timeout: longest,
          idle_timeout: longest, ping_timeout: longest)
        client.http1_idle_timeout = longest
        2.times { client.get("/hello").body.should eq "hello" }
        client.close
      end
    end
  end
end

require "../../../support/http2_held_connection_setup"

# RFC 9113 section 9.1: a connection attempt that gets no answer ends at
# `connect_timeout` with `TimeoutError`.
describe "Amber::HTTP2::Client connect_timeout" do
  it "ends an unanswered connection attempt at connect_timeout with TimeoutError" do
    server = goaway_watching_server(Channel(GoawayArrival).new(4))
    port = server.port
    client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true, connect_timeout: 200.milliseconds)
    begin
      Amber::HTTP2::Client::UpstreamSocket.spec_silent_port = port.to_u16
      started_at = Time.instant
      error = expect_raises(Amber::HTTP2::Client::TimeoutError) { client.get("/") }
      elapsed = Time.instant - started_at
      error.message.should eq "Connecting to 127.0.0.1:#{port} took longer than 00:00:00.200000000"
      elapsed.should be >= 200.milliseconds
      # `connect_timeout` is 200 ms here (default is 10 s), proving the configured value is used.
      elapsed.should be < 5.seconds
      Amber::HTTP2::Client::UpstreamSocket.spec_silent_port = nil
      client.get("/").body.should eq "ok"
    ensure
      Amber::HTTP2::Client::UpstreamSocket.spec_silent_port = nil
      client.close
      server.close
    end
  end
end
