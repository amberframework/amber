require "../../spec_helper"

private def request_through_proxy(peer : String, headers : HTTP::Headers) : HTTP::Request
  request = HTTP::Request.new("GET", "/client_ip_address", headers)
  request.remote_address = Socket::IPAddress.new(peer, 54_321)
  request
end

module Amber
  module Pipe
    describe ClientIp do
      context "IP from headers" do
        before_each do
          Amber::Server.router.draw :web do
            get "/client_ip_address", HelloController, :client_ip_address
          end
        end

        it "takes the nearest untrusted X-Forwarded-For hop from a trusted proxy" do
          pipeline = Pipeline.new
          pipeline.build :web do
            plug ClientIp.new
          end
          pipeline.prepare_pipelines

          spoofed_ip_address = "102.168.35.88"
          client_ip_address = "102.168.35.99"
          headers = HTTP::Headers.new
          headers["X-Forwarded-For"] = [spoofed_ip_address, client_ip_address]
          request = request_through_proxy("127.0.0.1", headers)
          response = create_request_and_return_io(pipeline, request)
          response.body.should contain client_ip_address
          response.body.should_not contain spoofed_ip_address
        end

        it "uses the peer address when the peer is not a trusted proxy" do
          pipeline = Pipeline.new
          pipeline.build :web do
            plug ClientIp.new
          end
          pipeline.prepare_pipelines

          headers = HTTP::Headers{"X-Forwarded-For" => "102.168.35.88"}
          request = request_through_proxy("203.0.113.9", headers)
          response = create_request_and_return_io(pipeline, request)
          response.body.should contain "203.0.113.9"
        end

        it "gets client IP from first custom header found" do
          pipeline = Pipeline.new
          pipeline.build :web do
            plug ClientIp.new(["X-Unmatched", "X-Client-IP"])
          end
          pipeline.prepare_pipelines

          spoofed_ip_address = "102.168.35.88"
          client_ip_address = "102.168.35.99"
          headers = HTTP::Headers.new
          headers["X-Forwarded-For"] = spoofed_ip_address
          headers["X-Client-IP"] = client_ip_address
          request = request_through_proxy("127.0.0.1", headers)
          response = create_request_and_return_io(pipeline, request)
          response.body.should contain client_ip_address
        end
      end
    end
  end
end

# The address that `ClientIp` stores for a request from *peer*.
private def stored_address(peer : String, headers : HTTP::Headers) : String?
  pipe = Amber::Pipe::ClientIp.new(["X-Client-Chain", "X-Client-IP"])
  pipe.next = ->(_context : HTTP::Server::Context) { }
  context = create_context(request_through_proxy(peer, headers))
  pipe.call(context)
  context.client_ip.try(&.address)
end

describe "Amber::Pipe::ClientIp with two header names" do
  it "walks the first name's chain from the right while both are present" do
    headers = HTTP::Headers{"X-Client-Chain" => "6.6.6.6, 198.51.100.7, 127.0.0.2", "X-Client-IP" => "203.0.113.20"}
    stored_address("127.0.0.1", headers).should eq "198.51.100.7"
  end

  it "reads the second name when the first is absent" do
    stored_address("127.0.0.1", HTTP::Headers{"X-Client-IP" => "203.0.113.20"}).should eq "203.0.113.20"
  end

  it "stores the peer when both names are absent, though X-Forwarded-For is present" do
    stored_address("127.0.0.1", HTTP::Headers{"X-Forwarded-For" => "198.51.100.7"}).should eq "127.0.0.1"
  end

  it "stores an untrusted peer, though both names are present" do
    headers = HTTP::Headers{"X-Client-Chain" => "198.51.100.7", "X-Client-IP" => "203.0.113.20"}
    stored_address("203.0.113.9", headers).should eq "203.0.113.9"
  end
end
