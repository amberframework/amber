require "../../spec_helper"

private def networks(*notations : String) : Array(Amber::Support::TrustedProxyNetwork)
  notations.to_a.map { |notation| Amber::Support::TrustedProxyNetwork.parse(notation) }
end

private def loopback_only : Amber::Support::TrustedProxies
  Amber::Support::TrustedProxies.new(networks("127.0.0.0/8", "::1"), trusts_unix_socket_peers: false)
end

private def loopback_writing_forwarded : Amber::Support::TrustedProxies
  Amber::Support::TrustedProxies.new(networks("127.0.0.0/8", "::1"), trusts_unix_socket_peers: false, reads_forwarded_header: true)
end

private def request_from(peer : Socket::Address?, headers : HTTP::Headers = HTTP::Headers.new) : HTTP::Request
  request = HTTP::Request.new("GET", "/", headers)
  request.remote_address = peer
  request
end

private def ip(address : String) : Socket::IPAddress
  Socket::IPAddress.new(address, 54_321)
end

private def client_address_of(request : HTTP::Request,
                              trusted_proxies : Amber::Support::TrustedProxies = loopback_only,
                              list_of_header_names : Array(String)? = nil) : String?
  Amber::Router::ClientAddress.resolve(request, trusted_proxies, list_of_header_names).try(&.address)
end

