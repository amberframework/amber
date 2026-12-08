require "../../spec_helper"
require "compress/gzip"

# A keep-alive connection whose request body an action, a 404 or a halted
# filter never reads must not have those leftover bytes parsed as the next
# request (request smuggling / desync). Amber swaps `request.body` for a
# deadline wrapper and other readers; `HTTP::Request#restore_server_body`
# puts the server's own body back on every exit path, so the server's loop
# drains or closes an unread body. Before the fix this fails on Crystal
# 1.20.0 and 1.21.0 (the smuggled route runs); it passes on 1.21.1+ and on
# Crystal 1.22+ (Amber's own request loop keeps the original body).
#
# Runs over a real loopback connection, through the production default
# server (connection deadlines on), so the public CI's Crystal 1.20.0 job
# guards it.

private BOUNDARY = "DesyncBoundary"

MARKER_RUNS = Atomic(Int32).new(0)

class DesyncController < Amber::Controller::Base
  def unread
    "unread-ok"
  end

  def partial
    request.body.try(&.read(Bytes.new(5)))
    "partial-ok"
  end

  def marker
    MARKER_RUNS.add(1)
    "MARKER"
  end
end

class DesyncHaltController < Amber::Controller::Base
  before_action do
    all { halt!(403, "halted") }
  end

  def act
    "never"
  end
end

private def desync_pipeline : Amber::Pipe::Pipeline
  Amber::Server.router.draw :desync do
    post "/desync/unread", DesyncController, :unread
    post "/desync/partial", DesyncController, :partial
    post "/desync/form", DesyncController, :unread
    post "/desync/halt", DesyncHaltController, :act
    get "/desync/marker", DesyncController, :marker
    post "/desync/marker", DesyncController, :marker
    get "/desync/ok", DesyncController, :unread
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build(:desync) { } # no pipes: the framework never reads the body
  pipeline.prepare_pipelines
  pipeline
end

# Starts the production default server (deadlines on) on loopback.
private def start_desync_server : {Amber::Server::HTTPServerWithConnectionLimits, Int32}
  server = Amber::Server::HTTPServerWithConnectionLimits.new(
    desync_pipeline, Amber::Configuration::HTTP2Config.new, Amber::Server::ConnectionLimit.new(256))
  address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
  spawn { server.listen }
  {server, address.port}
end

# Writes *request_bytes* on one keep-alive connection and reads whatever
# comes back until a short idle. Returns {status_lines, raw}.
private def send_raw(port : Int32, request_bytes : String) : {Int32, String}
  socket = TCPSocket.new("127.0.0.1", port)
  socket.tcp_nodelay = true
  socket.write(request_bytes.to_slice)
  socket.flush
  socket.read_timeout = 2.seconds
  buffer = IO::Memory.new
  chunk = Bytes.new(16_384)
  loop do
    n = begin
      socket.read(chunk)
    rescue IO::Error
      0
    end
    break if n == 0
    buffer.write(chunk[0, n])
    break if buffer.bytesize > 1_000_000
  end
  socket.close rescue nil
  text = buffer.to_s
  {text.scan(/HTTP\/1\.\d \d\d\d/).size, text}
end

# A POST whose body is a complete GET /desync/marker request.
private def smuggling_request(target : String, *, chunked : Bool = false, expect_continue : Bool = false, query : String = "") : String
  smuggled = "GET /desync/marker HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n\r\n"
  String.build do |io|
    io << "POST " << target << query << " HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\n"
    io << "Expect: 100-continue\r\n" if expect_continue
    if chunked
      io << "Transfer-Encoding: chunked\r\nConnection: keep-alive\r\n\r\n"
      io << smuggled.bytesize.to_s(16) << "\r\n" << smuggled << "\r\n0\r\n\r\n"
    else
      io << "Content-Length: " << smuggled.bytesize << "\r\nConnection: keep-alive\r\n\r\n" << smuggled
    end
  end
end

