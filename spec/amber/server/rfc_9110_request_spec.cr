require "../../spec_helper"

private def exchange_http_request(raw : String, &handler : HTTP::Handler::HandlerProc) : String
  UNIXSocket.pair do |client, server|
    client.read_timeout = server.read_timeout = 2.seconds
    client.write(raw.to_slice)
    client.flush
    Amber::Server::RequestLoop.new(handler).process(server)
    server.close
    client.gets_to_end
  end
end

describe Amber::Server::RequestLoop do
  context "RFC 9110 §10.1.1 Expect on the first body read" do
    {"HTTP/1.0", "HTTP/1.1"}.each do |version|
      it "writes exactly the responses for #{version} in order" do
        raw = "POST / #{version}\r\nHost: x\r\nConnection: close\r\nExpect: 100-continue\r\nContent-Length: 1\r\n\r\nv"
        list_of_bodies = [] of String
        wire = exchange_http_request(raw) do |context|
          list_of_bodies << (context.request.body.try(&.gets_to_end) || "")
        end
        list_of_bodies.should eq ["v"]
        interim = version == "HTTP/1.1" ? "HTTP/1.1 100 Continue\r\n\r\n" : ""
        wire.should eq "#{interim}#{version} 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      end
    end
  end

  context "RFC 9110 §5.5 field values at dispatch" do
    {"v \t", "\t v"}.each do |value|
      it "removes outer whitespace from #{value.inspect}" do
        raw = "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\nX-A: #{value}\r\n\r\n"
        list_of_values = [] of String
        wire = exchange_http_request(raw) do |context|
          list_of_values << context.request.headers["X-A"]
        end
        list_of_values.should eq ["v"]
        wire.should eq "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      end
    end
  end
end
