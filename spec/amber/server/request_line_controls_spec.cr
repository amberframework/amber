require "../../spec_helper"

# RFC 9112 sections 3, 3.1 and 3.2: the method is a token and the target is
# visible US-ASCII, so no control byte, DEL or byte above 0x7E belongs in the
# request line. This file runs on every supported compiler (no version check),
# through the HTTP/1.1 processor the server itself picks: stdlib's on Crystal
# 1.20 and 1.21, Amber's request loop on 1.22 and later (#2034).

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
          it "passes #{line.inspect} to routing, which answers 404, and serves the request after it" do
            bytes, list_of_targets = serve_through_server(line, deadlines)
            list_of_targets.should eq ["/request-line/next"]
            status_lines(bytes).should eq ["HTTP/1.1 404 Not Found", "HTTP/1.1 200 OK"]
          end
        end
      end

      context "just past the boundary: a control byte, DEL or a byte above 0x7E in the method or target" do
        {"GET /\v HTTP/1.1", "GET /a\fb HTTP/1.1", "GE\vT / HTTP/1.1",
         "GET /request-line/\v HTTP/1.1", "GET /request-line/a\tb HTTP/1.1", "GET /request-line/a\0b HTTP/1.1",
         "GET /request-line/a\x1Fb HTTP/1.1", "GET /request-line/a\x7Fb HTTP/1.1", "GET /request-line/a\x80b HTTP/1.1",
         "GE\tT /request-line/a HTTP/1.1", "GET\f /request-line/a HTTP/1.1", "G(T /request-line/a HTTP/1.1",
         "GE\x7FT /request-line/a HTTP/1.1", "GE\x80T /request-line/a HTTP/1.1"}.each do |line|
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
