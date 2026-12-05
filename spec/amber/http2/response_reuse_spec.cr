require "../../spec_helper"
require "../../support/http2_test_client"

# Records what each request's response looked like when its handler began.
private class ResponseReuseSpecHandler
  include HTTP::Handler

  # The response object of each request, in order.
  getter list_of_responses = [] of HTTP::Server::Response
  # What the /clean handler found on its fresh response.
  getter list_of_observations = [] of String
  # A response a handler wrongly kept after its request (see /keep).
  property kept_response : HTTP::Server::Response? = nil

  def call(context : HTTP::Server::Context)
    response = context.response
    @list_of_responses << response
    case context.request.path
    when "/dirty"
      response.status_code = 201
      response.status_message = "Made"
      response.headers["X-Once"] = "yes"
      response.headers["Content-Type"] = "text/plain"
      response.cookies << HTTP::Cookie.new("session", "abc")
      response.upgrade_handler = ->(_io : IO) { }
      response.print "dirty body"
    when "/keep"
      @kept_response = response
      response.print "kept"
    when "/clean"
      @list_of_observations << [response.status_code, response.status_message.inspect, response.headers.empty?,
                                response.cookies.size, response.closed?, response.upgrade_handler.nil?,
                                response.headers_sent?].join(" ")
      response.print "clean"
    end
  end
end

private def serving_reuse_specs(handler : HTTP::Handler, &)
  server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "http2 reuse spec server") { server.listen }
  begin
    socket = TCPSocket.new("127.0.0.1", address.port)
    socket.tcp_nodelay = true
    client = HTTP2TestClient.new(socket)
    yield client
    client.close
  ensure
    server.close unless server.closed?
  end
end

describe "Amber::HTTP2 response reuse on one connection" do
  it "serves requests one at a time with one response, cleared between them" do
    handler = ResponseReuseSpecHandler.new
    serving_reuse_specs(handler) do |client|
      dirty = client.response(client.send_request("GET", "/dirty"))
      dirty.status.should eq 201
      dirty.header("x-once").should eq "yes"
      dirty.header("set-cookie").should_not be_nil

      clean = client.response(client.send_request("GET", "/clean"))
      clean.status.should eq 200
      clean.header("x-once").should be_nil
      clean.header("set-cookie").should be_nil
      clean.header("content-type").should be_nil
      clean.body_text.should eq "clean"
    end
    # The second request got the first one's response, as HTTP/1.1 reuses
    # one response per connection, with nothing of the first left on it.
    handler.list_of_responses.size.should eq 2
    handler.list_of_responses[1].should be(handler.list_of_responses[0])
    handler.list_of_observations.should eq ["200 \"OK\" true 0 false true false"]
  end

  it "keeps a response no stream owns between requests, so writing to it then raises" do
    handler = ResponseReuseSpecHandler.new
    serving_reuse_specs(handler) do |client|
      client.response(client.send_request("GET", "/keep")).body_text.should eq "kept"
      kept = handler.kept_response.should_not be_nil
      kept.closed?.should be_true
      expect_raises(IO::Error) { kept.print "written after the request ended" }
      expect_raises(Amber::HTTP2::StreamClosedError) { kept.as(Amber::HTTP2::StreamResponse).stream }
      # The next request still starts clean.
      client.response(client.send_request("GET", "/clean")).body_text.should eq "clean"
    end
    handler.list_of_observations.should eq ["200 \"OK\" true 0 false true false"]
  end

  it "gives each of two requests in flight at once its own response" do
    handler = ResponseReuseSpecHandler.new
    serving_reuse_specs(handler) do |client|
      first = client.send_request("GET", "/clean")
      second = client.send_request("GET", "/clean")
      client.response(first).body_text.should eq "clean"
      client.response(second).body_text.should eq "clean"
    end
    handler.list_of_observations.should eq ["200 \"OK\" true 0 false true false"] * 2
  end
end

module Amber::HTTP2
  describe StreamResponse do
    it "is made without the output stdlib's constructor would make and drop" do
      policy = ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
      connection = ServeConnection.new(IO::Memory.new, ResponseReuseSpecHandler.new, policy)
      stream = Stream.new(connection, 1, [] of ::Mica::HPACK::Header, false)
      output = StreamResponse::StreamOutput.new(stream)
      StreamResponse.new(stream, output)
      # Fibers left by earlier specs may allocate meanwhile, so the
      # smallest of several measurements counts.
      list_of_bytesizes = Array.new(5) do
        before = GC.stats.total_bytes
        StreamResponse.new(stream, output)
        GC.stats.total_bytes - before
      end
      response = StreamResponse.new(stream, output)
      # The response, its headers and its output handle: stdlib's own
      # `Output` alone would add more than this.
      list_of_bytesizes.min.should be < instance_sizeof(StreamResponse) + instance_sizeof(StreamResponse::OutputHandle) + 64
      response.version.should eq "HTTP/2"
      response.status_code.should eq 200
      response.output.should be_a(StreamResponse::OutputHandle)
    end
  end

  describe Stream do
    it "lowercases common response field names into shared Strings" do
      Stream.lowercase_name("Content-Type").should be(Stream.lowercase_name("Content-Type"))
      Stream.lowercase_name("Content-Type").should eq "content-type"
      Stream.lowercase_name("X-Custom-Thing").should eq "x-custom-thing"
      Stream.lowercase_name("already-lower").should eq "already-lower"
    end
  end
end
