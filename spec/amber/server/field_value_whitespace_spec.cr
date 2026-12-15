require "../../spec_helper"

# RFC 9110 section 5.5: only SP and HTAB may come before a field value. This
# file runs on every supported compiler (no version check), through the
# HTTP/1.1 processor the server itself picks: stdlib's on Crystal 1.20 and
# 1.21, Amber's request loop on 1.22 and later (#2006).

# Records the Host of each request it answers.
private class RecordingFieldHandler
  include HTTP::Handler

  getter list_of_hosts = [] of String

  def call(context : HTTP::Server::Context) : Nil
    list_of_hosts << (context.request.headers["Host"]? || "")
  end
end

private NEXT_REQUEST = "GET /next HTTP/1.1\r\nHost: next\r\n\r\n"

# Serves *raw*, then a well-formed request, on one input through the
# processor of a `DualProtocolServer` with connection deadlines on or off.
private def serve_through_server(raw : String, deadlines : Bool) : {String, Array(String)}
  handler = RecordingFieldHandler.new
  timeouts = deadlines ? Amber::Server::ConnectionTimeouts.framework_default : Amber::Server::ConnectionTimeouts.new
  server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new, timeouts: timeouts)
  output = IO::Memory.new
  server.@processor.process(IO::Memory.new(raw + NEXT_REQUEST), output)
  {output.to_s, handler.list_of_hosts}
end

private def status_lines(bytes : String) : Array(String)
  bytes.scan(/HTTP\/1\.1 \d{3} [^\r]*/).map(&.[0])
end

describe "Request field value whitespace on Crystal #{Crystal::VERSION}" do
  {false, true}.each do |deadlines|
    context "with connection deadlines #{deadlines ? "on" : "off"}" do
      context "at the boundary: only SP and HTAB before the value" do
        { {"Host:\tx", "x"}, {"Host: x", "x"}, {"Host: \t x", "x"} }.each do |field, host|
          it "accepts #{field.inspect}: only SP and HTAB come before the value" do
            bytes, list_of_hosts = serve_through_server("GET / HTTP/1.1\r\n#{field}\r\n\r\n", deadlines)
            list_of_hosts.should eq [host, "next"]
            status_lines(bytes).should eq ["HTTP/1.1 200 OK", "HTTP/1.1 200 OK"]
          end
        end
      end

      context "just past the boundary: VT, FF or CR before or inside the value" do
        {"Host:\vx", "Host:\fx", "Host:\rx", "Host: \t\vx", "Host:\t\fx", "X-Note: a\vb"}.each do |field|
          it "refuses #{field.inspect} with 400 and serves nothing after it" do
            bytes, list_of_hosts = serve_through_server("GET / HTTP/1.1\r\n#{field}\r\n\r\n", deadlines)
            list_of_hosts.should be_empty
            status_lines(bytes).should eq ["HTTP/1.1 400 Bad Request"]
            bytes.should end_with "\r\n\r\n400 Bad Request\n"
          end
        end

        it "refuses \"Content-Length: \\r1\" with 400 before its body is read as a request" do
          raw = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: \r1\r\n\r\nG"
          bytes, list_of_hosts = serve_through_server(raw, deadlines)
          list_of_hosts.should be_empty
          status_lines(bytes).should eq ["HTTP/1.1 400 Bad Request"]
          bytes.should end_with "\r\n\r\n400 Bad Request\n"
        end
      end
    end
  end
end
