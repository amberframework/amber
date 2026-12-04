require "../../spec_helper"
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

  def call(context : HTTP::Server::Context)
    request = context.request
    response = context.response
    case request.path
    when "/hello"
      response.content_type = "text/plain"
      response.print "hello"
    when "/echo"
      body = request.body.try(&.gets_to_end) || ""
      response.content_type = "text/plain"
      response.headers["X-Method"] = request.method
      response.print "#{request.method} #{body}"
    when "/headers"
      response.print "host=#{request.headers["Host"]?} cookie=#{request.headers["Cookie"]?} remote=#{!request.remote_address.nil?}"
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
    when "/empty"
      response.status_code = 204
    when "/fail"
      raise "handler failure"
    else
      response.status_code = 404
      response.print "not found"
    end
  end
end

# Serves *handler* with a `DualProtocolServer` on a loopback port for the
# block, which gets the server, the port and a channel that receives once
# `listen` returns.
private def serving_http2(handler : HTTP::Handler, config : Amber::Configuration::HTTP2Config = Amber::Configuration::HTTP2Config.new, &)
  server = Amber::HTTP2::DualProtocolServer.new(handler, config)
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

private def h2c_client(port : Int32, initial_window_size : Int32 = 65_535) : HTTP2TestClient
  socket = TCPSocket.new("127.0.0.1", port)
  socket.tcp_nodelay = true
  HTTP2TestClient.new(socket, initial_window_size)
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
        socket.write(Amber::Mica::HTTP2::PREFACE[0, 10])
        socket.flush
        sleep 20.milliseconds
        socket.write(Amber::Mica::HTTP2::PREFACE[10, 14])
        client = HTTP2TestClient.new(socket, sends_preface: false)
        client.write_frame(Amber::Mica::HTTP2::SettingsFrame.new)
        client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
        client.close
      end
    end

    it "treats the preface as HTTP/1.1 when h2c is off" do
      config = http2_config(&.serves_h2c = false)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        socket = TCPSocket.new("127.0.0.1", port)
        socket.write(Amber::Mica::HTTP2::PREFACE)
        socket.flush
        socket.gets.to_s.should start_with("HTTP/1.1 ")
        socket.close
      end
    end

    it "serves only HTTP/1.1 when HTTP/2 is disabled" do
      config = http2_config(&.enabled = false)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        socket = TCPSocket.new("127.0.0.1", port)
        socket.write(Amber::Mica::HTTP2::PREFACE)
        socket.flush
        socket.gets.to_s.should start_with("HTTP/1.1 ")
        socket.close
        HTTP::Client.get("http://127.0.0.1:#{port}/hello").body.should eq "hello"
      end
    end
  end

  describe "#bind_http2_only_tcp" do
    it "serves HTTP/2 and answers anything else with GOAWAY PROTOCOL_ERROR" do
      begin
        listener_server = Amber::HTTP2::DualProtocolServer.new(HTTP2SpecHandler.new, Amber::Configuration::HTTP2Config.new)
        only_address = listener_server.bind_http2_only_tcp("127.0.0.1", 0)
        spawn(name: "http2-only spec server") { listener_server.listen }
        begin
          client = h2c_client(only_address.port)
          client.response(client.send_request("GET", "/hello")).body_text.should eq "hello"
          client.close

          socket = TCPSocket.new("127.0.0.1", only_address.port)
          socket << "GET /hello HTTP/1.1\r\nHost: localhost\r\n\r\n"
          socket.flush
          refused = HTTP2TestClient.new(socket, sends_preface: false)
          refused.wait_until_closed.should be_true
          goaway = refused.list_of_goaways.first?
          goaway.try(&.error_code).should eq Amber::Mica::HTTP2::ErrorCode::ProtocolError if goaway
        ensure
          listener_server.close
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
        first_goaway.error_code.should eq Amber::Mica::HTTP2::ErrorCode::NoError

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
        expect_raises(Socket::ConnectError) { TCPSocket.new("127.0.0.1", port) }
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
  end

  describe "timeouts" do
    it "closes an idle connection with GOAWAY" do
      config = http2_config(&.idle_timeout_seconds = 0.2)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        client = h2c_client(port)
        client.response(client.send_request("GET", "/hello")).status.should eq 200
        client.wait_until_closed(5.seconds).should be_true
        client.list_of_goaways.last.error_code.should eq Amber::Mica::HTTP2::ErrorCode::NoError
        client.list_of_goaways.last.last_stream_id.should eq 1
      end
    end

    it "closes a connection that sends no SETTINGS after the preface" do
      config = http2_config(&.preface_timeout_seconds = 0.2)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        socket = TCPSocket.new("127.0.0.1", port)
        socket.write(Amber::Mica::HTTP2::PREFACE)
        socket.flush
        client = HTTP2TestClient.new(socket, sends_preface: false)
        client.wait_until_closed(5.seconds).should be_true
      end
    end

    it "closes a connection whose preface never completes" do
      config = http2_config(&.preface_timeout_seconds = 0.2)
      serving_http2(HTTP2SpecHandler.new, config) do |_server, port|
        socket = TCPSocket.new("127.0.0.1", port)
        socket.write(Amber::Mica::HTTP2::PREFACE[0, 5])
        socket.flush
        socket.read_timeout = 5.seconds
        socket.read(Bytes.new(16)).should eq 0
        socket.close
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