module Amber::Router
  describe ClientAddress do
    context "at the boundary: a forwarded chain fills the HTTP header block" do
      it "walks the trusted hops exactly up to the byte limit" do
        prefix = "Host: x\r\nX-Forwarded-For: 192.0.2.7"
        hop = ", 127.0.0.1"
        room = HTTP::MAX_HEADERS_SIZE.to_u16 - prefix.bytesize.to_u16 - 2_u16
        hop_bytes = hop.bytesize.to_u16
        fields = prefix + hop * (room // hop_bytes) + " " * (room % hop_bytes)
        fields.bytesize.should eq HTTP::MAX_HEADERS_SIZE - 2
        start = "GET / HTTP/1.1\r\n"
        parsed = HTTP::Request.from_io(IO::Memory.new(start + fields + "\r\n\r\n"))
        if parsed.is_a?(HTTP::Request)
          parsed.remote_address = ip("127.0.0.1")
          client_address_of(parsed).should eq "192.0.2.7"
        else
          fail "Expected an accepted field block at the limit, got #{parsed}"
        end
        outside = HTTP::Request.from_io(IO::Memory.new(start + fields + " \r\n\r\n"))
        outside.should eq HTTP::Status::REQUEST_HEADER_FIELDS_TOO_LARGE
      end

      it "resolves a single hop and stops at an empty field" do
        peer = ip("127.0.0.1")
        client_address_of(request_from(peer, HTTP::Headers{"X-Forwarded-For" => "192.0.2.7"})).should eq "192.0.2.7"
        client_address_of(request_from(peer, HTTP::Headers{"X-Forwarded-For" => ""})).should eq "127.0.0.1"
      end
    end

    describe ".resolve" do
      # RFC 7239 §4 permits a list. The HTTP reader bounds its wire
      # bytes, including the field CRLF and excluding the final blank line.
      context "at the boundary: Forwarded header bytes" do
        it "resolves an empty field, one element and a full block through the HTTP reader" do
          trusted = loopback_writing_forwarded
          full = "Forwarded: #{"for=127.0.0.1," * 1_168_u16}      for=192.0.2.7\r\n"
          full.bytesize.should eq 16_384_u16
          ["Forwarded:\r\n", "Forwarded: for=192.0.2.7\r\n", full].each do |field|
            parsed = HTTP::Request.from_io(IO::Memory.new("GET / HTTP/1.1\r\n#{field}\r\n"))
            if parsed.is_a?(HTTP::Request)
              parsed.remote_address = ip("127.0.0.1")
              expected = field == "Forwarded:\r\n" ? "127.0.0.1" : "192.0.2.7"
              client_address_of(parsed, trusted).should eq expected
            else
              fail "Expected a request, got #{parsed.inspect}"
            end
          end
        end
      end

      context "just past the boundary: Forwarded header bytes" do
        it "returns HTTP 431 before client selection at 16,385 bytes" do
          field = "Forwarded: #{"for=127.0.0.1," * 1_168_u16}       for=192.0.2.7\r\n"
          field.bytesize.should eq 16_385_u16
          parsed = HTTP::Request.from_io(IO::Memory.new("GET / HTTP/1.1\r\n#{field}\r\n"))
          parsed.should eq HTTP::Status::REQUEST_HEADER_FIELDS_TOO_LARGE
          parsed.as?(HTTP::Request).should be_nil
        end
      end

      # RFC 7239 §6 defines node-port. Amber accepts numeric ports
      # through 65535 and treats a malformed hop as the end of the chain.
      context "at the boundary: forwarded node ports" do
        it "accepts both endpoints in quoted Forwarded and plain X-Forwarded-For" do
          ["0", "65535"].each do |port|
            node = "198.51.100.7:#{port}"
            forwarded = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => %(for="#{node}")})
            legacy = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => node})
            client_address_of(forwarded, loopback_writing_forwarded).should eq "198.51.100.7"
            client_address_of(legacy).should eq "198.51.100.7"
          end
        end

        it "bounds allocations when selecting a client with a port" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => %(for="198.51.100.7:65535")})
          trusted = loopback_writing_forwarded
          expect_allocation_under(4_096_u64, "Forwarded client with port") do
            client_address_of(request, trusted)
          end
        end
      end

      context "just past the boundary: forwarded node ports" do
        it "stops at the malformed hop and resolves a later valid header on the same request" do
          trusted = loopback_writing_forwarded
          request = request_from(ip("127.0.0.1"))
          headers = request.headers
          client_address_of(request, trusted).should eq "127.0.0.1"
          ["", "-1", "65536", "000001", "1x"].each do |port|
            node = "198.51.100.7:#{port}"
            ForwardedHeader.node_address(node).should be_nil
            headers["Forwarded"] = %(for=192.0.2.7, for="#{node}")
            client_address_of(request, trusted).should eq "127.0.0.1"
            legacy = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => "192.0.2.7, #{node}"})
            client_address_of(legacy).should eq "127.0.0.1"
          end
          headers["Forwarded"] = %(for="198.51.100.7:0")
          client_address_of(request, trusted).should eq "198.51.100.7"
        end
      end

      # RFC 7239 §4 values are RFC 9110 tokens or quoted strings, and a
      # quoted string is read once, each quoted pair as its second byte
      # (RFC 9110 §5.6.4).
      context "at the boundary: quoted pairs in a Forwarded for= value" do
        {
          {"for=\"\\192.0.2.7\"", "192.0.2.7"},
          {"for=\"1\\9\\2.0.2.7\"", "192.0.2.7"},
          {"for=\"\\[2001:db8::7\\]:4711\"", "2001:db8::7"},
          {"for=\"[2001:db8::7]:4711\"", "2001:db8::7"},
          {"for=\"192.0.2.7\"", "192.0.2.7"},
        }.each do |field, expected|
          it "reads #{field.inspect} as #{expected}" do
            request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => field})
            client_address_of(request, loopback_writing_forwarded).should eq expected
          end
        end
      end

      context "just past the boundary: a quoted string read twice, or never closed" do
        {
          %(for="\\"192.0.2.7\\""),
          %(for="192.0.2.7\\"),
          %(for="192.0.2.7\\\\"),
        }.each do |field|
          it "treats #{field.inspect} as an unknown hop and keeps the proxy's address" do
            request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => field})
            client_address_of(request, loopback_writing_forwarded).should eq "127.0.0.1"
          end
        end

        it "does not unquote X-Forwarded-For, which has no quoted strings" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => %("192.0.2.7")})
          client_address_of(request).should eq "127.0.0.1"
        end
      end

      context "with an untrusted peer" do
        it "returns the peer and ignores X-Forwarded-For" do
          request = request_from(ip("203.0.113.9"), HTTP::Headers{"X-Forwarded-For" => "198.51.100.1"})
          client_address_of(request).should eq "203.0.113.9"
        end

        it "returns the peer and ignores Forwarded" do
          request = request_from(ip("203.0.113.9"), HTTP::Headers{"Forwarded" => "for=198.51.100.1"})
          client_address_of(request).should eq "203.0.113.9"
        end

        it "returns nil for a request with no peer" do
          request = request_from(nil, HTTP::Headers{"X-Forwarded-For" => "198.51.100.1"})
          client_address_of(request).should be_nil
        end
      end

      context "with a trusted proxy" do
        it "returns the address the proxy appended" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => "198.51.100.7"})
          client_address_of(request).should eq "198.51.100.7"
        end

        it "returns the peer when no forwarding header is present" do
          client_address_of(request_from(ip("127.0.0.1"))).should eq "127.0.0.1"
        end

        it "ignores a spoofed leftmost entry" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => "1.1.1.1, 198.51.100.7"})
          client_address_of(request).should eq "198.51.100.7"
        end

        it "skips several trusted hops" do
          trusted_proxies = Amber::Support::TrustedProxies.new(networks("127.0.0.0/8", "10.0.0.0/8"), trusts_unix_socket_peers: false)
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => "6.6.6.6, 198.51.100.7, 10.0.0.3, 10.0.0.2"})
          client_address_of(request, trusted_proxies).should eq "198.51.100.7"
        end

        it "returns the farthest hop when every hop is trusted" do
          trusted_proxies = Amber::Support::TrustedProxies.new(networks("127.0.0.0/8", "10.0.0.0/8"), trusts_unix_socket_peers: false)
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => "10.0.0.9, 10.0.0.2"})
          client_address_of(request, trusted_proxies).should eq "10.0.0.9"
        end

        it "reads several X-Forwarded-For header lines in order" do
          headers = HTTP::Headers.new
          headers.add("X-Forwarded-For", "1.1.1.1")
          headers.add("X-Forwarded-For", "198.51.100.7")
          client_address_of(request_from(ip("127.0.0.1"), headers)).should eq "198.51.100.7"
        end

        it "handles IPv6 peers and hops" do
          request = request_from(ip("::1"), HTTP::Headers{"X-Forwarded-For" => "2001:db8::bad, 2001:db8::7"})
          client_address_of(request).should eq "2001:db8::7"
        end

        it "strips a port from an IPv4 hop" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => "198.51.100.7:4711"})
          client_address_of(request).should eq "198.51.100.7"
        end

        it "treats a hop with text after the address or a bad port as malformed" do
          ["198.51.100.7:bogus", "198.51.100.7:99999", "198.51.100.7:", "[2001:db8::7]junk", "[2001:db8::7]:x", "[198.51.100.7]"].each do |hop|
            request = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => hop})
            client_address_of(request).should eq "127.0.0.1"
          end
        end

        it "stops at an empty hop instead of skipping over it" do
          ["6.6.6.6,", "6.6.6.6, ", "6.6.6.6,,"].each do |header_value|
            request = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => header_value})
            client_address_of(request).should eq "127.0.0.1"
          end
        end

        it "ignores a Forwarded header the client sent through the proxy" do
          headers = HTTP::Headers{"Forwarded" => "for=6.6.6.6", "X-Forwarded-For" => "198.51.100.7"}
          client_address_of(request_from(ip("127.0.0.1"), headers)).should eq "198.51.100.7"
        end

        it "ignores Forwarded even when no X-Forwarded-For is present" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => "for=6.6.6.6"})
          client_address_of(request).should eq "127.0.0.1"
        end

        it "stops at a malformed hop and returns the nearest verified address" do
          trusted_proxies = Amber::Support::TrustedProxies.new(networks("127.0.0.0/8", "10.0.0.0/8"), trusts_unix_socket_peers: false)
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => "198.51.100.7, not-an-ip, 10.0.0.2"})
          client_address_of(request, trusted_proxies).should eq "10.0.0.2"
        end

        it "returns the peer when the only hop is malformed" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => "999.1.1.1"})
          client_address_of(request).should eq "127.0.0.1"
        end
      end

      context "when the proxy writes the Forwarded header" do
        it "reads for= from the right" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => "for=1.1.1.1, for=198.51.100.7;proto=https"})
          client_address_of(request, loopback_writing_forwarded).should eq "198.51.100.7"
        end

        it "reads a quoted, bracketed IPv6 node with a port" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => %(for="[2001:db8:cafe::17]:4711")})
          client_address_of(request, loopback_writing_forwarded).should eq "2001:db8:cafe::17"
        end

        it "returns the peer when a client's unterminated quote would swallow the proxy's element" do
          headers = HTTP::Headers{"Forwarded" => %(for=6.6.6.6;unused=", for=198.51.100.7)}
          client_address_of(request_from(ip("127.0.0.1"), headers), loopback_writing_forwarded).should eq "127.0.0.1"
        end

        it "accepts an obfuscated port" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => %(for="198.51.100.7:_8080")})
          client_address_of(request, loopback_writing_forwarded).should eq "198.51.100.7"
        end

        it "walks every Forwarded line as one list, the last line nearest" do
          headers = HTTP::Headers.new
          headers.add("Forwarded", "for=6.6.6.6")
          headers.add("Forwarded", "for=198.51.100.7")
          client_address_of(request_from(ip("127.0.0.1"), headers), loopback_writing_forwarded).should eq "198.51.100.7"

          headers = HTTP::Headers.new
          headers.add("Forwarded", "for=198.51.100.7")
          headers.add("Forwarded", "for=127.0.0.2")
          client_address_of(request_from(ip("127.0.0.1"), headers), loopback_writing_forwarded).should eq "198.51.100.7"
        end

        it "accepts an obfuscated port of one character after the underscore" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => %(for="198.51.100.7:_a")})
          client_address_of(request, loopback_writing_forwarded).should eq "198.51.100.7"
        end

        it "treats an obfuscated port with nothing after the underscore, or another character, as malformed" do
          {"_", "_a$"}.each do |port|
            request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => %(for="198.51.100.7:#{port}")})
            client_address_of(request, loopback_writing_forwarded).should eq "127.0.0.1"
          end
        end

        it "accepts a bare IPv6 address as a node" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => "for=2001:db8::7"})
          client_address_of(request, loopback_writing_forwarded).should eq "2001:db8::7"
        end

        it "ignores an X-Forwarded-For header the client sent through the proxy" do
          headers = HTTP::Headers{"Forwarded" => "for=198.51.100.7", "X-Forwarded-For" => "6.6.6.6"}
          client_address_of(request_from(ip("127.0.0.1"), headers), loopback_writing_forwarded).should eq "198.51.100.7"
        end

        it "treats an obfuscated or unknown node as malformed" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => "for=198.51.100.7, for=unknown"})
          client_address_of(request, loopback_writing_forwarded).should eq "127.0.0.1"
        end

        it "treats an element without for= as malformed" do
          request = request_from(ip("127.0.0.1"), HTTP::Headers{"Forwarded" => "for=198.51.100.7, proto=https"})
          client_address_of(request, loopback_writing_forwarded).should eq "127.0.0.1"
        end
      end

      context "with named headers" do
        it "reads the first named header that is present, from a trusted proxy" do
          headers = HTTP::Headers{"X-Forwarded-For" => "1.1.1.1", "CF-Connecting-IP" => "198.51.100.7"}
          request = request_from(ip("127.0.0.1"), headers)
          client_address_of(request, list_of_header_names: ["X-Unmatched", "CF-Connecting-IP"]).should eq "198.51.100.7"
        end

        it "ignores the named header from an untrusted peer" do
          request = request_from(ip("203.0.113.9"), HTTP::Headers{"CF-Connecting-IP" => "198.51.100.7"})
          client_address_of(request, list_of_header_names: ["CF-Connecting-IP"]).should eq "203.0.113.9"
        end
      end

      context "with a UNIX socket peer" do
        it "reads the forwarded chain when the server listens on a UNIX socket" do
          trusted_proxies = Amber::Support::TrustedProxies.new(networks("127.0.0.0/8"), trusts_unix_socket_peers: true)
          request = request_from(Socket::UNIXAddress.new("/run/app.sock"), HTTP::Headers{"X-Forwarded-For" => "1.1.1.1, 198.51.100.7"})
          client_address_of(request, trusted_proxies).should eq "198.51.100.7"
        end

        it "returns nil when the UNIX socket peer is not trusted" do
          request = request_from(Socket::UNIXAddress.new("/run/app.sock"), HTTP::Headers{"X-Forwarded-For" => "198.51.100.7"})
          client_address_of(request).should be_nil
        end
      end
    end
  end