# A POST whose gzip-encoded body the action leaves unread. The inner bytes
# are a complete GET /desync/marker, so an inflate-then-read would expose the
# smuggled request; the action never reads them. There is no trailing
# plaintext request: on Crystal before 1.21.1 the server inflates the body
# into a reader its loop will not drain, and on later compilers the raw body
# is drained and a trailing request would legitimately pipeline.
private def gzip_unread_request : String
  compressed = IO::Memory.new
  Compress::Gzip::Writer.open(compressed) do |gzip|
    gzip.print("GET /desync/marker HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n\r\n")
  end
  body = compressed.to_s
  String.build do |io|
    io << "POST /desync/unread HTTP/1.1\r\nHost: x\r\n"
    io << "Content-Encoding: gzip\r\nContent-Type: application/octet-stream\r\n"
    io << "Content-Length: " << body.bytesize << "\r\nConnection: keep-alive\r\n\r\n"
    io << body
  end
end

describe "a keep-alive connection with an unread request body" do
  server = nil.as(Amber::Server::HTTPServerWithConnectionLimits?)
  port = 0

  before_all do
    server, port = start_desync_server
  end

  after_all do
    server.try(&.close)
  end

  before_each { MARKER_RUNS.set(0) }

  it "does not run a request smuggled in the body an action ignores" do
    send_raw(port, smuggling_request("/desync/unread"))
    MARKER_RUNS.get.should eq 0
  end

  it "does not run a request smuggled in the body of a 404" do
    send_raw(port, smuggling_request("/desync/missing"))
    MARKER_RUNS.get.should eq 0
  end

  it "does not run a request smuggled in the body of a halted filter" do
    send_raw(port, smuggling_request("/desync/halt"))
    MARKER_RUNS.get.should eq 0
  end

  it "does not run a request smuggled in the body when the query string is rejected (finding 3)" do
    # 1001 query params trip max_params during routing, before the body is read.
    query = "?" + (0..1_000).map { |i| "q#{i}=1" }.join("&")
    send_raw(port, smuggling_request("/desync/form", query: query))
    MARKER_RUNS.get.should eq 0
  end

  it "does not run a request smuggled in a body the action only partly reads" do
    send_raw(port, smuggling_request("/desync/partial"))
    MARKER_RUNS.get.should eq 0
  end

  it "does not run leftover chunk bytes as a request" do
    send_raw(port, smuggling_request("/desync/unread", chunked: true))
    MARKER_RUNS.get.should eq 0
  end

  it "does not run a smuggled request behind Expect: 100-continue" do
    send_raw(port, smuggling_request("/desync/unread", expect_continue: true))
    MARKER_RUNS.get.should eq 0
  end

  it "still serves a well-formed pipelined second request" do
    # Two complete, body-less requests back to back: both must be answered.
    status_count, _raw = send_raw(port, "GET /desync/ok HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n\r\nGET /desync/marker HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
    MARKER_RUNS.get.should eq 1
    status_count.should eq 2
  end

  it "closes the connection after an unread gzip body the app accepts (finding 3)" do
    original = Amber.settings.params.accepts_encoded_request_bodies?
    Amber.settings.params.accepts_encoded_request_bodies = true
    raw = ""
    begin
      _, raw = send_raw(port, gzip_unread_request)
    ensure
      Amber.settings.params.accepts_encoded_request_bodies = original
    end
    MARKER_RUNS.get.should eq 0
    {% if compare_versions(Crystal::VERSION, "1.21.1") < 0 %}
      # The server inflated the body into a reader its keep-alive loop will
      # not drain; the fix closes the connection, so the first response that
      # went out carries `Connection: close` and the leftover bytes cannot be
      # read as the next request. Later compilers leave the raw body in place,
      # which the loop drains, so no close is forced there.
      first_response_head = raw.split("\r\n\r\n", 2).first
      first_response_head.downcase.should contain("connection: close")
    {% end %}
  end
end
