require "../../spec_helper"
require "../../support/fragmented_request"

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  private NEXT_REQUEST = "GET /next HTTP/1.1\r\nHost: x\r\n\r\n"

  private def serve_request(raw : String, &handler : HTTP::Handler::HandlerProc) : String
    output = IO::Memory.new
    Amber::Server::RequestLoop.new(handler).process(IO::Memory.new(raw), output)
    output.to_s
  end

  # A well-formed next request makes accidental connection reuse observable.
  private def expect_refusal(raw : String, status : String = "400 Bad Request") : Nil
    calls = 0_u8
    bytes = serve_request(raw + NEXT_REQUEST) { calls += 1_u8 }
    calls.should eq 0
    bytes.should start_with "HTTP/1.1 #{status}\r\n"
    bytes.should contain "\r\nConnection: close\r\n"
    bytes.should end_with "\r\n\r\n#{status}\n"
  end

  describe Amber::Server::RequestLoop do
    context "RFC 9112 §3 and §3.2 request line" do
      it "accepts HTTP/1.0 and the visible target edges on HTTP/1.1" do
        serve_request("GET / HTTP/1.0\r\n\r\n") { }.should start_with "HTTP/1.0 200 OK\r\n"
        serve_request("M-SEARCH /!~ HTTP/1.1\r\nHost: x\r\n\r\n") { }.should start_with "HTTP/1.1 200 OK\r\n"
      end

      {"GET /", " / HTTP/1.1", "GET  HTTP/1.1", "GET / HTTP/0.9", "GET / HTTP/2.0", "G(T / HTTP/1.1",
       "GET /a\0b HTTP/1.1", "GET /a\x1Fb HTTP/1.1", "GET /a\x7Fb HTTP/1.1"}.each do |line|
        it "refuses #{line.inspect} before dispatch" do
          expect_refusal("#{line}\r\nHost: x\r\n\r\n")
        end
      end
    end

    context "RFC 9112 §3.2 Host" do
      {"", "Host: x\r\n"}.each do |fields|
        it "allows zero or one Host field on HTTP/1.0 (#{fields.inspect})" do
          calls = 0_u8
          raw = "GET / HTTP/1.0\r\n#{fields}\r\n"
          bytes = serve_request(raw + NEXT_REQUEST) { calls += 1_u8 }
          calls.should eq 1
          bytes.should eq "HTTP/1.0 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        end
      end

      {"Host: x\r\nhOsT: x", "Host: x\r\nHost: y", "Host: a b", "Host:"}.each do |fields|
        it "refuses repeated or invalid Host on HTTP/1.0 (#{fields.inspect})" do
          calls = 0_u8
          raw = "GET / HTTP/1.0\r\n#{fields}\r\n\r\n"
          bytes = serve_request(raw + NEXT_REQUEST) { calls += 1_u8 }
          calls.should eq 0
          bytes.should eq "HTTP/1.0 400 Bad Request\r\nContent-Type: text/plain\r\n" \
                          "Content-Length: 16\r\nConnection: close\r\n\r\n400 Bad Request\n"
        end
      end

      it "accepts a single name, encoded name, address or bracketed literal and both port edges" do
        {"x", "ex%61mple.org", "x%41", "x:00065535", "127.0.0.1:0", "[::1]:65535", "[v1.a:b]"}.each do |host|
          serve_request("GET / HTTP/1.1\r\nhOsT: #{host}\r\n\r\n") { }.should start_with "HTTP/1.1 200 OK\r\n"
        end
      end

      it "requires Host on HTTP/1.1 even with an absolute target" do
        expect_refusal("GET / HTTP/1.1\r\n\r\n")
        expect_refusal("GET http://x/ HTTP/1.1\r\n\r\n")
      end

      # RFC 3986 §3.2.2 requires a hexadecimal version and a nonempty address.
      it "dispatches the shortest IPvFuture literal [v1.a] once" do
        calls = 0_u8
        bytes = serve_request("GET / HTTP/1.1\r\nHost: [v1.a]\r\n\r\n") { calls += 1_u8 }
        calls.should eq 1
        bytes.should start_with "HTTP/1.1 200 OK\r\n"
      end

      {"[v1.]", "[v12.]", "[v.ab]", "[vg.a]"}.each do |host|
        it "refuses IPvFuture #{host} with an empty component or invalid version" do
          expect_refusal("GET / HTTP/1.1\r\nHost: #{host}\r\n\r\n")
        end
      end

      # RFC 9110 §7.2 uses the zero-or-more-digit port of RFC 3986 §3.2.3.
      # A bare colon after the host means the explicit port is absent.
      {"example.test", "[::1]"}.each do |host|
        {"", ":"}.each do |suffix|
          {"/items", "http://#{host}#{suffix}/items"}.each do |target|
            it "normalizes an omitted or empty port for #{host}#{suffix} on #{target}" do
              hostname = host == "[::1]" ? "::1" : host
              router = Amber::Router::Router.new
              handler = ->(_context : HTTP::Server::Context) { }
              rule = Amber::Router::Constraints::Host.new(hostname)
              router.add(Amber::Route.new("GET", "/items", handler, request_constraint: rule))
              raw = "GET #{target} HTTP/1.1\r\nHost: \t#{host}#{suffix} \t\r\n\r\n"
              calls = 0_u8
              bytes = serve_request(raw) do |context|
                calls += 1_u8
                request = context.request
                request.headers["Host"].should eq host
                request.hostname.should eq hostname
                request.port.should be_nil
                router.match_by_request(request).found?.should be_true
              end
              calls.should eq 1_u8
              bytes.should start_with "HTTP/1.1 200 OK\r\n"
            end
          end
        end
      end

      {"/items", "http://[::1]:65535/items"}.each do |target|
        it "routes an IPv6 literal at port 65535 on #{target}" do
          raw = "GET #{target} HTTP/1.1\r\nHost: \t[::1]:65535\t\r\n\r\n"
          calls = 0_u8
          bytes = serve_request(raw) do |context|
            calls += 1_u8
            request = context.request
            request.hostname.should eq "::1"
            request.port.should eq 65_535
            Amber::Router::Constraints::Host.new("::1").matches?(request).should be_true
            Amber::Router::Constraints::Host.new("::2").matches?(request).should be_false
            Amber::Router::Constraints::Host.new("[").matches?(request).should be_false
          end
          calls.should eq 1_u8
          bytes.should start_with "HTTP/1.1 200 OK\r\n"
        end
      end

      {"example.test::", "[::1]::", "[::1]:65536", ":"}.each do |authority|
        it "rejects a second delimiter, absent host or excessive port in #{authority}" do
          expect_refusal("GET / HTTP/1.1\r\nHost: #{authority}\r\n\r\n")
          expect_refusal("GET http://#{authority}/ HTTP/1.1\r\nHost: x\r\n\r\n")
        end
      end

      # RFC 9110 §7.2 and RFC 3986 §3.2.3 permit a single optional port.
      {"example.test", "[::1]"}.each do |host|
        {"0", "80", "65535"}.each do |digits|
          authority = "#{host}:#{digits}:"
          {"GET / HTTP/1.1\r\nHost: #{authority}\r\n\r\n",
           "GET http://#{authority}/ HTTP/1.1\r\nHost: x\r\n\r\n"}.each do |raw|
            it "refuses a colon after the numeric port in #{raw.inspect}" do
              expect_refusal(raw)
            end
          end
        end
      end

      # RFC 9110 §7.2: 'Host = uri-host [ ":" port ]'. The 0–65535 range is #1642 policy.
      {"", "x\r\nhost: x", "x\r\nHost: y", "a:-1", "a:65536", "a:+1", "a::", "a b",
       "user@x", "x/path", "x%fe%", "x%4", "x:655359", "[]", "[abc]", "[::1", "[::1]x", "::1", "[v.a]", "[::1%en0]", "x%gg"}.each do |host|
        it "rejects #{host.inspect}" do
          expect_refusal("GET / HTTP/1.1\r\nHost: #{host}\r\n\r\n")
        end
      end
    end

    # RFC 9110 §9.3.6 and RFC 9112 §3.2.3. CONNECT has no default port.
    context "CONNECT authority-form" do
      {"example.test", "[::1]"}.each do |destination|
        {"1", "443", "65535"}.each do |port|
          it "accepts a CONNECT destination of #{destination}:#{port}" do
            target = "#{destination}:#{port}"
            raw = "CONNECT #{target} HTTP/1.1\r\nHost: #{target}\r\n\r\n"
            calls = 0_u8
            bytes = serve_request(raw) do |context|
              calls += 1_u8
              context.request.resource.should eq target
              context.request.headers["Host"].should eq target
              context.response.upgrade { |_io| }
            end
            calls.should eq 1_u8
            bytes.should start_with "HTTP/1.1 200 OK\r\n"
          end
        end

        {"", ":", ":0", ":000", ":+1", ":-1", ":x", ":65536", ":80:", ":80/path", ":80?query"}.each do |suffix|
          it "refuses an invalid CONNECT destination #{destination}#{suffix}" do
            expect_refusal("CONNECT #{destination}#{suffix} HTTP/1.1\r\nHost: proxy.test:443\r\n\r\n")
          end
        end
      end

      {":443", "/", "*", "http://example.test:443/", "user@example.test:443", "::1:443"}.each do |target|
        it "refuses an invalid CONNECT host or target form #{target}" do
          expect_refusal("CONNECT #{target} HTTP/1.1\r\nHost: proxy.test:443\r\n\r\n")
        end
      end

      it "requires a Host field even with a complete CONNECT destination" do
        expect_refusal("CONNECT example.test:443 HTTP/1.1\r\n\r\n")
      end
    end

    # An absolute request target supplies its own authority even though
    # HTTP/1.1 still requires exactly one valid Host field on the wire.
    context "RFC 9112 §3.2.2 absolute-form authority" do
      {"other.test:81", " \tother.test:81 \t"}.each do |field|
        it "routes by the absolute target independently of Host padding (#{field.inspect})" do
          raw = "GET http://shop.test:0/catalog?q=1 HTTP/1.1\r\nHost:#{field}\r\n\r\n"
          constraint = Amber::Router::Constraints::Host.new("shop.test")
          calls = 0_u8
          matched = false
          authority = ""
          port = nil
          bytes = serve_request(raw + NEXT_REQUEST) do |context|
            calls += 1_u8
            request = context.request
            if calls == 1
              authority = request.headers["Host"]
              matched = constraint.matches?(request)
              if parsed_port = request.port
                port = parsed_port.to_u16
              end
            else
              request.headers["Host"].should eq "x"
            end
          end
          calls.should eq 2
          authority.should eq "shop.test:0"
          matched.should be_true
          port.should eq 0_u16
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" * 2
        end
      end

      {"example.test:8080", "example.test:80 ", "\texample.test:8080\t"}.each do |field|
        it "matches the target path and port with a supplied Host of #{field.inspect}" do
          router = Amber::Router::Router.new
          handler = ->(_context : HTTP::Server::Context) { }
          rule = Amber::Router::Constraints::Host.new("example.test")
          router.add(Amber::Route.new("GET", "/items", handler, request_constraint: rule))
          target = "http://example.test:8080/items?q=one"
          raw = "GET #{target} HTTP/1.1\r\nHost: #{field}\r\n\r\n"
          calls = 0_u8
          matched = false
          authority = ""
          port = nil
          path = ""
          query = nil
          url = ""
          bytes = serve_request(raw) do |context|
            calls += 1_u8
            request = context.request
            matched = router.match_by_request(request).found?
            authority = request.headers["Host"]
            if value = request.port
              port = value.to_u16
            end
            path = request.path
            query = request.query
            url = request.url
          end
          calls.should eq 1_u8
          matched.should be_true
          authority.should eq "example.test:8080"
          port.should eq 8080_u16
          path.should eq "/items"
          query.should eq "q=one"
          url.should eq target
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        end
      end

      it "keeps the absolute target name with no path or an empty HTTP port" do
        {"http://x", "http://x:", "http://x:?q=one"}.each do |target|
          raw = "GET #{target} HTTP/1.1\r\nHost: y:99\r\n\r\n"
          observed = ""
          bytes = serve_request(raw) do |context|
            request = context.request
            observed = request.headers["Host"]
            request.path.should eq "/"
            request.port.should be_nil
          end
          observed.should eq "x"
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        end
      end

      it "preserves an escaped registered name and its encoded path" do
        observed = ""
        raw = "GET http://ex%61mple.test/a%2Fb HTTP/1.1\r\nHost: y\r\n\r\n"
        bytes = serve_request(raw) do |context|
          observed = context.request.headers["Host"]
          context.request.path.should eq "/a%2Fb"
        end
        observed.should eq "ex%61mple.test"
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      end

      it "uses an empty authority for a non-HTTP absolute URI without one" do
        {"", "received.test"}.each do |field|
          observed = nil
          raw = "GET urn:example:item HTTP/1.1\r\nHost: #{field}\r\n\r\n"
          bytes = serve_request(raw) { |context| observed = context.request.headers["Host"]? }
          observed.should eq ""
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        end
      end

      it "takes the last legal port from a bracketed absolute target without a Host on HTTP/1.0" do
        raw = "GET HtTpS://[::1]:65535?size=1 HTTP/1.0\r\n\r\n"
        calls = 0_u8
        authority = nil
        hostname = nil
        port = nil
        bytes = serve_request(raw + NEXT_REQUEST) do |context|
          calls += 1_u8
          request = context.request
          authority = request.headers["Host"]?
          hostname = request.hostname
          if parsed_port = request.port
            port = parsed_port.to_u16
          end
        end
        calls.should eq 1
        authority.should eq "[::1]:65535"
        hostname.should eq "::1"
        port.should eq 65_535_u16
        bytes.should eq "HTTP/1.0 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      end

      it "clears a supplied port when the absolute authority omits one" do
        raw = "GET https://shop.test HTTP/1.1\r\nHost: other.test:81 \t\r\n\r\n"
        calls = 0_u8
        authority = ""
        has_port = true
        bytes = serve_request(raw) do |context|
          calls += 1_u8
          authority = context.request.headers["Host"]
          has_port = context.request.port ? true : false
        end
        calls.should eq 1
        authority.should eq "shop.test"
        has_port.should be_false
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      end

      it "keeps Host on origin and asterisk forms and accepts authority-form CONNECT" do
        {"GET //relative.test:90/path", "GET /?url=http://other.test", "OPTIONS *", "CONNECT x:80"}.each do |line|
          raw = "#{line} HTTP/1.1\r\nHost: x:80 \t\r\n\r\n"
          authority = ""
          bytes = serve_request(raw) do |context|
            authority = context.request.headers["Host"]
            context.response.upgrade { |_io| } if line == "CONNECT x:80"
          end
          authority.should eq "x:80"
          if line == "CONNECT x:80"
            bytes.should eq "HTTP/1.1 200 OK\r\n\r\n"
          else
            bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
          end
        end
      end

      {"http:///path", "https://:80/", "http://x:65536/", "https://[::1]:65536/",
       "http://bad%/path", "https://x:abc/path", "http://x:9999999999999999999999",
       "https:/path", "http:opaque", "http://x/path#fragment", "1://x", "a!://x", "relative"}.each do |target|
        it "refuses an invalid absolute HTTP authority in #{target.inspect}" do
          expect_refusal("GET #{target} HTTP/1.1\r\nHost: shop.test\r\n\r\n")
        end
      end

      it "still checks the supplied Host count and syntax on an absolute target" do
        expect_refusal("GET http://x/ HTTP/1.1\r\nHost: x\r\nHost: y\r\n\r\n")
        expect_refusal("GET http://x/ HTTP/1.1\r\nHost: x:65536\r\n\r\n")
        expect_refusal("GET http://x/ HTTP/1.1\r\nHost: \t\r\n\r\n")
        expect_refusal("GET urn:example:item HTTP/1.1\r\n\r\n")
      end
    end

    context "RFC 9112 §6.3 items 5 and 6 Content-Length" do
      it "accepts no length and zero bytes, and consumes identical repeated lengths once" do
        calls = 0_u8
        raw = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n" \
              "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\nz"
        bytes = serve_request(raw + NEXT_REQUEST) do |context|
          calls += 1_u8
          if body = context.request.body
            context.response.print body.gets_to_end
          end
        end
        calls.should eq 3
        bytes.should contain "\r\n\r\nzHTTP/1.1 200 OK\r\n"
      end

      # RFC 9112 §6.3 item 6 says its "decimal value defines the expected message body length".
      it "accepts UInt64::MAX and stops after an unread body" do
        calls = 0_u8
        remaining = 0_u64
        raw = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 18446744073709551615\r\n\r\n"
        bytes = serve_request(raw + NEXT_REQUEST) do |context|
          calls += 1_u8
          wrapper = context.request.body.should be_a(Amber::Server::RetirableRequestBody)
          fixed = wrapper.wrapped_body.should be_a(HTTP::FixedLengthContent)
          remaining = fixed.read_remaining
          context.response.print "body"
        end
        remaining.should eq UInt64::MAX
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 4\r\n\r\nbody"
        calls.should eq 1
      end

      # RFC 9112 §9.3 requires reading the "entire request message body" for reuse.
      it "ends the connection with exactly one unread byte and reuses it at zero" do
        {false, true}.each do |read_last|
          raw = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\n\r\nab"
          calls = 0_u8
          bytes = serve_request(raw + NEXT_REQUEST) do |context|
            calls += 1_u8
            if calls == 1
              wrapper = context.request.body.should be_a(Amber::Server::RetirableRequestBody)
              fixed = wrapper.wrapped_body.should be_a(HTTP::FixedLengthContent)
              fixed.read_remaining.should eq 2_u64
              wrapper.read_byte.should eq 'a'.ord.to_u8
              fixed.read_remaining.should eq 1_u64
              if read_last
                wrapper.read_byte.should eq 'b'.ord.to_u8
                fixed.read_remaining.should eq 0_u64
              end
            end
          end
          calls.should eq(read_last ? 2 : 1)
          option = read_last ? "keep-alive" : "close"
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: #{option}\r\nContent-Length: 0\r\n\r\n" * calls
        end
      end

      {6_u8, 7_u8}.each do |declared|
        it "signals close after EOF leaves #{declared} declared bytes only partly read" do
          raw = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: #{declared}\r\n\r\nhello"
          calls = 0_u8
          bytes = serve_request(raw) do |context|
            calls += 1_u8
            body = context.request.body.should be_a(Amber::Server::RetirableRequestBody)
            fixed = body.wrapped_body.should be_a(HTTP::FixedLengthContent)
            fixed.read_remaining.should eq declared
            body.gets_to_end.should eq "hello"
            fixed.read_remaining.should eq(declared - 5_u8)
          end
          calls.should eq 1
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        end
      end

      {false, true}.each do |read_final_chunk|
        it "announces closure until the final chunk is consumed (complete: #{read_final_chunk})" do
          raw = "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n1\r\na\r\n0\r\n\r\n"
          calls = 0_u8
          bytes = serve_request(raw + NEXT_REQUEST) do |context|
            calls += 1_u8
            if calls == 1
              body = context.request.body.should be_a(Amber::Server::RetirableRequestBody)
              body.closed?.should be_false
              body.read_byte.should eq 'a'.ord.to_u8
              body.closed?.should be_false
              body.read_byte.should be_nil if read_final_chunk
              body.closed?.should eq read_final_chunk
            end
          end
          calls.should eq(read_final_chunk ? 2 : 1)
          option = read_final_chunk ? "keep-alive" : "close"
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: #{option}\r\nContent-Length: 0\r\n\r\n" * calls
        end
      end

      it "preserves an earlier flush but stops at the first unread byte after the handler returns" do
        head = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\n\r\n"
        input = IO::Memory.new(head + "a" + NEXT_REQUEST)
        output = IO::Memory.new
        committed = ""
        calls = 0_u8
        processor = Amber::Server::RequestLoop.new do |context|
          calls += 1_u8
          context.response.content_length = 1
          context.response.print "x"
          context.response.flush
          committed = output.to_s
        end
        processor.process(input, output)
        calls.should eq 1
        committed.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 1\r\n\r\nx"
        output.to_s.should eq committed
        input.pos.should eq head.bytesize
      end

      # RFC 9112 §5.1 excludes outer SP and HTAB before interpreting the value.
      {"1 ", "1\t", "\t 1 \t ", " 1\t\r\nContent-Length: 1 "}.each do |value|
        it "accepts outer padding on a decimal length (#{value.inspect})" do
          raw = "POST / HTTP/1.1\r\nHost: x\r\ncOnTeNt-LeNgTh:#{value}\r\n\r\nx"
          calls = 0_u8
          bytes = serve_request(raw + NEXT_REQUEST) do |context|
            calls += 1_u8
            if calls == 1
              context.request.headers.get("Content-Length").each { |length| length.should eq "1" }
              body = context.request.body.should_not be_nil
              body.gets_to_end.should eq "x"
            end
          end
          calls.should eq 2
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" * 2
        end
      end

      {false, true}.each do |can_peek|
        it "parses a split padded length and leaves body bytes intact (peek: #{can_peek})" do
          prefix = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1"
          raw = prefix + "\t \r\n\r\nx" + NEXT_REQUEST
          original = raw.to_slice.dup
          input = FragmentedRequest.new(raw, prefix.bytesize.to_u8, can_peek: can_peek)
          output = IO::Memory.new
          calls = 0_u8
          processor = Amber::Server::RequestLoop.new do |context|
            calls += 1_u8
            if calls == 1
              context.request.headers["Content-Length"].should eq "1"
              context.request.body.should_not(be_nil).gets_to_end.should eq "x"
            end
          end
          processor.process(input, output)
          calls.should eq 2
          raw.to_slice.should eq original
          output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" * 2
        end
      end

      it "charges split length padding up to the last byte before a complete field" do
        # Each field line is charged with its CRLF on every read path (#1975):
        # Content-Length through both padding bytes is 21, Host 9.
        prefix = "POST / HTTP/1.1\r\nContent-Length: 1"
        input = FragmentedRequest.new(prefix + "\t \r\nHost: x\r\n\r\nx" + NEXT_REQUEST, prefix.bytesize.to_u8)
        output = IO::Memory.new
        calls = 0_u8
        payload = ""
        processor = Amber::Server::RequestLoop.new do |context|
          calls += 1_u8
          if body = context.request.body
            payload = body.gets_to_end
          end
        end
        processor.max_headers_size = 30
        processor.process(input, output)
        calls.should eq 2_u8
        payload.should eq "x"
        output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" * 2
      end

      it "refuses one extra split padding byte before the same complete field" do
        prefix = "POST / HTTP/1.1\r\nContent-Length: 1"
        input = FragmentedRequest.new(prefix + "\t  \r\nHost: x\r\n\r\nx" + NEXT_REQUEST, prefix.bytesize.to_u8)
        output = IO::Memory.new
        calls = 0_u8
        processor = Amber::Server::RequestLoop.new { calls += 1_u8 }
        processor.max_headers_size = 30
        processor.process(input, output)
        calls.should eq 0_u8
        output.to_s.should eq "HTTP/1.1 431 Request Header Fields Too Large\r\nContent-Type: text/plain\r\n" \
                              "Content-Length: 36\r\nConnection: close\r\n\r\n431 Request Header Fields Too Large\n"
      end

      it "charges the original field bytes before trimming a padded zero length" do
        # Host is 9 bytes. Content-Length is 19 with CRLF, before padding.
        head = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 0" + " " * 16_356_u16
        bytes = serve_request(head + "\r\n\r\n" + NEXT_REQUEST) do |context|
          if context.request.path == "/"
            context.request.headers["Content-Length"].should eq "0"
          end
        end
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" * 2
        expect_refusal(head + "\t\r\n\r\n", "431 Request Header Fields Too Large")
      end

      {"", " \t ", "-1", "+1", "1 0", "1\t0", "1\v", "1\f", "1x", "\v1", "\f1", "\r1", "1, 1", "1, 2", "1\r\nContent-Length: 2", "18446744073709551616"}.each do |length|
        it "rejects #{length.inspect} with a final 400" do
          expect_refusal("POST / HTTP/1.1\r\nHost: x\r\nContent-Length: #{length}\r\n\r\n")
        end
      end
    end

    context "RFC 9112 §9.6 final responses" do
      it "keeps a connection by default but honors a mixed-case close token even after a response reset" do
        raw = "GET / HTTP/1.1\r\nHost: x\r\nConnection: keep-alive, CLOSE\r\n\r\n"
        calls = 0_u8
        bytes = serve_request(NEXT_REQUEST + raw + NEXT_REQUEST) do |context|
          calls += 1_u8
          context.response.respond_with_status(:bad_request) if calls == 2
        end
        calls.should eq 2
        bytes.should start_with "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\n"
        bytes.should contain "400 Bad Request\r\n"
        bytes.should contain "\r\nConnection: close\r\n"
      end

      it "accepts the last request line and header sizes on the peek path" do
        raw = "GET /#{"a" * 8177} HTTP/1.1\r\nHost: x\r\nX: #{"a" * 16370}\r\n\r\n"
        serve_request(raw) { }.should start_with "HTTP/1.1 200 OK\r\n"
      end

      # Preserve Crystal's size refusals when the same line also has a control byte.
      it "keeps 414 and 431 at one byte over each limit despite invalid whitespace" do
        expect_refusal("GET /\v#{"x" * 8177} HTTP/1.1\r\nHost: x\r\n\r\n", "414 URI Too Long")
        expect_refusal("GET / HTTP/1.1\r\nHost:\v#{"x" * 16377}\r\n\r\n", "431 Request Header Fields Too Large")
      end

      it "signals close on malformed framing, oversized lines and headers, and unsupported codings" do
        expect_refusal("POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n")
        expect_refusal("POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nContent-Length: 1\r\n\r\n")
        expect_refusal("POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nContent-Length: invalid\r\n\r\n")
        expect_refusal("GET /#{"a" * 8178} HTTP/1.1\r\nHost: x\r\n\r\n", "414 URI Too Long")
        expect_refusal("GET / HTTP/1.1\r\nHost: x\r\nX: #{"a" * 16371}\r\n\r\n", "431 Request Header Fields Too Large")
        expect_refusal("POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: gzip, chunked\r\n\r\n", "501 Not Implemented")
      end
    end

    context "RFC 9112 §6.3 item 8 and §9.3 HTTP/1.0 persistence" do
      it "ends HTTP/1.0 by default even with a buffered response" do
        bytes = serve_request("GET / HTTP/1.0\r\n\r\n" + NEXT_REQUEST) { }
        bytes.should eq "HTTP/1.0 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      end

      it "announces close when a status response resets HTTP/1.0 keep-alive" do
        first = "GET / HTTP/1.0\r\nConnection: Keep-Alive\r\n\r\n"
        input = IO::Memory.new(first + NEXT_REQUEST)
        output = IO::Memory.new
        calls = 0_u8
        processor = Amber::Server::RequestLoop.new do |context|
          calls += 1_u8
          context.response.respond_with_status(:bad_request)
        end
        processor.process(input, output)
        calls.should eq 1
        input.pos.should eq first.bytesize
        output.to_s.should eq "HTTP/1.0 400 Bad Request\r\nContent-Type: text/plain\r\n" \
                              "Content-Length: 16\r\nConnection: close\r\n\r\n400 Bad Request\n"
      end

      it "preserves nominated fields when a reset removes HTTP/1.0 keep-alive" do
        raw = "GET / HTTP/1.0\r\nConnection: Keep-Alive\r\n\r\n"
        calls = 0_u8
        bytes = serve_request(raw + NEXT_REQUEST) do |context|
          calls += 1_u8
          context.response.reset
          context.response.headers["Connection"] = "X-Hop"
          context.response.headers["X-Hop"] = "one"
          context.response.headers["Keep-Alive"] = "timeout=5"
        end
        calls.should eq 1
        bytes.should eq "HTTP/1.0 200 OK\r\nConnection: close, X-Hop\r\nX-Hop: one\r\nContent-Length: 0\r\n\r\n"
      end

      it "reuses HTTP/1.0 after a reset restores the keep-alive option" do
        raw = "GET / HTTP/1.0\r\nConnection: Keep-Alive\r\n\r\n"
        calls = 0_u8
        bytes = serve_request(raw + NEXT_REQUEST) do |context|
          calls += 1_u8
          if calls == 1
            context.response.reset
            context.response.headers["Connection"] = "keep-alive"
          end
        end
        calls.should eq 2
        bytes.should eq "HTTP/1.0 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" \
                        "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      end

      it "closes after an early flush without a length" do
        calls = 0_u8
        raw = "GET / HTTP/1.0\r\nConnection: Keep-Alive\r\n\r\n"
        bytes = serve_request(raw + NEXT_REQUEST) do |context|
          calls += 1_u8
          context.response.print "x"
          context.response.flush
          # Header mutation after a flush cannot change the framing on the wire.
          context.response.headers["Connection"] = "keep-alive"
        end
        calls.should eq 1
        bytes.should eq "HTTP/1.0 200 OK\r\nConnection: close\r\n\r\nx"
      end

      it "allows a framed flush, a buffered response and a bodyless response to persist" do
        raw = "GET / HTTP/1.0\r\nConnection: Keep-Alive\r\n\r\n"
        calls = 0_u8
        bytes = serve_request(raw * 3 + NEXT_REQUEST) do |context|
          calls += 1_u8
          case calls
          when 1
            context.response.content_length = 1
            context.response.print "x"
            context.response.flush
          when 2
            context.response.print "y"
          when 3
            context.response.status = :no_content
          end
        end
        calls.should eq 4
        bytes.should start_with "HTTP/1.0 200 OK\r\nConnection: keep-alive\r\nContent-Length: 1\r\n\r\nx"
        bytes.should contain "\r\n\r\nxHTTP/1.0 200 OK\r\n"
        bytes.should contain "\r\n\r\nyHTTP/1.0 204 No Content\r\n"
        bytes.should end_with "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      end

      it "requires an exact keep-alive token even for a framed response" do
        raw = "GET / HTTP/1.0\r\nConnection: keep-alivex\r\n\r\n"
        serve_request(raw + NEXT_REQUEST) { }.should eq "HTTP/1.0 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      end
    end

    # RFC 9112 §5.1: the value "does not include that leading or trailing whitespace".
    context "RFC 9112 §5.1 Host optional whitespace" do
      { {"x ", "x"}, {"\tx\t", "x"}, {" a:0\t ", "a:0"}, {"\t[::1]:65535 \t", "[::1]:65535"} }.each do |field, expected|
        it "accepts outer SP and HTAB in #{field.inspect}" do
          calls = 0_u8
          observed = ""
          bytes = serve_request("GET / HTTP/1.1\r\nHost:#{field}\r\n\r\n") do |context|
            calls += 1_u8
            observed = context.request.headers["Host"]
          end
          calls.should eq 1
          bytes.should start_with "HTTP/1.1 200 OK\r\n"
          observed.should eq expected
        end
      end

      {false, true}.each do |deadlines|
        it "routes the validated Host and reads the next port independently (deadlines: #{deadlines})" do
          first = "GET /one HTTP/1.0\r\nhOsT: \tshop.test \t\r\nConnection: Keep-Alive\r\n\r\n"
          second = "GET /two HTTP/1.1\r\nHost: [::1]:65535\t \r\nConnection: close\r\n\r\n"
          input = IO::Memory.new(first + second)
          output = IO::Memory.new
          constraint = Amber::Router::Constraints::Host.new("shop.test")
          handler = HTTP::LogHandler.new
          reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
          processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper) : Amber::Server::RequestLoop.new(handler)
          calls = 0_u8
          matched = false
          first_host = nil
          second_host = nil
          second_port = nil
          handler.next = ->(context : HTTP::Server::Context) : Nil do
            calls += 1_u8
            request = context.request
            if calls == 1
              matched = constraint.matches?(request)
              first_host = request.hostname
            else
              second_host = request.hostname
              if port = request.port
                second_port = port.to_u16
              end
            end
          end
          processor.process(input, output)
          calls.should eq 2
          matched.should be_true
          first_host.should eq "shop.test"
          second_host.should eq "::1"
          second_port.should eq 65_535_u16
          reaper.connection_count.should eq 0
          output.to_s.should eq "HTTP/1.0 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" \
                                "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        end
      end

      {false, true}.each do |can_peek|
        it "keeps a split Host separate from the body and next authority (peek: #{can_peek})" do
          prefix = "POST / HTTP/1.1\r\nHost: a:0"
          raw = prefix + "\t \r\nContent-Length: 1\r\n\r\nx" + NEXT_REQUEST
          original = raw.to_slice.dup
          input = FragmentedRequest.new(raw, prefix.bytesize.to_u8, can_peek: can_peek)
          output = IO::Memory.new
          calls = 0_u8
          first_host = ""
          first_port = nil
          payload = ""
          next_host = ""
          processor = Amber::Server::RequestLoop.new do |context|
            calls += 1_u8
            request = context.request
            if calls == 1
              first_host = request.headers["Host"]
              if port = request.port
                first_port = port.to_u16
              end
              payload = request.body.should_not(be_nil).gets_to_end
            else
              next_host = request.headers["Host"]
            end
          end
          processor.process(input, output)
          calls.should eq 2
          raw.to_slice.should eq original
          first_host.should eq "a:0"
          first_port.should eq 0_u16
          payload.should eq "x"
          next_host.should eq "x"
          output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" * 2
        end
      end

      it "counts every raw Host byte at the field limit before trimming" do
        # The field name, colon, space, x and CRLF use nine bytes.
        head = "GET / HTTP/1.1\r\nHost: x" + "\t" * 16_375_u16
        observed = ""
        bytes = serve_request(head + "\r\n\r\n") { |context| observed = context.request.headers["Host"] }
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        observed.bytesize.should eq 1
        observed.should eq "x"
        expect_refusal(head + " \r\n\r\n", "431 Request Header Fields Too Large")
      end

      {" \t ", "x\ty", "x :0", "x:\t0", "x:6 5", "x\v", "x \r\nHost:\tx\t",
       "\x08x", "\vx", "\fx", "\rx", " \t\vx", "\t \fx"}.each do |field|
        it "refuses #{field.inspect} after excluding only outer SP and HTAB" do
          expect_refusal("GET / HTTP/1.1\r\nHost:#{field}\r\n\r\n")
        end
      end

      # The first fragment ends immediately before the value. The fallback
      # reader must make the same decision as a peek of the whole line.
      {false, true}.each do |can_peek|
        {"x", "\tx", "\vx", "\fx", "\rx", ""}.each do |value|
          it "checks split Host padding for #{value.inspect} with peek #{can_peek}" do
            prefix = "GET / HTTP/1.1\r\nhOsT: \t"
            raw = prefix + value + "\r\n\r\n"
            input = FragmentedRequest.new(raw + NEXT_REQUEST, prefix.bytesize.to_u8, can_peek)
            output = IO::Memory.new
            calls = 0_u8
            processor = Amber::Server::RequestLoop.new { calls += 1_u8 }
            processor.process(input, output)
            if value == "x" || value == "\tx"
              calls.should eq 2
              output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" * 2
            else
              calls.should eq 0
              output.to_s.should eq "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\nConnection: close\r\n\r\n400 Bad Request\n"
            end
          end
        end
      end

      it "checks padding again after the body without treating body bytes as fields" do
        payload = "Host:\vx\r\n"
        head = "POST / HTTP/1.1\r\nHost:\tx\r\nContent-Length: #{payload.bytesize}\r\n\r\n"
        next_head = "GET / HTTP/1.1\r\nHost:\vx\r\n\r\n"
        calls = 0_u8
        saw_payload = false
        received = ""
        bytes = serve_request(head + payload + NEXT_REQUEST + next_head + NEXT_REQUEST) do |context|
          calls += 1_u8
          if body = context.request.body
            saw_payload = body.peek == payload.to_slice
            received = body.gets_to_end
          end
        end
        saw_payload.should be_true
        received.should eq payload
        calls.should eq 2
        success = "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        refusal = "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\nConnection: close\r\n\r\n400 Bad Request\n"
        bytes.should eq success * 2 + refusal
      end
    end

    # RFC 9112 §6.3 item 1: a HEAD response "cannot contain a message body".
    context "RFC 9112 §6.3 item 1 HEAD refusals" do
      {"Host: x\r\nContent-Length: -1", "Host: x\r\nContent-Length: abc", "Host: x\r\nContent-Length:", "Bad Header: x", "Host:"}.each do |fields|
        it "ends the 400 at the header boundary for #{fields.inspect}" do
          calls = 0_u8
          raw = "HEAD / HTTP/1.1\r\n#{fields}\r\n\r\n"
          bytes = serve_request(raw + NEXT_REQUEST) { calls += 1_u8 }
          calls.should eq 0
          bytes.should eq "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\nConnection: close\r\n\r\n"
        end
      end

      it "recognizes a split HEAD on a connection without peek" do
        calls = 0_u8
        rest = "AD / HTTP/1.1\r\nHost: x\r\nContent-Length: -1\r\n\r\n"
        input = FragmentedRequest.new("HE" + rest + NEXT_REQUEST, 2_u8, can_peek: false)
        input.peek.should be_nil
        output = IO::Memory.new
        processor = Amber::Server::RequestLoop.new { calls += 1_u8 }
        processor.process(input, output)
        calls.should eq 0
        output.to_s.should eq "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\nConnection: close\r\n\r\n"
      end

      it "keeps the error body for a longer token or a different case" do
        {"HEADX", "head"}.each do |method|
          expect_refusal("#{method} / HTTP/1.1\r\nHost: x\r\nContent-Length: -1\r\n\r\n")
        end
      end
    end

    # RFC 9112 §2.2 requires parsing "as a sequence of octets". RFC 9110
    # §5.4 requires "an appropriate 4xx" for fields over the server's limit.
    context "RFC 9112 §§2.2, 5 and 6.3 fragmented request heads" do
      {1_u8, 2_u8, 3_u8, 4_u8, 5_u8}.each do |width|
        it "accepts 16384 field bytes with an initial peek of #{width} and reuses the connection" do
          raw = "HEAD / HTTP/1.1\r\nHost: x\r\nX: #{"a" * 16370}\r\n\r\n"
          input = FragmentedRequest.new(raw + NEXT_REQUEST, width)
          input.peek.should eq raw.to_slice[0, width]
          output = IO::Memory.new
          calls = 0_u8
          processor = Amber::Server::RequestLoop.new do |context|
            calls += 1_u8
            context.response.print context.request.resource
          end
          processor.process(input, output)
          calls.should eq 2
          output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 1\r\n\r\n" \
                                "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 5\r\n\r\n/next"
        end

        it "refuses 16385 field bytes with an initial peek of #{width} and closes after 431" do
          raw = "HEAD / HTTP/1.1\r\nHost: x\r\nX: #{"a" * 16371}\r\n\r\n"
          input = FragmentedRequest.new(raw + NEXT_REQUEST, width)
          output = IO::Memory.new
          calls = 0_u8
          processor = Amber::Server::RequestLoop.new { calls += 1_u8 }
          processor.process(input, output)
          calls.should eq 0
          output.to_s.should eq "HTTP/1.1 431 Request Header Fields Too Large\r\nContent-Type: text/plain\r\nContent-Length: 36\r\nConnection: close\r\n\r\n"
        end

        it "rejects a missing Host with an initial peek of #{width} and closes after 400" do
          input = FragmentedRequest.new("HEAD / HTTP/1.1\r\n\r\n" + NEXT_REQUEST, width)
          output = IO::Memory.new
          calls = 0_u8
          processor = Amber::Server::RequestLoop.new { calls += 1_u8 }
          processor.process(input, output)
          calls.should eq 0
          output.to_s.should eq "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\nConnection: close\r\n\r\n"
        end
      end
    end

    # RFC 9110 §7.6.1 says the sender "MUST list the corresponding field name".
    # RFC 9112 §9.6 requires the server to "initiate closure" after client close.
    context "RFC 9110 §7.6.1 connection options when Amber forces close" do
      {"GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
       "GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\n"}.each do |raw|
        it "preserves nominations across the first flush for #{raw.inspect}" do
          output = IO::Memory.new
          calls = 0_u8
          buffered = false
          committed = ""
          processor = Amber::Server::RequestLoop.new do |context|
            calls += 1_u8
            response = context.response
            response.headers["Connection"] = "X-Hop,\tKeEp-AlIvE, closex"
            response.headers.add("Connection", "keep-alivex, X-Tail")
            response.headers["Keep-Alive"] = "timeout=5"
            response.headers.add("Keep-Alive", "max=2")
            response.headers["X-Hop"] = "one"
            response.headers["X-Tail"] = "two"
            response.content_length = 1 if context.request.version == "HTTP/1.1"
            response.print "x"
            buffered = output.size.zero?
            response.flush
            committed = output.to_s
            response.headers["Connection"] = "keep-alive"
          end
          processor.process(IO::Memory.new(raw + NEXT_REQUEST), output)
          calls.should eq 1
          buffered.should be_true
          bytes = output.to_s
          bytes.should eq committed
          bytes.should contain "\r\nConnection: close, X-Hop, closex, keep-alivex, X-Tail\r\n"
          bytes.should_not contain "\r\nKeep-Alive:"
          bytes.should contain "\r\nX-Hop: one\r\n"
          bytes.should contain "\r\nX-Tail: two\r\n"
          bytes.should end_with "\r\n\r\nx"
        end
      end

      it "collapses repeated close tokens, empty members and conflicting persistence at buffered close" do
        raw = "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
        calls = 0_u8
        bytes = serve_request(raw + NEXT_REQUEST) do |context|
          calls += 1_u8
          context.response.headers["Connection"] = " , ClOsE, keep-alive,\t,close,"
        end
        calls.should eq 1
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
      end
    end

    # RFC 9112 §9.6: the sender "MUST NOT process any further requests".
    context "RFC 9112 §9.6 handler close at header commit" do
      {"close", "keep-alive,\tClOsE", "CLOSE , keep-alive"}.each do |option|
        it "stops after sending #{option.inspect} despite mutation after flush" do
          calls = 0_u8
          bytes = serve_request(NEXT_REQUEST * 2) do |context|
            calls += 1_u8
            context.response.headers["Connection"] = option
            context.response.content_length = 1
            context.response.print "x"
            context.response.flush
            context.response.headers["Connection"] = "keep-alive"
          end
          calls.should eq 1
          bytes.should contain "\r\nConnection: #{option}\r\n"
          bytes.should end_with "\r\n\r\nx"
        end
      end

      it "persists when close is replaced by a different token before flush" do
        calls = 0_u8
        bytes = serve_request(NEXT_REQUEST * 2) do |context|
          calls += 1_u8
          context.response.headers["Connection"] = "close"
          context.response.headers["Connection"] = "closex"
          context.response.flush
        end
        calls.should eq 2
        bytes.should contain "\r\nConnection: closex\r\n"
      end
    end
  end

  describe "RFC 9112 §9.6 shutdown at the first header write" do
    {false, true}.each do |deadlines|
      it "sends close when the handler flushes after shutdown (deadlines: #{deadlines})" do
        input = IO::Memory.new(NEXT_REQUEST * 2)
        output = IO::Memory.new
        reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
        handler = HTTP::LogHandler.new
        processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper) : Amber::Server::RequestLoop.new(handler)
        calls = 0_u8
        buffered = false
        registered_at_flush = false
        queued_at_flush = false
        committed = ""
        handler.next = ->(context : HTTP::Server::Context) : Nil do
          calls += 1_u8
          response = context.response
          response.headers["Connection"] = "X-Hop, Keep-Alive"
          response.headers.add("Connection", "X-Tail")
          response.headers["Keep-Alive"] = "timeout=5"
          response.headers["X-Hop"] = "one"
          response.headers["X-Tail"] = "two"
          response.content_length = 1
          response.print "x"
          processor.close
          buffered = output.size.zero?
          response.flush
          committed = output.to_s
          registered_at_flush = reaper.connection_count == 1
          queued_at_flush = input.pos == NEXT_REQUEST.bytesize
        end
        reaper.connection_count.should eq 0
        input.pos.should eq 0
        processor.process(input, output)
        buffered.should be_true
        registered_at_flush.should eq deadlines
        queued_at_flush.should be_true
        calls.should eq 1
        committed.should eq "HTTP/1.1 200 OK\r\nConnection: close, X-Hop, X-Tail\r\n" \
                            "X-Hop: one\r\nX-Tail: two\r\nContent-Length: 1\r\n\r\nx"
        output.to_s.should eq committed
        input.pos.should eq NEXT_REQUEST.bytesize
        reaper.connection_count.should eq 0
      end

      it "leaves the first request unread when shutdown precedes processing (deadlines: #{deadlines})" do
        input = IO::Memory.new(NEXT_REQUEST)
        output = IO::Memory.new
        reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
        handler = HTTP::LogHandler.new
        processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper) : Amber::Server::RequestLoop.new(handler)
        calls = 0_u8
        handler.next = ->(_context : HTTP::Server::Context) : Nil { calls += 1_u8 }
        processor.close
        processor.process(input, output)
        calls.should eq 0
        input.pos.should eq 0
        output.to_s.should eq ""
        reaper.connection_count.should eq 0
      end
    end
  end

  describe Amber::Server::RequestProcessorWithDeadlines do
    # RFC 9110 §7.6.1 applies to the final response as well as persistent ones.
    {false, true}.each do |flushed|
      it "keeps field nominations when shutdown follows a buffered write (flushed: #{flushed})" do
        input = IO::Memory.new(NEXT_REQUEST * 2)
        output = IO::Memory.new
        reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
        handler = HTTP::LogHandler.new
        processor = Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper)
        calls = 0_u8
        buffered = false
        registered_at_shutdown = false
        next_request_unread = false
        at_shutdown = ""
        handler.next = ->(context : HTTP::Server::Context) : Nil do
          calls += 1_u8
          response = context.response
          response.headers["Connection"] = "X-Hop, KeEp-AlIvE"
          response.headers.add("Connection", "X-Tail")
          response.headers["Keep-Alive"] = "timeout=5"
          response.headers["X-Hop"] = "one"
          response.headers["X-Tail"] = "two"
          response.content_length = 1
          response.print "x"
          buffered = output.size.zero?
          response.flush if flushed
          at_shutdown = output.to_s
          processor.close
          registered_at_shutdown = reaper.connection_count == 1
          next_request_unread = input.pos == NEXT_REQUEST.bytesize
        end

        processor.closing?.should be_false
        reaper.connection_count.should eq 0
        input.pos.should eq 0
        processor.process(input, output)
        buffered.should be_true
        registered_at_shutdown.should be_true
        next_request_unread.should be_true
        processor.closing?.should be_true
        calls.should eq 1
        input.pos.should eq NEXT_REQUEST.bytesize
        reaper.connection_count.should eq 0
        tail = "X-Hop: one\r\nX-Tail: two\r\nContent-Length: 1\r\n\r\nx"
        if flushed
          at_shutdown.should eq "HTTP/1.1 200 OK\r\nConnection: X-Hop, KeEp-AlIvE\r\nConnection: X-Tail\r\nKeep-Alive: timeout=5\r\n" + tail
          output.to_s.should eq at_shutdown
        else
          at_shutdown.should eq ""
          output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: close, X-Hop, X-Tail\r\n" + tail
        end
      end
    end

    {false, true}.each do |shutdown|
      it "serves the queued request only while running (shutdown after flush: #{shutdown})" do
        input = IO::Memory.new(NEXT_REQUEST * 2)
        output = IO::Memory.new
        reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
        handler = HTTP::LogHandler.new
        processor = Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper)
        calls = 0_u8
        committed = ""
        registered_at_flush = false
        handler.next = ->(context : HTTP::Server::Context) do
          calls += 1_u8
          context.response.content_length = 1
          context.response.print "x"
          context.response.flush
          if calls == 1
            committed = output.to_s
            registered_at_flush = reaper.connection_count == 1
            processor.close if shutdown
          end
        end

        processor.closing?.should be_false
        reaper.connection_count.should eq 0
        processor.process(input, output)
        registered_at_flush.should be_true
        committed.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 1\r\n\r\nx"
        processor.closing?.should eq shutdown
        calls.should eq(shutdown ? 1 : 2)
        input.pos.should eq NEXT_REQUEST.bytesize * calls
        output.to_s.should eq committed * calls
        reaper.connection_count.should eq 0
      end
    end
  end

  describe Amber::Server::RequestLoop do
    # RFC 9112 §3.2.4 reserves the entire asterisk target for server-wide OPTIONS.
    context "at the boundary: the wire method is OPTIONS" do
      it "dispatches a server-wide OPTIONS request once with the original asterisk" do
        calls = 0_u8
        bytes = serve_request("OPTIONS * HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n" + NEXT_REQUEST) do |context|
          calls.should eq 0_u8
          context.request.request_line_method.should eq "OPTIONS"
          context.request.resource.should eq "*"
          calls += 1_u8
        end
        calls.should eq 1_u8
        bytes.should eq "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      end

      it "retains the asterisk inside an ordinary origin path" do
        calls = 0_u8
        serve_request("GET /* HTTP/1.1\r\nHost: x\r\n\r\n") do |context|
          context.request.resource.should eq "/*"
          calls += 1_u8
        end
        calls.should eq 1_u8
      end
    end

    context "just past the boundary: the asterisk lacks the exact OPTIONS method" do
      {"GET", "POST", "options", "OPTIONSX", "CONNECT"}.each do |wire_method|
        it "refuses a server-wide asterisk for #{wire_method} before dispatch" do
          calls = 0_u8
          bytes = serve_request("#{wire_method} * HTTP/1.1\r\nHost: x\r\n\r\n" + NEXT_REQUEST) { calls += 1_u8 }
          calls.should eq 0_u8
          bytes.bytesize.should eq 109_u8
          bytes.should eq "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\nConnection: close\r\n\r\n400 Bad Request\n"
        end
      end

      it "refuses a HEAD asterisk with the same length and an empty response body" do
        calls = 0_u8
        bytes = serve_request("HEAD * HTTP/1.1\r\nHost: x\r\n\r\n" + NEXT_REQUEST) { calls += 1_u8 }
        calls.should eq 0_u8
        bytes.bytesize.should eq 93_u8
        bytes.should eq "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\nConnection: close\r\n\r\n"
      end

      it "refuses an asterisk without a method" do
        expect_refusal(" * HTTP/1.1\r\nHost: x\r\n\r\n")
      end

      it "refuses OPTIONS without a target" do
        expect_refusal("OPTIONS  HTTP/1.1\r\nHost: x\r\n\r\n")
      end
    end

    # RFC 9112 §6.3 item 1 and §9.3. HEAD commits on a buffered flush. An empty 304 commits on close.
    context "at the boundary: HTTP/1.0 keep-alive without an explicit length" do
      { {"HEAD", "200 OK"}, {"GET", "304 Not Modified"} }.each do |method, status|
        it "keeps the connection after committing a bodyless #{method} #{status}" do
          first = "#{method} /first HTTP/1.0\r\nConnection: keep-alive\r\n\r\n"
          headers = "HTTP/1.0 #{status}\r\nConnection: keep-alive\r\n\r\n"
          input = IO::Memory.new(first + NEXT_REQUEST)
          output = IO::Memory.new
          calls = 0_u8
          before_commit = ""
          after_commit = ""
          before_next = ""
          first_path = ""
          second_path = ""
          had_length = true
          calls_at_commit = 0_u8
          processor = Amber::Server::RequestLoop.new do |context|
            calls += 1_u8
            if calls == 1_u8
              first_path = context.request.resource
              if method == "HEAD"
                context.response.print "representation"
              else
                context.response.status = :not_modified
              end
              had_length = context.response.headers.has_key?("Content-Length")
              before_commit = output.to_s
              if method == "HEAD"
                context.response.flush
              else
                context.response.close
              end
              after_commit = output.to_s
              calls_at_commit = calls
            else
              second_path = context.request.resource
              before_next = output.to_s
            end
          end
          processor.process(input, output)
          first_path.should eq "/first"
          had_length.should be_false
          before_commit.should eq ""
          calls_at_commit.should eq 1_u8
          after_commit.should eq headers
          before_next.should eq headers
          calls.should eq 2_u8
          second_path.should eq "/next"
          output.to_s.should eq headers + "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        end
      end
    end

    context "RFC 9112 §3.2.1 origin-form path and query" do
      {"/%23", "/path?key=%23", "/?"}.each do |target|
        it "preserves the request target #{target} without a fragment" do
          calls = 0_u8
          resource = ""
          bytes = serve_request("GET #{target} HTTP/1.1\r\nHost: x\r\n\r\n") do |context|
            calls += 1_u8
            resource = context.request.resource
          end
          calls.should eq 1_u8
          resource.should eq target
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        end
      end

      {"/#", "/path#part", "/path?key=#part", "/?#"}.each do |target|
        it "refuses the fragment in #{target} before dispatch" do
          expect_refusal("GET #{target} HTTP/1.1\r\nHost: x\r\n\r\n")
        end
      end
    end

    context "RFC 9112 §6.3 bodyless status at header commitment" do
      {HTTP::Status::NOT_MODIFIED, HTTP::Status::NO_CONTENT}.each do |status|
        {"", "x"}.each do |body|
          {true, false}.each do |flush_first|
            it "ends #{status} at its headers with body #{body.inspect} and flush #{flush_first}" do
              input = IO::Memory.new("GET /first HTTP/1.0\r\nConnection: keep-alive\r\n\r\n" + NEXT_REQUEST)
              output = IO::Memory.new
              calls = 0_u8
              before_commit = ""
              after_flush = ""
              after_close = ""
              before_next = ""
              second_path = ""
              calls_at_close = 0_u8
              processor = Amber::Server::RequestLoop.new do |context|
                calls += 1_u8
                if calls == 1_u8
                  context.response.status = status
                  context.response.print body
                  before_commit = output.to_s
                  context.response.flush if flush_first
                  after_flush = output.to_s
                  context.response.close
                  after_close = output.to_s
                  calls_at_close = calls
                else
                  before_next = output.to_s
                  second_path = context.request.resource
                end
              end
              processor.process(input, output)
              line = status.not_modified? ? "304 Not Modified" : "204 No Content"
              headers = "HTTP/1.0 #{line}\r\nConnection: keep-alive\r\n\r\n"
              before_commit.should eq ""
              after_flush.should eq(flush_first && body == "x" ? headers : "")
              after_close.should eq headers
              calls_at_close.should eq 1_u8
              before_next.should eq headers
              calls.should eq 2_u8
              second_path.should eq "/next"
              output.to_s.should eq headers + "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
            end
          end
        end
      end
    end

    context "RFC 9112 §6.3 bodyless status before HTTP/1.1 chunk framing" do
      { {HTTP::Status::CONTINUE, "100 Continue"}, {HTTP::Status::NO_CONTENT, "204 No Content"}, {HTTP::Status::NOT_MODIFIED, "304 Not Modified"} }.each do |status, line|
        {"", "Content-Length", "Transfer-Encoding"}.each do |field|
          {"", "x"}.each do |body|
            {true, false}.each do |flush_first|
              it "writes only the HTTP/1.1 headers for #{line} with #{field} and body #{body.inspect} and flush #{flush_first}" do
                output = IO::Memory.new
                source = Amber::Server::RequestSlotSource.new(nil, 4096)
                response = Amber::Server::SlotResponse.new(output, source)
                response.status = status
                value = field == "Content-Length" ? "1" : "chunked"
                response.headers[field] = value unless field.empty?
                response.print body
                response.headers_written?.should be_false
                output.to_s.should eq ""
                metadata = status.not_modified? && !field.empty? ? "#{field}: #{value}\r\n" : ""
                headers = "HTTP/1.1 #{line}\r\n#{metadata}\r\n"
                response.flush if flush_first
                committed = flush_first && body == "x"
                response.headers_written?.should eq committed
                output.to_s.should eq(committed ? headers : "")
                response.close
                response.headers_written?.should be_true
                output.to_s.should eq headers
              end
            end
          end
        end
      end
    end

    context "RFC 9112 §6.3 CONNECT ownership" do
      {true, false}.each do |direct|
        it "hands off a successful CONNECT exactly once with direct upgrade #{direct}" do
          calls = 0_u8
          handoffs = 0_u8
          received = ""
          first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\n"
          handler = ->(io : IO) do
            handoffs += 1_u8
            received = io.gets_to_end
            nil
          end
          bytes = serve_request(first + NEXT_REQUEST) do |context|
            calls += 1_u8
            context.response.headers["Content-Length"] = "1"
            context.response.headers["Transfer-Encoding"] = "chunked"
            if direct
              context.response.upgrade(&handler)
            else
              context.response.upgrade_handler = handler
            end
            context.response.print "x"
            context.response.flush
          end
          calls.should eq 1_u8
          handoffs.should eq 1_u8
          received.should eq NEXT_REQUEST
          bytes.should eq "HTTP/1.1 200 OK\r\n\r\n"
        end
      end

      {true, false}.each do |flush_first|
        it "closes a CONNECT without a handoff on explicit flush #{flush_first}" do
          calls = 0_u8
          first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\n"
          bytes = serve_request(first + NEXT_REQUEST) do |context|
            calls += 1_u8
            context.response.print "x"
            context.response.flush if flush_first
          end
          calls.should eq 1_u8
          bytes.should eq "HTTP/1.1 501 Not Implemented\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        end
      end

      it "keeps a declined CONNECT in HTTP with an ordinary framed response" do
        first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\n"
        calls = 0_u8
        bytes = serve_request(first + NEXT_REQUEST) do |context|
          calls += 1_u8
          if calls == 1_u8
            context.response.status = :forbidden
            context.response.print "x"
          end
        end
        calls.should eq 2_u8
        bytes.should eq "HTTP/1.1 403 Forbidden\r\nConnection: keep-alive\r\nContent-Length: 1\r\n\r\nxHTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      end

      {true, false}.each do |direct|
        it "refuses to replace a committed CONNECT owner by direct upgrade #{direct}" do
          received = ""
          error_message = ""
          reset_error = ""
          replacements = 0_u8
          first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\n"
          bytes = serve_request(first + NEXT_REQUEST) do |context|
            context.response.upgrade do |io|
              received = io.gets_to_end
            end
            begin
              context.response.reset
            rescue error : IO::Error
              reset_error = error.message || ""
            end
            replacement = ->(_io : IO) do
              replacements += 1_u8
              nil
            end
            begin
              if direct
                context.response.upgrade(&replacement)
              else
                context.response.upgrade_handler = replacement
              end
            rescue error : IO::Error
              error_message = error.message || ""
            end
          end
          reset_error.should eq "CONNECT headers already sent"
          error_message.should eq "CONNECT headers already sent"
          replacements.should eq 0_u8
          received.should eq NEXT_REQUEST
          bytes.should eq "HTTP/1.1 200 OK\r\n\r\n"
        end
      end

      {true, false}.each do |direct|
        it "keeps HTTP ownership after a refused CONNECT with direct upgrade #{direct}" do
          calls = 0_u8
          handoffs = 0_u8
          first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\n"
          bytes = serve_request(first + NEXT_REQUEST) do |context|
            calls += 1_u8
            if calls == 1_u8
              context.response.status = :forbidden
              handler = ->(_io : IO) do
                handoffs += 1_u8
                nil
              end
              if direct
                context.response.upgrade(&handler)
              else
                context.response.upgrade_handler = handler
              end
            end
          end
          handoffs.should eq 0_u8
          calls.should eq 2_u8
          bytes.should eq "HTTP/1.1 403 Forbidden\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\nHTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        end
      end

      {true, false}.each do |direct|
        {true, false}.each do |flush_first|
          it "hands off the deadline on CONNECT with direct upgrade #{direct} and flush #{flush_first}" do
            first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\n"
            input = IO::Memory.new(first + NEXT_REQUEST)
            output = IO::Memory.new
            reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
            handler = HTTP::LogHandler.new
            processor = Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper)
            handoffs = 0_u8
            calls = 0_u8
            registered = false
            received = ""
            state = Amber::Server::ConnectionDeadline::State::ReadingHead
            owner = ->(io : IO) do
              handoffs += 1_u8
              if io.is_a?(Amber::Server::ConnectionWithDeadlines)
                state = io.deadline.state
              end
              received = io.gets_to_end
              nil
            end
            handler.next = ->(context : HTTP::Server::Context) : Nil do
              calls += 1_u8
              registered = reaper.connection_count == 1
              if direct
                context.response.upgrade(&owner)
              else
                context.response.upgrade_handler = owner
              end
              if flush_first
                context.response.print "x"
                context.response.flush
              end
            end
            reaper.connection_count.should eq 0
            processor.process(input, output)
            registered.should be_true
            calls.should eq 1_u8
            handoffs.should eq 1_u8
            state.should eq Amber::Server::ConnectionDeadline::State::HandedOff
            received.should eq NEXT_REQUEST
            output.to_s.should eq "HTTP/1.1 200 OK\r\n\r\n"
            reaper.connection_count.should eq 0
          end
        end
      end

      {true, false}.each do |direct|
        it "arms the idle deadline after a buffered CONNECT refusal with direct upgrade #{direct}" do
          first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\n"
          output = IO::Memory.new
          pair = IO::Stapled.new(IO::Memory.new(first), output)
          reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.second))
          deadline = reaper.register(pair, pair)
          handler = HTTP::LogHandler.new
          processor = Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper)
          handed_off = false
          was_handling = false
          owner = ->(_io : IO) do
            handed_off = true
            nil
          end
          handler.next = ->(context : HTTP::Server::Context) : Nil do
            was_handling = deadline.state == Amber::Server::ConnectionDeadline::State::HandlingRequest
            context.response.status = :forbidden
            if direct
              context.response.upgrade(&owner)
            else
              context.response.upgrade_handler = owner
            end
            context.response.print "x"
          end
          begin
            deadline.state.should eq Amber::Server::ConnectionDeadline::State::ReadingHead
            deadline.expired?.should be_false
            processor.process(pair)
            was_handling.should be_true
            handed_off.should be_false
            output.to_s.should eq "HTTP/1.1 403 Forbidden\r\nConnection: keep-alive\r\nContent-Length: 1\r\n\r\nx"
            deadline.state.should eq Amber::Server::ConnectionDeadline::State::AwaitingNextRequest
            deadline.expired?.should be_false
            reaper.close_connections_past_deadline(Time.instant + 2.seconds)
            deadline.expired?.should be_true
          ensure
            reaper.unregister(pair)
          end
          reaper.connection_count.should eq 0
        end

        {HTTP::Status.new(199), HTTP::Status::OK, HTTP::Status.new(299), HTTP::Status::MULTIPLE_CHOICES}.each do |status|
          it "selects the CONNECT owner at status #{status.code} with direct upgrade #{direct}" do
            first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\n"
            handoffs = 0_u8
            calls = 0_u8
            owner = ->(_io : IO) do
              handoffs += 1_u8
              nil
            end
            raw = status == HTTP::Status.new(199) ? first + NEXT_REQUEST : first
            bytes = serve_request(raw) do |context|
              calls += 1_u8
              context.response.status = status
              context.response.status_message = "Edge"
              if direct
                context.response.upgrade(&owner)
              else
                context.response.upgrade_handler = owner
              end
            end
            calls.should eq 1_u8
            if status == HTTP::Status::OK || status == HTTP::Status.new(299)
              handoffs.should eq 1_u8
              bytes.should eq "HTTP/1.1 #{status.code} Edge\r\n\r\n"
            elsif status == HTTP::Status::MULTIPLE_CHOICES
              handoffs.should eq 0_u8
              bytes.should eq "HTTP/1.1 300 Edge\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
            else
              handoffs.should eq 0_u8
              # An interim status in the final slot cannot complete CONNECT.
              bytes.should eq "HTTP/1.1 500 Internal Server Error\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
            end
          end
        end
      end

      {"", "Content-Length: 0\r\n", "Content-Length: 00\r\n"}.each do |field|
        it "preserves the first byte after a content-free CONNECT with #{field.inspect}" do
          first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n#{field}\r\n"
          input = IO::Memory.new(first + "next")
          output = IO::Memory.new
          calls = 0_u8
          handoffs = 0_u8
          received = ""
          processor = Amber::Server::RequestLoop.new do |context|
            calls += 1_u8
            context.response.upgrade do |io|
              handoffs += 1_u8
              input.pos.should eq first.bytesize
              received = io.gets_to_end
            end
          end
          processor.process(input, output)
          calls.should eq 1_u8
          handoffs.should eq 1_u8
          received.should eq "next"
          output.to_s.should eq "HTTP/1.1 200 OK\r\n\r\n"
        end
      end

      {"Content-Length: 1", "Content-Length: 01", "Transfer-Encoding: chunked"}.each do |field|
        it "refuses CONNECT request content before consuming bytes with #{field}" do
          first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n#{field}\r\n\r\n"
          input = IO::Memory.new(first + "next")
          output = IO::Memory.new
          calls = 0_u8
          processor = Amber::Server::RequestLoop.new do |context|
            calls += 1_u8
            context.response.upgrade { |_io| }
          end
          processor.process(input, output)
          calls.should eq 0_u8
          input.pos.should eq first.bytesize
          output.to_s.should eq "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\nConnection: close\r\n\r\n400 Bad Request\n"
        end
      end
    end

    context "RFC 9110 §15.2 final status" do
      it "preserves 199 as a header-only block outside the final response slot" do
        output = IO::Memory.new
        source = Amber::Server::RequestSlotSource.new(nil, 4096)
        response = Amber::Server::SlotResponse.new(output, source)
        response.status = HTTP::Status.new(199)
        response.status_message = "Edge"
        response.print "x"
        output.to_s.should eq ""
        response.flush
        output.to_s.should eq "HTTP/1.1 199 Edge\r\n\r\n"
        response.close
        output.to_s.should eq "HTTP/1.1 199 Edge\r\n\r\n"
      end

      it "keeps a refused interim response final across reset and a late upgrade" do
        reset_error = ""
        upgrade_error = ""
        handoffs = 0_u8
        first = "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
        bytes = serve_request(first + NEXT_REQUEST) do |context|
          context.response.status = :early_hints
          context.response.print "x"
          context.response.flush
          begin
            context.response.reset
          rescue error : IO::Error
            reset_error = error.message || ""
          end
          begin
            context.response.upgrade { |_io| handoffs += 1_u8 }
          rescue error : IO::Error
            upgrade_error = error.message || ""
          end
        end
        reset_error.should eq "Headers already sent"
        upgrade_error.should eq "Headers already sent"
        handoffs.should eq 0_u8
        bytes.should eq "HTTP/1.1 500 Internal Server Error\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
      end

      {HTTP::Status::CONTINUE, HTTP::Status::SWITCHING_PROTOCOLS, HTTP::Status::EARLY_HINTS, HTTP::Status.new(199)}.each do |status|
        {true, false}.each do |flush_first|
          it "ends a lone #{status.code} with a final error on flush #{flush_first}" do
            calls = 0_u8
            first = "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
            bytes = serve_request(first + NEXT_REQUEST) do |context|
              calls += 1_u8
              context.response.status = status
              context.response.print "x"
              if flush_first
                context.response.flush
                context.response.print "y"
              end
            end
            calls.should eq 1_u8
            bytes.should eq "HTTP/1.1 500 Internal Server Error\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
          end
        end
      end

      {true, false}.each do |direct|
        it "refuses an interim handoff before a final response with direct upgrade #{direct}" do
          calls = 0_u8
          handoffs = 0_u8
          owner = ->(_io : IO) do
            handoffs += 1_u8
            nil
          end
          first = "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
          bytes = serve_request(first + NEXT_REQUEST) do |context|
            calls += 1_u8
            context.response.status = :early_hints
            if direct
              context.response.upgrade(&owner)
            else
              context.response.upgrade_handler = owner
            end
          end
          calls.should eq 1_u8
          handoffs.should eq 0_u8
          bytes.should eq "HTTP/1.1 500 Internal Server Error\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        end

        it "keeps a 101 with an owner on direct upgrade #{direct}" do
          handoffs = 0_u8
          received = ""
          owner = ->(io : IO) do
            handoffs += 1_u8
            received = io.gets_to_end
            nil
          end
          first = "GET / HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n"
          bytes = serve_request(first + "next") do |context|
            context.response.status = :switching_protocols
            context.response.headers["Connection"] = "Upgrade"
            context.response.headers["Upgrade"] = "sample"
            if direct
              context.response.upgrade(&owner)
            else
              context.response.upgrade_handler = owner
            end
          end
          handoffs.should eq 1_u8
          received.should eq "next"
          bytes.should eq "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n"
        end

        {"", "Content-Length: 0\r\n", "Content-Length: 00\r\n"}.each do |field|
          it "hands off without a late Continue for #{field.inspect} on direct upgrade #{direct}" do
            first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\nExpect: 100-continue\r\n#{field}\r\n"
            input = IO::Memory.new(first + "next")
            output = IO::Memory.new
            wire_at_handoff = ""
            received = ""
            handoffs = 0_u8
            owner = ->(io : IO) do
              handoffs += 1_u8
              wire_at_handoff = output.to_s
              input.pos.should eq first.bytesize
              received = io.gets_to_end
              nil
            end
            processor = Amber::Server::RequestLoop.new do |context|
              if direct
                context.response.upgrade(&owner)
              else
                context.response.upgrade_handler = owner
              end
            end
            processor.process(input, output)
            handoffs.should eq 1_u8
            wire_at_handoff.should eq "HTTP/1.1 200 OK\r\n\r\n"
            output.to_s.should eq wire_at_handoff
            received.should eq "next"
          end
        end
      end

      {true, false}.each do |direct|
        {true, false}.each do |deadlines|
          it "keeps a closed zero-length CONNECT body at EOF with direct upgrade #{direct} and deadlines #{deadlines}" do
            first = "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\nContent-Length: 0\r\n\r\n"
            input = IO::Memory.new(first + "next")
            output = IO::Memory.new
            handler = HTTP::LogHandler.new
            reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
            processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper) : Amber::Server::RequestLoop.new(handler)
            body_closed = false
            handoffs = 0_u8
            was_handed_off = false
            received = ""
            wire_at_handoff = ""
            owner = ->(io : IO) do
              handoffs += 1_u8
              if io.is_a?(Amber::Server::ConnectionWithDeadlines)
                was_handed_off = io.deadline.state == Amber::Server::ConnectionDeadline::State::HandedOff
              end
              input.pos.should eq first.bytesize
              wire_at_handoff = output.to_s
              received = io.gets_to_end
              nil
            end
            handler.next = ->(context : HTTP::Server::Context) : Nil do
              if body = context.request.body
                body.close
                body_closed = body.closed?
              end
              if direct
                context.response.upgrade(&owner)
              else
                context.response.upgrade_handler = owner
              end
            end
            reaper.connection_count.should eq 0
            processor.process(input, output)
            body_closed.should be_true
            handoffs.should eq 1_u8
            was_handed_off.should eq deadlines
            received.should eq "next"
            wire_at_handoff.should eq "HTTP/1.1 200 OK\r\n\r\n"
            output.to_s.should eq wire_at_handoff
            reaper.connection_count.should eq 0
          end
        end
      end

      { {"chunked", "400 Bad Request"}, {"gzip", "400 Bad Request"}, {"gzip, chunked", "501 Not Implemented"} }.each do |coding, status|
        it "distinguishes CONNECT framing from an unsupported #{coding} coding" do
          expect_refusal("CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\nTransfer-Encoding: #{coding}\r\n\r\n", status)
        end
      end

      {true, false}.each do |direct|
        it "freezes the 101 owner at header commitment on direct upgrade #{direct}" do
          handoffs = 0_u8
          replacements = 0_u8
          received = ""
          reset_error = ""
          direct_error = ""
          setter_error = ""
          owner = ->(io : IO) do
            handoffs += 1_u8
            received = io.gets_to_end
            nil
          end
          replacement = ->(_io : IO) do
            replacements += 1_u8
            nil
          end
          first = "GET / HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n"
          bytes = serve_request(first + "next") do |context|
            response = context.response
            response.status = :switching_protocols
            response.headers["Connection"] = "Upgrade"
            response.headers["Upgrade"] = "sample"
            if direct
              response.upgrade(&owner)
            else
              response.upgrade_handler = owner
              response.print "x"
              response.flush
            end
            begin
              response.reset
            rescue error : IO::Error
              reset_error = error.message || ""
            end
            begin
              response.upgrade(&replacement)
            rescue error : IO::Error
              direct_error = error.message || ""
            end
            begin
              response.upgrade_handler = replacement
            rescue error : IO::Error
              setter_error = error.message || ""
            end
          end
          reset_error.should eq "Headers already sent"
          direct_error.should eq "Headers already sent"
          setter_error.should eq "Headers already sent"
          replacements.should eq 0_u8
          handoffs.should eq 1_u8
          bytes.should eq "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n"
          received.should eq "next"
        end
      end
    end

    context "RFC 9110 §7.8 Continue before switching protocols" do
      {true, false}.each do |direct|
        {true, false}.each do |chunked|
          {true, false}.each do |complete|
            {"100-continue", "100-Continue ", "\t100-continue \t"}.each do |expectation|
              it "orders Continue before switch with #{expectation.inspect}, direct upgrade #{direct}, chunked #{chunked}, complete #{complete}" do
                framing = chunked ? "Transfer-Encoding: chunked" : "Content-Length: 2"
                first = "POST / HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: sample\r\nExpect: #{expectation}\r\n#{framing}\r\n\r\n"
                body = if chunked
                         complete ? "2\r\nxy\r\n0\r\n\r\n" : "2\r\nx"
                       else
                         complete ? "xy" : "x"
                       end
                input = IO::Memory.new(first + body + (complete ? "next" : ""))
                output = ContinueOutput.new
                flushed = ""
                flushes = 0_u8
                handoffs = 0_u8
                calls = 0_u8
                received = ""
                at_handoff = ""
                owner = ->(io : IO) do
                  handoffs += 1_u8
                  input.pos.should eq first.bytesize + body.bytesize
                  at_handoff = output.to_s
                  received = io.gets_to_end
                  nil
                end
                processor = Amber::Server::RequestLoop.new do |context|
                  calls += 1_u8
                  flushed = output.first_flush
                  flushes = output.flushes
                  context.response.status = :switching_protocols
                  context.response.headers["Connection"] = "Upgrade"
                  context.response.headers["Upgrade"] = "sample"
                  if direct
                    context.response.upgrade(&owner)
                  else
                    context.response.upgrade_handler = owner
                  end
                end
                output.to_s.should eq ""
                processor.process(input, output)
                calls.should eq 1_u8
                flushed.should eq "HTTP/1.1 100 Continue\r\n\r\n"
                flushes.should eq 1_u8
                headers = "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n"
                output.to_s.should eq headers
                input.pos.should eq first.bytesize + body.bytesize + (complete ? 4 : 0)
                handoffs.should eq(complete ? 1_u8 : 0_u8)
                received.should eq(complete ? "next" : "")
                at_handoff.should eq(complete ? headers : "")
              end
            end
          end
        end

        {true, false}.each do |connect|
          it "preserves the owner error through explicit close with direct upgrade #{direct} and CONNECT #{connect}" do
            first = if connect
                      "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\n"
                    else
                      "GET / HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n"
                    end
            handoffs = 0_u8
            replacements = 0_u8
            received = ""
            reset_error = ""
            direct_error = ""
            setter_error = ""
            closed = false
            owner = ->(io : IO) do
              handoffs += 1_u8
              received = io.gets_to_end
              nil
            end
            replacement = ->(_io : IO) do
              replacements += 1_u8
              nil
            end
            bytes = serve_request(first + "next") do |context|
              response = context.response
              unless connect
                response.status = :switching_protocols
                response.headers["Connection"] = "Upgrade"
                response.headers["Upgrade"] = "sample"
              end
              if direct
                response.upgrade(&owner)
              else
                response.upgrade_handler = owner
              end
              response.close
              closed = response.closed?
              begin
                response.reset
              rescue error : IO::Error
                reset_error = error.message || ""
              end
              begin
                response.upgrade(&replacement)
              rescue error : IO::Error
                direct_error = error.message || ""
              end
              begin
                response.upgrade_handler = replacement
              rescue error : IO::Error
                setter_error = error.message || ""
              end
            end
            closed.should be_true
            refusal = connect ? "CONNECT headers already sent" : "Headers already sent"
            reset_error.should eq refusal
            direct_error.should eq refusal
            setter_error.should eq refusal
            handoffs.should eq 1_u8
            replacements.should eq 0_u8
            received.should eq "next"
            bytes.should eq(connect ? "HTTP/1.1 200 OK\r\n\r\n" : "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n")
          end
        end
      end
    end

    context "RFC 9110 §7.8 dispatch timing" do
      { {true, true, true, true}, {false, true, false, true}, {true, false, false, false} }.each do |upgrade, expect, early, sends_continue|
        {true, false}.each do |deadlines|
          it "observes first flush on HTTP/1.1 with Upgrade #{upgrade}, Expect #{expect} and deadlines #{deadlines}" do
            upgrade_fields = upgrade ? "Connection: Upgrade\r\nUpgrade: sample\r\n" : "Connection: close\r\n"
            expectation = expect ? "Expect: 100-Continue\r\n" : ""
            first = "POST / HTTP/1.1\r\nHost: x\r\n#{upgrade_fields}#{expectation}Content-Length: 1\r\n\r\nx"
            input = IO::Memory.new(first)
            output = ContinueOutput.new
            handler = HTTP::LogHandler.new
            reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
            processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper) : Amber::Server::RequestLoop.new(handler)
            calls = 0_u8
            at_dispatch = ""
            flushed_by_dispatch = ""
            flush_count = 0_u8
            after_read = ""
            received = ""
            handler.next = ->(context : HTTP::Server::Context) : Nil do
              calls += 1_u8
              at_dispatch = output.to_s
              flushed_by_dispatch = output.first_flush
              flush_count = output.flushes
              if body = context.request.body
                received = body.gets_to_end
              end
              after_read = output.to_s
              context.response.status = :forbidden
            end
            output.to_s.should eq ""
            processor.process(input, output)
            interim = "HTTP/1.1 100 Continue\r\n\r\n"
            prefix = sends_continue ? interim : ""
            calls.should eq 1_u8
            at_dispatch.should eq(early ? interim : "")
            flushed_by_dispatch.should eq at_dispatch
            flush_count.should eq(early ? 1_u8 : 0_u8)
            received.should eq "x"
            after_read.should eq prefix
            output.to_s.should eq prefix + "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            reaper.connection_count.should eq 0
          end
        end
      end
    end

    context "RFC 9112 §6.2 exclusive framing metadata" do
      {"HEAD", "GET"}.each do |method|
        {"HTTP/1.0", "HTTP/1.1"}.each do |version|
          {true, false}.each do |length_first|
            {true, false}.each do |flush_first|
              it "chooses one framing field for #{method} on #{version} with length first #{length_first} and flush #{flush_first}" do
                first = "#{method} /first #{version}\r\nHost: x\r\nConnection: keep-alive\r\n\r\n"
                input = IO::Memory.new(first + NEXT_REQUEST)
                output = IO::Memory.new
                calls = 0_u8
                before_commit = ""
                after_commit = ""
                at_next = ""
                next_path = ""
                processor = Amber::Server::RequestLoop.new do |context|
                  calls += 1_u8
                  response = context.response
                  if calls == 1_u8
                    response.status = :not_modified if method == "GET"
                    response.headers["Content-Length"] = "1" if length_first
                    response.headers["Transfer-Encoding"] = "chunked"
                    response.headers["Content-Length"] = "1" unless length_first
                    response.print "x"
                    before_commit = output.to_s
                    if flush_first
                      response.flush
                    else
                      response.close
                    end
                    after_commit = output.to_s
                  else
                    next_path = context.request.resource
                    at_next = output.to_s
                  end
                end
                processor.process(input, output)
                status = method == "GET" ? "304 Not Modified" : "200 OK"
                metadata = version == "HTTP/1.1" ? "Transfer-Encoding: chunked" : "Content-Length: 1"
                expected = "#{version} #{status}\r\nConnection: keep-alive\r\n#{metadata}\r\n\r\n"
                before_commit.should eq ""
                after_commit.should eq expected
                at_next.should eq expected
                calls.should eq 2_u8
                next_path.should eq "/next"
                output.to_s.should eq expected + "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
              end
            end
          end
        end
      end
    end

    context "RFC 9112 §6.1 response transfer coding" do
      {true, false}.each do |flush_first|
        {true, false}.each do |explicit_length|
          it "removes chunked from an HTTP/1.0 GET before encoding with flush #{flush_first} and length #{explicit_length}" do
            first = "GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\n"
            calls = 0_u8
            next_path = ""
            bytes = serve_request(first + NEXT_REQUEST) do |context|
              calls += 1_u8
              if calls == 1_u8
                response = context.response
                response.headers["Transfer-Encoding"] = "chunked"
                response.headers["Content-Length"] = "2" if explicit_length
                response.print "xy"
                response.flush if flush_first
              else
                next_path = context.request.resource
              end
            end
            if flush_first && !explicit_length
              calls.should eq 1_u8
              next_path.should eq ""
              bytes.should eq "HTTP/1.0 200 OK\r\nConnection: close\r\n\r\nxy"
            else
              calls.should eq 2_u8
              next_path.should eq "/next"
              bytes.should eq "HTTP/1.0 200 OK\r\nConnection: keep-alive\r\nContent-Length: 2\r\n\r\nxyHTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
            end
          end
        end
      end
    end

    context "RFC 9112 §9.3 ordinary response commitment" do
      {"HTTP/1.0", "HTTP/1.1"}.each do |version|
        it "allows a pending reset and refuses reset after an ordinary #{version} flush" do
          first = "GET / #{version}\r\nHost: x\r\nConnection: keep-alive\r\n\r\n"
          calls = 0_u8
          reset_error = ""
          at_commit = ""
          output = IO::Memory.new
          processor = Amber::Server::RequestLoop.new do |context|
            calls += 1_u8
            if calls == 1_u8
              response = context.response
              response.status = :forbidden
              response.reset
              response.headers["Connection"] = "keep-alive"
              response.content_length = 2 if version == "HTTP/1.1"
              response.print "xy"
              response.flush
              at_commit = output.to_s
              begin
                response.reset
              rescue error : IO::Error
                reset_error = error.message || ""
              end
            end
          end
          output.to_s.should eq ""
          processor.process(IO::Memory.new(first + NEXT_REQUEST), output)
          reset_error.should eq "Headers already sent"
          if version == "HTTP/1.0"
            calls.should eq 1_u8
            at_commit.should eq "HTTP/1.0 200 OK\r\nConnection: close\r\n\r\nxy"
            output.to_s.should eq at_commit
          else
            calls.should eq 2_u8
            at_commit.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 2\r\n\r\nxy"
            output.to_s.should eq at_commit + "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
          end
        end
      end
    end

    context "RFC 9112 §§6.3 and 9.3 committed response framing" do
      it "keeps the last fixed byte raw after a late transfer coding" do
        input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n" + NEXT_REQUEST)
        output = IO::Memory.new
        calls = 0_u8
        first_write = ""
        last_write = ""
        processor = Amber::Server::RequestLoop.new do |context|
          calls += 1_u8
          if calls == 1_u8
            response = context.response
            response.content_length = 2_u8
            response.print "x"
            response.flush
            first_write = output.to_s
            response.headers["Transfer-Encoding"] = "chunked"
            response.print "y"
            response.flush
            last_write = output.to_s
          end
        end
        output.size.should eq 0_u8
        processor.process(input, output)
        first_write.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 2\r\n\r\nx"
        last_write.should eq first_write + "y"
        calls.should eq 2_u8
        output.to_s.should eq last_write + "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        output.size.should eq 126_u8
      end

      it "discards a provisional callback on reset before an ordinary refusal" do
        input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n" + NEXT_REQUEST)
        output = IO::Memory.new
        calls = 0_u8
        handoffs = 0_u8
        processor = Amber::Server::RequestLoop.new do |context|
          calls += 1_u8
          if calls == 1_u8
            response = context.response
            response.upgrade_handler.should be_nil
            response.upgrade_handler = ->(_io : IO) do
              handoffs += 1_u8
              nil
            end
            response.upgrade_handler.should_not be_nil
            response.reset
            response.upgrade_handler.should be_nil
            response.status = :forbidden
            response.headers["Connection"] = "keep-alive"
            response.print "no"
          end
        end
        output.size.should eq 0_u8
        processor.process(input, output)
        handoffs.should eq 0_u8
        calls.should eq 2_u8
        output.to_s.should eq "HTTP/1.1 403 Forbidden\r\nConnection: keep-alive\r\nContent-Length: 2\r\n\r\nnoHTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      end
    end

    context "RFC 9112 §6.3 split decimal refusals" do
      {false, true}.each do |can_peek|
        # A bad byte stops the read at the end of its own line; the other
        # refusals need the whole field section first.
        {
          {"invalid padding", "\v1", "\r\n"},
          {"missing digits", "\t ", ""},
          {"conflicting fields", "1\r\nContent-Length: 2", ""},
        }.each do |reason, value, unread_head|
          it "closes on #{reason} after the length prefix with peek #{can_peek}" do
            prefix = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: "
            following = "z" + NEXT_REQUEST
            input = FragmentedRequest.new(prefix + value + "\r\n\r\n" + following, prefix.bytesize.to_u8, can_peek: can_peek)
            output = IO::Memory.new
            calls = 0_u8
            processor = Amber::Server::RequestLoop.new { calls += 1_u8 }
            output.size.should eq 0_u8
            processor.process(input, output)
            calls.should eq 0_u8
            output.to_s.should eq "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\nConnection: close\r\n\r\n400 Bad Request\n"
            output.size.should eq 109_u8
            input.gets_to_end.should eq unread_head + following
          end
        end
      end
    end

    it "distinguishes a one-byte token from an empty or malformed method" do
      expect_refusal(" / HTTP/1.1\r\nHost: x\r\n\r\n")
      expect_refusal("GE(T / HTTP/1.1\r\nHost: x\r\n\r\n")
      pipeline = Amber::Pipe::Pipeline.new
      bytes = serve_request("! / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n") { |context| pipeline.call(context) }
      bytes.should start_with "HTTP/1.1 501 Not Implemented\r\n"
      bytes.should end_with "\r\n\r\n501 Not Implemented\n"
    end

    it "accepts the last method byte that fits the request line and refuses one more" do
      # The 8,192 bytes before LF include the 12 bytes of " / HTTP/1.1\r".
      token = "x" * 8_180
      suffix = " / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
      expect_refusal(token + "x" + suffix, "414 URI Too Long")
      pipeline = Amber::Pipe::Pipeline.new
      bytes = serve_request(token + suffix) { |context| pipeline.call(context) }
      bytes.should start_with "HTTP/1.1 501 Not Implemented\r\n"
      bytes.should end_with "\r\n\r\n501 Not Implemented\n"
    end

    it "routes the accepted M-SEARCH token through the pipeline to 501" do
      pipeline = Amber::Pipe::Pipeline.new
      pipeline.build :web { }
      calls = 0_u8
      wire_method = ""
      routed_method = ""
      bytes = serve_request("M-SEARCH /!~ HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n") do |context|
        calls += 1_u8
        wire_method = context.request.request_line_method
        routed_method = context.request.method
        pipeline.call(context)
      end
      calls.should eq 1_u8
      wire_method.should eq "M-SEARCH"
      routed_method.should eq "M-SEARCH"
      bytes.should start_with "HTTP/1.1 501 Not Implemented\r\n"
    end
  end

  # Records the bytes visible on the first flush independently of later writes.
  private class ContinueOutput < IO::Memory
    getter first_flush = ""
    getter flushes = 0_u8

    # Captures the first flush, including an empty one.
    def flush : Nil
      @flushes += 1_u8
      @first_flush = to_s if @flushes == 1_u8
      super
    end
  end

  describe Amber::Server::RequestLoop do
    # RFC 9112 §5.1: a field name is a token, and "No whitespace is allowed
    # between the field name and colon" (#1976).
    context "RFC 9112 §5.1 field names" do
      {"X", "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"}.each do |name|
        it "at the boundary: dispatches the token name #{name.inspect} once" do
          calls = 0_u8
          value = nil
          bytes = serve_request("GET / HTTP/1.1\r\nHost: x\r\n#{name}: 1\r\n\r\n") do |context|
            calls += 1_u8
            value = context.request.headers[name]?
          end
          calls.should eq 1
          value.should eq "1"
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        end
      end

      {": 1", "X : 1", "X\t: 1", "X(: 1"}.each do |field|
        it "just past the boundary: refuses #{field.inspect} with exactly 400 and close" do
          expect_refusal("GET / HTTP/1.1\r\nHost: x\r\n#{field}\r\n\r\n")
        end
      end
    end

    # RFC 9112 §5.2: a server "MUST either reject the message by sending a
    # 400 (Bad Request) ... or replace each received obs-fold" (#1977).
    # Amber rejects it.
    context "RFC 9112 §5.2 obs-fold" do
      {"b", "b\tc"}.each do |value|
        it "at the boundary: dispatches the one-line value #{value.inspect} once" do
          calls = 0_u8
          observed = nil
          bytes = serve_request("GET / HTTP/1.1\r\nHost: x\r\nX: #{value}\r\n\r\n") do |context|
            calls += 1_u8
            observed = context.request.headers["X"]?
          end
          calls.should eq 1
          observed.should eq value
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        end
      end

      {" c", "\tc"}.each do |fold|
        it "just past the boundary: refuses a value folded onto a line starting #{fold[0].inspect} with exactly 400, close and the next request unread" do
          expect_refusal("GET / HTTP/1.1\r\nHost: x\r\nX: b\r\n#{fold}\r\n\r\n")
        end
      end
    end

    # RFC 9112 §§6.3 and 7.1 require a single final chunked coding.
    # Earlier unsupported codings still get 501. The request loop closes
    # the connection on either refusal before dispatch.
    context "RFC 9112 §§6.1, 6.3 and 7 request Transfer-Encoding" do
      # The field name is compared in any case too (RFC 9110 §5.1).
      {
        "Transfer-Encoding:chunked", "Transfer-Encoding:Chunked", "Transfer-Encoding:CHUNKED",
        "Transfer-Encoding: \tcHuNkEd\t ", "transfer-encoding: Chunked", "TRANSFER-ENCODING: chunked",
      }.each do |field|
        it "at the boundary: decodes a #{field.inspect} body, dispatches once and keeps the connection" do
          list_of_bodies = [] of String
          list_of_codings = [] of String?
          raw = "POST / HTTP/1.1\r\nHost: x\r\n#{field}\r\n\r\n3\r\nabc\r\n0\r\n\r\n"
          bytes = serve_request(raw + NEXT_REQUEST) do |context|
            list_of_codings << context.request.headers["Transfer-Encoding"]?
            list_of_bodies << (context.request.body.try(&.gets_to_end) || "")
          end
          list_of_bodies.should eq ["abc", ""]
          list_of_codings.should eq ["chunked", nil]
          bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" * 2
        end
      end

      {
        {"gzip", "400 Bad Request"},
        {"identity", "400 Bad Request"},
        {"", "400 Bad Request"},
        {"Chunkedx", "400 Bad Request"},
        {"chunke", "400 Bad Request"},
        {"chunked;x=1", "400 Bad Request"},
        {"Chunked, gzip", "400 Bad Request"},
        {"chunked, gzip", "400 Bad Request"},
        {"chunked\r\nTransfer-Encoding: gzip", "400 Bad Request"},
        {"chunked, chunked", "400 Bad Request"},
        {"CHUNKED\r\nTransfer-Encoding: Chunked", "400 Bad Request"},
        {"gzip, Chunked", "501 Not Implemented"},
        {"gzip, chunked", "501 Not Implemented"},
        {"gzip\r\nTransfer-Encoding: chunked", "501 Not Implemented"},
        {"ext;a=\"x,chunked,y\", chunked", "501 Not Implemented"},
        {"chunked\r\nContent-Length: 3", "400 Bad Request"},
      }.each do |value, status|
        it "answers #{value.inspect} with exactly #{status}, close and zero calls on the socket" do
          field = value.empty? ? "Transfer-Encoding:" : "Transfer-Encoding: #{value}"
          raw = "POST / HTTP/1.1\r\nHost: x\r\n#{field}\r\n\r\n3\r\nabc\r\n0\r\n\r\n"
          expect_socket_refusal(raw, status)
        end
      end

      it "refuses HTTP/1.0 chunked framing on the socket" do
        expect_socket_refusal("POST / HTTP/1.0\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n", "400 Bad Request")
      end

      {"chunked", "Chunked", "CHUNKED"}.each do |coding|
        it "decodes #{coding} on the socket and starts the next head without a coding" do
          list_of_bodies = [] of String
          raw = "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: #{coding}\r\n\r\n3\r\nabc\r\n0\r\n\r\n"
          wire = serve_framing_socket(raw + "GET /next HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n") do |context|
            list_of_bodies << (context.request.body.try(&.gets_to_end) || "")
          end
          list_of_bodies.should eq ["abc", ""]
          wire.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        end
      end

      it "charges every byte of the coding before deciding framing at the header limit" do
        # Host uses nine bytes and the Transfer-Encoding prefix and CRLF use 21.
        head = "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: " + "x" * 16_354_u16
        expect_refusal(head + "\r\n\r\n")
        expect_refusal(head + "x\r\n\r\n", "431 Request Header Fields Too Large")
      end

      it "just past the boundary: refuses CHUNKED next to a Content-Length with exactly 400 and close" do
        expect_refusal("POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: CHUNKED\r\nContent-Length: 3\r\n\r\nabc")
      end
    end

    # RFC 9112 §6.1: "A server or client that receives an HTTP/1.0 message
    # containing a Transfer-Encoding header field MUST treat the message as
    # if the framing is faulty, even if a Content-Length is present, and
    # close the connection after processing the message" (#2117, decision 0054).
    context "RFC 9112 §6.1 Transfer-Encoding on an HTTP/1.0 request" do
      http_1_0_head = "POST / HTTP/1.0\r\nHost: x\r\nConnection: keep-alive\r\n"
      {
        "Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n",
        "Transfer-Encoding: gzip\r\n\r\nabc",
        "Transfer-Encoding: Chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n",
        "transfer-encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n",
        "Transfer-Encoding: \r\n\r\n",
        "Transfer-Encoding: chunked\r\nContent-Length: 3\r\n\r\nabc",
        "Content-Length: 3\r\nTransfer-Encoding: gzip\r\n\r\nabc",
      }.each do |rest|
        {true, false}.each do |can_peek|
          it "just past the boundary: answers #{rest.lines.first.inspect} with exactly 400, close and zero calls (peek #{can_peek})" do
            raw = http_1_0_head + rest + NEXT_REQUEST
            calls = 0_u8
            output = IO::Memory.new
            # With peek the head is one fragment (Crystal's peek path); without
            # it every line is read with gets.
            input = FragmentedRequest.new(raw, can_peek ? raw.bytesize.to_u8 : 1_u8, can_peek: can_peek)
            Amber::Server::RequestLoop.new { calls += 1_u8 }.process(input, output)
            calls.should eq 0_u8
            bytes = output.to_s
            bytes.should start_with "HTTP/1.1 400 Bad Request\r\n"
            bytes.should contain "\r\nConnection: close\r\n"
            bytes.should end_with "\r\n\r\n400 Bad Request\n"
          end
        end
      end

      # Crystal's parser skips SP after the version, so a request line with
      # trailing SP is still HTTP/1.0 and gets the same refusal.
      {"POST / HTTP/1.0 ", "POST / HTTP/1.0  "}.each do |request_line|
        {"Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n", "Transfer-Encoding: gzip\r\n\r\nabc"}.each do |rest|
          {true, false}.each do |can_peek|
            it "just past the boundary: answers #{request_line.inspect} with #{rest.lines.first.inspect} with exactly 400, close and zero calls (peek #{can_peek})" do
              raw = "#{request_line}\r\nHost: x\r\nConnection: keep-alive\r\n#{rest}#{NEXT_REQUEST}"
              calls = 0_u8
              output = IO::Memory.new
              input = FragmentedRequest.new(raw, can_peek ? raw.bytesize.to_u8 : 1_u8, can_peek: can_peek)
              Amber::Server::RequestLoop.new { calls += 1_u8 }.process(input, output)
              calls.should eq 0_u8
              bytes = output.to_s
              bytes.should start_with "HTTP/1.1 400 Bad Request\r\n"
              bytes.should contain "\r\nConnection: close\r\n"
              bytes.should end_with "\r\n\r\n400 Bad Request\n"
            end
          end
        end
      end

      it "at the boundary: an HTTP/1.1 request line with trailing SP keeps its chunked body" do
        list_of_bodies = [] of String
        raw = "POST / HTTP/1.1  \r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n" + NEXT_REQUEST
        bytes = serve_request(raw) do |context|
          list_of_bodies << (context.request.body.try(&.gets_to_end) || "")
        end
        list_of_bodies.should eq ["abc", ""]
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" * 2
      end

      it "at the boundary: dispatches an HTTP/1.0 request framed by Content-Length once and serves the next request" do
        list_of_bodies = [] of String
        raw = http_1_0_head + "Content-Length: 3\r\n\r\nabc" + NEXT_REQUEST
        bytes = serve_request(raw) do |context|
          list_of_bodies << (context.request.body.try(&.gets_to_end) || "")
        end
        list_of_bodies.should eq ["abc", ""]
        bytes.should eq "HTTP/1.0 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" +
                        "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      end

      it "at the boundary: a field named one byte past Transfer-Encoding does not refuse an HTTP/1.0 request" do
        list_of_bodies = [] of String
        raw = http_1_0_head + "Transfer-Encodingx: chunked\r\nContent-Length: 3\r\n\r\nabc" + NEXT_REQUEST
        serve_request(raw) do |context|
          list_of_bodies << (context.request.body.try(&.gets_to_end) || "")
        end.should start_with "HTTP/1.0 200 OK\r\n"
        list_of_bodies.should eq ["abc", ""]
      end

      it "at the boundary: an HTTP/1.1 request whose target ends in HTTP/1.0 keeps its chunked body" do
        list_of_bodies = [] of String
        raw = "POST /HTTP/1.0 HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n" + NEXT_REQUEST
        bytes = serve_request(raw) do |context|
          list_of_bodies << (context.request.body.try(&.gets_to_end) || "")
        end
        list_of_bodies.should eq ["abc", ""]
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" * 2
      end

      it "judges each head alone: an HTTP/1.0 request after a chunked HTTP/1.1 one on the same connection dispatches" do
        list_of_bodies = [] of String
        raw = "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n" +
              http_1_0_head + "Content-Length: 2\r\n\r\nde"
        bytes = serve_request(raw) do |context|
          list_of_bodies << (context.request.body.try(&.gets_to_end) || "")
        end
        list_of_bodies.should eq ["abc", "de"]
        bytes.should end_with "HTTP/1.0 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      end
    end
  end

  describe Amber::Server::RequestLoop do
    context "RFC 9112 §6.3 individual Transfer-Encoding field lines" do
      {
        "chunked\r\nTransfer-Encoding:",
        "\r\nTransfer-Encoding: chunked",
        "gzip\r\nTransfer-Encoding: \t\r\nTransfer-Encoding: chunked",
        "ext;a=\"x, chunked",
        "gzip, chunked, ext;a=\"x",
        "ext;a=\"x\r\nTransfer-Encoding: \", chunked",
      }.each do |value|
        it "refuses #{value.inspect} with a single 400 and closes before dispatch" do
          raw = "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding:#{value}\r\n\r\n0\r\n\r\n"
          expect_socket_refusal(raw, "400 Bad Request")
        end
      end
    end
  end

  # The listener closes the transport when process returns. Keep the client
  # write side open so waiting for another head times out instead of seeing EOF.
  private def serve_framing_socket(raw : String, &handler : HTTP::Handler::HandlerProc) : String
    UNIXSocket.pair do |client, server|
      client.read_timeout = server.read_timeout = 2.seconds
      client.write(raw.to_slice)
      client.flush
      Amber::Server::RequestLoop.new(handler).process(server)
      server.close
      client.gets_to_end
    end
  end

  private def expect_socket_refusal(raw : String, status : String) : Nil
    calls = 0_u8
    wire = serve_framing_socket(raw + NEXT_REQUEST) { calls += 1_u8 }
    calls.should eq 0
    wire.should start_with "HTTP/1.1 #{status}\r\n"
    wire.should contain "\r\nConnection: close\r\n"
    wire.should end_with "\r\n\r\n#{status}\n"
  end

  # Serves each of *list_of_fields* as the field line of its own connection to
  # one request loop, with the well-formed next request behind it. Returns the
  # bytes written and the X value of each dispatched request, by connection.
  private def serve_field_connections(list_of_fields : Array(String)) : Array({String, Array(String?)})
    list_of_values = [] of String?
    processor = Amber::Server::RequestLoop.new { |context| list_of_values << context.request.headers["X"]? }
    list_of_fields.map do |field|
      list_of_values.clear
      output = IO::Memory.new
      processor.process(IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n#{field}\r\n\r\n" + NEXT_REQUEST), output)
      {output.to_s, list_of_values.dup}
    end
  end

  describe Amber::Server::RequestLoop do
    # RFC 9112 §5: field-line = field-name ":" OWS field-value OWS
    context "RFC 9112 §5 field separator over successive connections" do
      served = {"HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" * 2, ["v", nil] of String?}

      context "at the boundary: a one-letter name directly before the colon" do
        it "dispatches \"X: v\" and the request after it" do
          serve_field_connections(["X: v"]).should eq [served]
        end
      end

      context "just past the boundary: no name, a space before the colon, or no colon" do
        {": v", "X : v", "X"}.each do |field|
          it "answers #{field.inspect} with 400 and close, and serves the next connection" do
            refusal = "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\n" \
                      "Content-Length: 16\r\nConnection: close\r\n\r\n400 Bad Request\n"
            serve_field_connections([field, "X: v"]).should eq [{refusal, [] of String?}, served]
          end
        end
      end
    end
  end
{% end %}