end

describe HTTP::Request do
  describe "#client_ip" do
    context "at the boundary: the last valid forwarded port" do
      it "keeps the client address through the request accessor" do
        request = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => "198.51.100.7:65535"})
        request.client_ip.should eq Socket::IPAddress.new("198.51.100.7", 0)
      end
    end

    context "just past the boundary: a forwarded address without a peer" do
      it "returns nil without a trusted peer to vouch for the header" do
        request = request_from(nil, HTTP::Headers{"X-Forwarded-For" => "198.51.100.7:65535"})
        request.client_ip.should be_nil
      end
    end

    it "uses the application's trusted proxy setting" do
      trusted = request_from(ip("127.0.0.1"), HTTP::Headers{"X-Forwarded-For" => "1.1.1.1, 198.51.100.7"})
      spoofed = request_from(ip("203.0.113.9"), HTTP::Headers{"X-Forwarded-For" => "198.51.100.7"})

      trusted.client_ip.try(&.address).should eq "198.51.100.7"
      spoofed.client_ip.try(&.address).should eq "203.0.113.9"
    end
  end
end

describe "A proxy on a UNIX socket" do
  it "is trusted for the scheme and client address when the server listens on that socket" do
    with_short_socket_directory do |directory|
      server_config = Amber.settings.server
      socket_path = File.join(directory, "trusted-proxy.sock")
      server = HTTP::Server.new do |context|
        request = context.request
        context.cookies.encrypted.set("amber.session", "session-id", http_only: true, secure: true)
        context.cookies.write(context.response.headers)
        context.response.print "#{request.scheme} #{request.client_ip.try(&.address)}"
      end
      server.bind_unix(socket_path)
      spawn(name: "unix socket proxy spec server") { server.listen }

      begin
        server_config.unix_socket = socket_path
        forwarded_headers = HTTP::Headers{"X-Forwarded-Proto" => "https", "X-Forwarded-For" => "1.1.1.1, 198.51.100.7"}
        response = HTTP::Client.new(UNIXSocket.new(socket_path)).get("/login", headers: forwarded_headers)
        response.body.should eq "https 198.51.100.7"
        response.headers["Set-Cookie"].should contain "Secure"

        server_config.unix_socket = nil
        untrusted = HTTP::Client.new(UNIXSocket.new(socket_path)).get("/login", headers: forwarded_headers)
        untrusted.body.should eq "http "
        untrusted.headers.get?("Set-Cookie").should be_nil
      ensure
        server_config.unix_socket = nil
        server.close
      end
    end
  end
