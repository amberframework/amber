require "../../spec_helper"
require "../../support/http2_test_client"

# RFC 9112 sections 3, 3.1 and 3.2: the method is a token and the target is
# visible US-ASCII, so no control byte, DEL or byte above 0x7E belongs in the
# request line. This file runs on every supported compiler (no version check),
# through the HTTP/1.1 processor the server itself picks: stdlib's on Crystal
# 1.20 and 1.21, Amber's request loop on 1.22 and later (#2034). An h2c
# stream with the same bytes in `:method` or `:path` is reset with
# PROTOCOL_ERROR before any handler runs, on every compiler, as Crystal
# 1.22's `HTTP::Request.new` does.

private LIST_OF_SERVED_TARGETS = [] of String

class RequestLineControlsController < Amber::Controller::Base
  def show
    LIST_OF_SERVED_TARGETS << request.resource
    "served"
  end
end

private NEXT_REQUEST = "GET /request-line/next HTTP/1.1\r\nHost: x\r\n\r\n"

private def request_line_pipeline : Amber::Pipe::Pipeline
  Amber::Server.router.draw :request_line_controls do
    get "/request-line/*rest", RequestLineControlsController, :show
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build(:request_line_controls) { }
  pipeline.prepare_pipelines
  pipeline
end

# Serves *line* as a request line, then a well-formed request, on one input
# through the processor of a `DualProtocolServer` with connection deadlines on
# or off. Returns the bytes written and the targets the action served.
private def serve_through_server(line : String, deadlines : Bool) : {String, Array(String)}
  LIST_OF_SERVED_TARGETS.clear
  timeouts = deadlines ? Amber::Server::ConnectionTimeouts.framework_default : Amber::Server::ConnectionTimeouts.new
  server = Amber::HTTP2::DualProtocolServer.new(request_line_pipeline, Amber::Configuration::HTTP2Config.new, timeouts: timeouts)
  output = IO::Memory.new
  server.@processor.process(IO::Memory.new("#{line}\r\nHost: x\r\n\r\n#{NEXT_REQUEST}"), output)
  {output.to_s, LIST_OF_SERVED_TARGETS.dup}
end

# Serves Amber's pipeline over h2c on a loopback port for the block, which
# gets a connected client.
private def with_h2c_client(& : HTTP2TestClient ->) : Nil
  LIST_OF_SERVED_TARGETS.clear
  server = Amber::HTTP2::DualProtocolServer.new(request_line_pipeline, Amber::Configuration::HTTP2Config.new)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "request line h2c server") { server.listen }
  socket = TCPSocket.new("127.0.0.1", address.port)
  client = HTTP2TestClient.new(socket)
  begin
    yield client
  ensure
    client.close
    server.close
  end
end

private def status_lines(bytes : String) : Array(String)
  bytes.scan(/HTTP\/1\.1 \d{3} [^\r]*/).map(&.[0])
end

describe "Request line control bytes on Crystal #{Crystal::VERSION}" do
  {false, true}.each do |deadlines|
    context "with connection deadlines #{deadlines ? "on" : "off"}" do
      context "at the boundary: a token method and visible bytes 0x21 to 0x7E in the target" do
        {"GET /request-line/a%0Bb HTTP/1.1", "GET /request-line/a%0cb HTTP/1.1", "GET /request-line/!~ HTTP/1.1"}.each do |line|
          it "serves #{line.inspect} and the request after it" do
            bytes, list_of_targets = serve_through_server(line, deadlines)
            list_of_targets.should eq [line.split(' ')[1], "/request-line/next"]
            status_lines(bytes).should eq ["HTTP/1.1 200 OK", "HTTP/1.1 200 OK"]
          end
        end
      end

      context "at the boundary: a method of tchar bytes that no route takes" do
        {"M-SEARCH /request-line/elsewhere HTTP/1.1", "!~ /elsewhere HTTP/1.1"}.each do |line|
          it "passes #{line.inspect} to routing, which answers 501, and serves the request after it" do
            bytes, list_of_targets = serve_through_server(line, deadlines)
            list_of_targets.should eq ["/request-line/next"]
            status_lines(bytes).should eq ["HTTP/1.1 501 Not Implemented", "HTTP/1.1 200 OK"]
          end
        end
      end

      context "just past the boundary: a control byte, DEL or a byte above 0x7E in the method or target" do
        {"GET /\v HTTP/1.1", "GET /a\fb HTTP/1.1", "GE\vT / HTTP/1.1",
         "GET /request-line/\v HTTP/1.1", "GET /request-line/a\tb HTTP/1.1", "GET /request-line/a\0b HTTP/1.1",
         "GET /request-line/a\x1Fb HTTP/1.1", "GET /request-line/a\x7Fb HTTP/1.1", "GET /request-line/a\x80b HTTP/1.1",
         "GE\tT /request-line/a HTTP/1.1", "GET\f /request-line/a HTTP/1.1", "G(T /request-line/a HTTP/1.1",
         "GE\x7FT /request-line/a HTTP/1.1", "GE\x80T /request-line/a HTTP/1.1",
         "GE\x1FT /request-line/a HTTP/1.1", "GE\0T /request-line/a HTTP/1.1"}.each do |line|
          it "refuses #{line.inspect} with 400 and serves nothing after it" do
            bytes, list_of_targets = serve_through_server(line, deadlines)
            list_of_targets.should be_empty
            status_lines(bytes).should eq ["HTTP/1.1 400 Bad Request"]
            bytes.should end_with "\r\n\r\n400 Bad Request\n"
          end
        end
      end
    end
  end
