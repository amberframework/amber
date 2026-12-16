require "../../spec_helper"

# A chunk-size line, a chunk delimiter, or a trailer line that ends in a bare
# LF instead of CRLF must be refused and the connection closed, so the bytes
# after it cannot be read as the next request on a shared keep-alive
# connection. Crystal 1.22.3 refuses these in its own parser; before that,
# `chunked_content_trailer.cr` must. Each example sends a chunked body that
# holds a complete request after a bare LF and checks the held request never
# runs, that at most one response comes back, and that the server closes.
#
# Guard (collar): on Crystal before 1.22.3 this fails without the fix -- the
# held request runs. On crystal-alpha 1.22.3 the standard library refuses these
# forms, so it passes with or without the fix.

private BARE_LF_HELD = "GET /bare-lf/held HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n\r\n"

private BARE_LF_HELD_RUNS = Atomic(Int32).new(0)

# What each read of `/bare-lf/record` ended with: "read:<body>", or the class
# and message of the error the read raised.
private LIST_OF_BARE_LF_READ_RESULTS = Channel(String).new(16)

class BareLfFramingController < Amber::Controller::Base
  def read_to_the_end
    request.body.try(&.gets_to_end)
    "read"
  end

  def read_and_record
    body = request.body
    result = begin
      "read:#{body.try(&.gets_to_end)}"
    rescue error
      "#{error.class.name}: #{error.message}"
    end
    LIST_OF_BARE_LF_READ_RESULTS.send(result)
    "recorded"
  end

  def held
    BARE_LF_HELD_RUNS.add(1)
    "held"
  end
end

private def bare_lf_pipeline : Amber::Pipe::Pipeline
  Amber::Server.router.draw :bare_lf_framing do
    post "/bare-lf/read", BareLfFramingController, :read_to_the_end
    post "/bare-lf/record", BareLfFramingController, :read_and_record
    get "/bare-lf/held", BareLfFramingController, :held
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build(:bare_lf_framing) { }
  pipeline.prepare_pipelines
  pipeline
end

private def with_server(handler : HTTP::Handler, timeouts : Amber::Server::ConnectionTimeouts, & : Int32 ->)
  server = Amber::Server::HTTPServerWithConnectionLimits.new(
    handler, Amber::Configuration::HTTP2Config.new, Amber::Server::ConnectionLimit.new(256), timeouts)
  address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
  spawn { server.listen }
  yield address.port
ensure
  server.try(&.close)
end

# Sends *request_text* and returns what came back, with whether the server
# closed the connection within two seconds.
private def exchange(port : Int32, request_text : String) : {String, Bool}
  socket = TCPSocket.new("127.0.0.1", port)
  socket.read_timeout = 2.seconds
  socket << request_text
  socket.flush
  received = IO::Memory.new
  has_server_closed = begin
    IO.copy(socket, received)
    true
  rescue IO::TimeoutError
    false
  rescue IO::Error
    true # reset: the server closed with bytes still unread
  end
  socket.close
  {received.to_s, has_server_closed}
end

private def post_chunked(port : Int32, body : String) : {String, Bool}
  exchange(port, "POST /bare-lf/read HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n" \
                 "Transfer-Encoding: chunked\r\n\r\n#{body}")
end

# What the controller recorded for the last `/bare-lf/record` read, or a
# failed expectation after two seconds.
private def recorded_bare_lf_read : String
  select
  when result = LIST_OF_BARE_LF_READ_RESULTS.receive
    result
  when timeout(2.seconds)
    fail "the controller recorded no read"
  end
end

private DEADLINES_ON  = Amber::Server::ConnectionTimeouts.new(keep_alive: 150.seconds)
private DEADLINES_OFF = Amber::Server::ConnectionTimeouts.new(keep_alive: nil)

private LIST_OF_BARE_LF_BODIES = {
  "a bare LF after a chunk extension" => "3;\na=1\r\n0\r\n\r\n#{BARE_LF_HELD}",
  "a bare LF ending a trailer line"   => "3\r\na=1\r\n0\r\nX: a\n\n#{BARE_LF_HELD}",
  "a bare LF ending the last chunk"   => "3\r\na=1\r\n0\n\n#{BARE_LF_HELD}",
}

describe "a chunked request body whose framing ends a line in a bare LF" do
  {"on" => DEADLINES_ON, "off" => DEADLINES_OFF}.each do |state, timeouts|
    describe "with connection deadlines #{state}" do
      LIST_OF_BARE_LF_BODIES.each do |reason, body|
        it "refuses #{reason} and closes the connection" do
          BARE_LF_HELD_RUNS.set(0)
          with_server(bare_lf_pipeline, timeouts) do |port|
            received, has_server_closed = post_chunked(port, body)
            BARE_LF_HELD_RUNS.get.should eq 0
            received.scan("HTTP/1.1 ").size.should be <= 1
            has_server_closed.should be_true
          end
        end
      end

      # RFC 9112 §7.1: chunk = chunk-size [ chunk-ext ] CRLF chunk-data CRLF.
      context "at the boundary: CRLF after the chunk data" do
        it "reads the body and serves the request held after it on the same connection" do
          BARE_LF_HELD_RUNS.set(0)
          with_server(bare_lf_pipeline, timeouts) do |port|
            held_then_close = BARE_LF_HELD.sub("keep-alive", "close")
            received, _ = exchange(port, "POST /bare-lf/record HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n" \
                                         "Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n" + held_then_close)
            recorded_bare_lf_read.should eq "read:abc"
            received.scan("HTTP/1.1 200 ").size.should eq 2
            BARE_LF_HELD_RUNS.get.should eq 1
          end
        end
      end

      context "just past the boundary: a bare LF after the chunk data" do
        it "raises IO::Error \"Invalid HTTP chunked content: expected CRLF\", never runs the request held after it, and closes the connection" do
          BARE_LF_HELD_RUNS.set(0)
          with_server(bare_lf_pipeline, timeouts) do |port|
            received, has_server_closed = exchange(port, "POST /bare-lf/record HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n" \
                                                         "Transfer-Encoding: chunked\r\n\r\n3\r\nabc\n0\r\n\r\n#{BARE_LF_HELD}")
            recorded_bare_lf_read.should eq "IO::Error: Invalid HTTP chunked content: expected CRLF"
            BARE_LF_HELD_RUNS.get.should eq 0
            received.scan("HTTP/1.1 ").size.should be <= 1
            has_server_closed.should be_true
          end
        end
      end

      it "still reads a valid chunk extension and trailer and keeps the connection" do
        BARE_LF_HELD_RUNS.set(0)
        with_server(bare_lf_pipeline, timeouts) do |port|
          held_then_close = BARE_LF_HELD.sub("keep-alive", "close")
          received, _ = exchange(port, "POST /bare-lf/read HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n" \
                                       "Trailer: X\r\nTransfer-Encoding: chunked\r\n\r\n3;e=1\r\na=1\r\n0\r\nX: 1\r\n\r\n" + held_then_close)
          received.scan("HTTP/1.1 200 ").size.should eq 2
          BARE_LF_HELD_RUNS.get.should eq 1
        end
      end
    end
  end
end