end

describe "a Forwarded node without an address (RFC 7239 section 6)" do
  # The proxy at 10.0.0.2 is trusted too, so the hop behind it is read next.
  trusted_proxies = Amber::Support::TrustedProxies.new(networks("127.0.0.0/8", "10.0.0.0/8"), trusts_unix_socket_peers: false, reads_forwarded_header: true)

  {
    "an address"                                  => {"for=198.51.100.7", "198.51.100.7"},
    "the shortest obfuscated node"                => {"for=_a", "10.0.0.2"},
    "an underscore alone, one character below it" => {"for=_", "10.0.0.2"},
    "an obfuscated node"                          => {"for=_node", "10.0.0.2"},
    "an obfuscated node and port"                 => {"for=\"_node:_8080\"", "10.0.0.2"},
    "unknown"                                     => {"for=unknown", "10.0.0.2"},
    "an element without for="                     => {"proto=https", "10.0.0.2"},
  }.each do |description, (element, client_address)|
    it "takes #{client_address} for #{description} between a claimed hop and a trusted proxy" do
      headers = HTTP::Headers{"Forwarded" => "for=6.6.6.6, #{element}, for=10.0.0.2"}
      client_address_of(request_from(ip("127.0.0.1"), headers), trusted_proxies).should eq client_address
    end
  end

  it "takes the peer when Forwarded is missing" do
    client_address_of(request_from(ip("127.0.0.1")), trusted_proxies).should eq "127.0.0.1"
  end
end