end

describe "HTTP/2 request pseudo-header bytes on Crystal #{Crystal::VERSION}" do
  context "at the boundary: a token :method and visible bytes 0x21 to 0x7E in :path" do
    it "serves :path \"/request-line/a%0Bb\" and :path \"/request-line/!~\"" do
      with_h2c_client do |client|
        client.response(client.send_request("GET", "/request-line/a%0Bb")).status.should eq 200
        client.response(client.send_request("GET", "/request-line/!~")).status.should eq 200
        LIST_OF_SERVED_TARGETS.should eq ["/request-line/a%0Bb", "/request-line/!~"]
      end
    end

    it "passes :method \"M-SEARCH\" and \"!~\" to routing, which answers 501" do
      with_h2c_client do |client|
        client.response(client.send_request("M-SEARCH", "/request-line/elsewhere")).status.should eq 501
        client.response(client.send_request("!~", "/elsewhere")).status.should eq 501
        LIST_OF_SERVED_TARGETS.should be_empty
      end
    end
  end

  context "just past the boundary: a control byte, SP, DEL or a byte above 0x7E in :method or :path" do
    { {"GET", "/request-line/a\vb"}, {"GET", "/request-line/a\fb"}, {"GET", "/request-line/a\tb"},
     {"GET", "/request-line/a\x1Fb"}, {"GET", "/request-line/a b"}, {"GET", "/request-line/a\x7Fb"},
     {"GET", "/request-line/a\x80b"}, {"GE\vT", "/request-line/a"}, {"GE\x1FT", "/request-line/a"},
     {"G(T", "/request-line/a"}, {"G T", "/request-line/a"}, {"GE\x7FT", "/request-line/a"}, {"GE\x80T", "/request-line/a"} }.each do |method, path|
      it "resets :method #{method.inspect} :path #{path.inspect} with PROTOCOL_ERROR and keeps serving" do
        with_h2c_client do |client|
          result = client.response(client.send_request(method, path))
          result.header(":status").should be_nil
          result.reset_code.should eq Mica::HTTP2::ErrorCode::ProtocolError.value
          LIST_OF_SERVED_TARGETS.should be_empty
          client.response(client.send_request("GET", "/request-line/next")).status.should eq 200
          LIST_OF_SERVED_TARGETS.should eq ["/request-line/next"]
        end
      end
    end
  end
end

# Serves each of *list_of_lines* as the request line of its own connection to
# one server, with the well-formed next request behind it. Returns the bytes
# written and the targets served, by connection.
private def serve_connections(list_of_lines : Array(String), deadlines : Bool) : Array({String, Array(String)})
  timeouts = deadlines ? Amber::Server::ConnectionTimeouts.framework_default : Amber::Server::ConnectionTimeouts.new
  server = Amber::HTTP2::DualProtocolServer.new(request_line_pipeline, Amber::Configuration::HTTP2Config.new, timeouts: timeouts)
  list_of_lines.map do |line|
    LIST_OF_SERVED_TARGETS.clear
    output = IO::Memory.new
    server.@processor.process(IO::Memory.new("#{line}\r\nHost: x\r\n\r\n#{NEXT_REQUEST}"), output)
    {output.to_s, LIST_OF_SERVED_TARGETS.dup}
  end
end

private VALID_LINE    = "GET /request-line/valid HTTP/1.1"
private REFUSED_BYTES = "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\n" \
                        "Content-Length: 16\r\nConnection: close\r\n\r\n400 Bad Request\n"

# RFC 9112 §3.2: "No whitespace is allowed in the request-target."
describe "HTTP/1 request target characters over successive connections" do
  {false, true}.each do |deadlines|
    context "with connection deadlines #{deadlines ? "on" : "off"}" do
      context "at the boundary: the visible bytes ! and ~ inside a segment" do
        {"/request-line/a!b", "/request-line/a~b"}.each do |target|
          it "hands #{target} to the action unchanged" do
            bytes, list_of_targets = serve_connections(["GET #{target} HTTP/1.1"], deadlines).first
            list_of_targets.should eq [target, "/request-line/next"]
            status_lines(bytes).should eq ["HTTP/1.1 200 OK", "HTTP/1.1 200 OK"]
          end
        end
      end

      context "just past the boundary: a raw space or DEL in the target, or no target" do
        {"GET /request-line/a b HTTP/1.1", "GET /request-line/a\x7Fb HTTP/1.1", "GET  HTTP/1.1"}.each do |line|
          it "answers #{line.inspect} with 400 and close, and serves the next connection" do
            refused, valid = serve_connections([line, VALID_LINE], deadlines)
            refused.should eq({REFUSED_BYTES, [] of String})
            valid[1].should eq ["/request-line/valid", "/request-line/next"]
            status_lines(valid[0]).should eq ["HTTP/1.1 200 OK", "HTTP/1.1 200 OK"]
          end
        end
      end
    end
  end
end
