require "../../spec_helper"
include AllocationHelper

private def default_trusted_proxies(reads_forwarded_header : Bool = false) : Amber::Support::TrustedProxies
  list_of_networks = Amber::Configuration::ServerConfig::DEFAULT_TRUSTED_PROXIES.map do |notation|
    Amber::Support::TrustedProxyNetwork.parse(notation)
  end
  Amber::Support::TrustedProxies.new(list_of_networks, trusts_unix_socket_peers: false,
    reads_forwarded_header: reads_forwarded_header)
end

private def request_from_loopback(headers : HTTP::Headers = HTTP::Headers.new) : HTTP::Request
  request = HTTP::Request.new("GET", "/", headers)
  request.remote_address = Socket::IPAddress.new("127.0.0.1", 54_321)
  request
end

module Amber::Router
  describe RequestScheme do
    # Held at zero: `HTTP::Request#https?` runs on every request that passes
    # `Amber::Pipe::SecurityHeaders`. Before this spec the same call read the
    # peer address as text once per trusted network and built an empty list
    # of header values, about 160 bytes a request.
    {false, true}.each do |reads_forwarded_header|
      it "allocates nothing for a request without its scheme header (reads_forwarded_header: #{reads_forwarded_header})" do
        trusted_proxies = default_trusted_proxies(reads_forwarded_header)
        request = request_from_loopback
        call_count = 10_000
        500.times { RequestScheme.resolve(request, trusted_proxies, false) }

        https_count = 0
        allocated = bytes_allocated_by do
          call_count.times { https_count += 1 if RequestScheme.resolve(request, trusted_proxies, false) == RequestScheme::HTTPS }
        end

        https_count.should eq 0
        (allocated / call_count).should be < 1
      end
    end

    it "still believes a trusted peer that sends the header, and only that peer" do
      trusted_proxies = default_trusted_proxies
      headers = HTTP::Headers{"X-Forwarded-Proto" => "https"}
      untrusted_request = HTTP::Request.new("GET", "/", headers)
      untrusted_request.remote_address = Socket::IPAddress.new("203.0.113.9", 54_321)

      RequestScheme.resolve(request_from_loopback(headers), trusted_proxies, false).should eq "https"
      RequestScheme.resolve(untrusted_request, trusted_proxies, false).should eq "http"
      RequestScheme.resolve(HTTP::Request.new("GET", "/", headers), trusted_proxies, false).should eq "http"
    end
  end
end

module Amber::Support
  describe TrustedProxies do
    # The peer address is read as text once, whatever the number of networks.
    # One read builds one address string, about 128 bytes; reading it for
    # each of the two default networks cost twice that.
    it "reads the peer address once for a peer no network holds (under 192 bytes a call)" do
      trusted_proxies = default_trusted_proxies
      trusted_proxies.list_of_networks.size.should be >= 2
      peer = Socket::IPAddress.new("203.0.113.9", 54_321)
      call_count = 10_000
      500.times { trusted_proxies.trusts?(peer) }

      trusted_count = 0
      allocated = bytes_allocated_by do
        call_count.times { trusted_count += 1 if trusted_proxies.trusts?(peer) }
      end

      trusted_count.should eq 0
      (allocated / call_count).should be < 192
    end

    it "matches each network the way TrustedProxyNetwork#includes? does" do
      trusted_proxies = default_trusted_proxies
      {"127.0.0.1", "127.8.9.10", "::1", "::ffff:127.0.0.1", "10.0.0.1", "203.0.113.9", "2001:db8::7"}.each do |text|
        peer = Socket::IPAddress.new(text, 0)
        trusted_proxies.trusts?(peer).should eq trusted_proxies.list_of_networks.any?(&.includes?(peer))
      end
    end
  end
end
