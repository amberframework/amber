require "../../spec_helper"

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  private NEXT_REQUEST = "GET /next HTTP/1.1\r\nHost: x\r\n\r\n"

  private def serve_request(raw : String, &handler : HTTP::Handler::HandlerProc) : String
    output = IO::Memory.new
    Amber::Server::RequestLoop.new(handler).process(IO::Memory.new(raw), output)
    output.to_s
  end

  # A well-formed next request makes accidental connection reuse observable.
  private def expect_refusal(raw : String, status : String = "400 Bad Request") : Nil
    calls = 0
    bytes = serve_request(raw + NEXT_REQUEST) { calls += 1 }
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

      {"GET /", "GET / HTTP/0.9", "GET / HTTP/2.0", "G(T / HTTP/1.1",
       "GET /a\0b HTTP/1.1", "GET /a\x1Fb HTTP/1.1", "GET /a\x7Fb HTTP/1.1"}.each do |line|
        it "refuses #{line.inspect} before dispatch" do
          expect_refusal("#{line}\r\nHost: x\r\n\r\n")
        end
      end
    end

    context "RFC 9112 §3.2 Host" do
      it "accepts a single name, encoded name, address or bracketed literal and both port edges" do
        {"x", "ex%61mple.org", "127.0.0.1:0", "[::1]:65535", "[v1.a:b]"}.each do |host|
          serve_request("GET / HTTP/1.1\r\nhOsT: #{host}\r\n\r\n") { }.should start_with "HTTP/1.1 200 OK\r\n"
        end
      end

      it "requires Host on HTTP/1.1 even with an absolute target" do
        expect_refusal("GET / HTTP/1.1\r\n\r\n")
        expect_refusal("GET http://x/ HTTP/1.1\r\n\r\n")
      end

      {"", "x\r\nhost: x", "x\r\nHost: y", "a:65536", "a:+1", "a:", "a b",
       "user@x", "x/path", "x%fe%", "[]", "[abc]", "[::1", "[::1]x", "::1", "[v.a]", "[::1%en0]", "x%gg"}.each do |host|
        it "rejects #{host.inspect}" do
          expect_refusal("GET / HTTP/1.1\r\nHost: #{host}\r\n\r\n")
        end
      end
    end

    context "RFC 9112 §6.3 item 5 Content-Length" do
      it "accepts no length and zero bytes, and consumes identical repeated lengths once" do
        calls = 0
        raw = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n" \
              "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\nz"
        bytes = serve_request(raw + NEXT_REQUEST) do |context|
          calls += 1
          if body = context.request.body
            context.response.print body.gets_to_end
          end
        end
        calls.should eq 3
        bytes.should contain "\r\n\r\nzHTTP/1.1 200 OK\r\n"
      end

      it "accepts UInt64::MAX and stops after an unread body" do
        calls = 0
        raw = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 18446744073709551615\r\n\r\n"
        bytes = serve_request(raw + NEXT_REQUEST) do |context|
          calls += 1
          context.response.print "body" if context.request.body
        end
        bytes.should end_with "\r\n\r\nbody"
        calls.should eq 1
      end

      {"", "-1", "+1", "1 ", "1, 1", "1, 2", "1\r\nContent-Length: 2", "18446744073709551616"}.each do |length|
        it "rejects #{length.inspect} with a final 400" do
          expect_refusal("POST / HTTP/1.1\r\nHost: x\r\nContent-Length: #{length}\r\n\r\n")
        end
      end
    end

    context "RFC 9112 §9.6 final responses" do
      it "keeps a connection by default but honors a mixed-case close token even after a response reset" do
        raw = "GET / HTTP/1.1\r\nHost: x\r\nConnection: keep-alive, CLOSE\r\n\r\n"
        calls = 0
        bytes = serve_request(NEXT_REQUEST + raw + NEXT_REQUEST) do |context|
          calls += 1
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

      it "signals close on malformed framing, oversized lines and headers, and unsupported codings" do
        expect_refusal("POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n")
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

      it "closes after an early flush without a length" do
        calls = 0
        raw = "GET / HTTP/1.0\r\nConnection: Keep-Alive\r\n\r\n"
        bytes = serve_request(raw + NEXT_REQUEST) do |context|
          calls += 1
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
        calls = 0
        bytes = serve_request(raw * 3 + NEXT_REQUEST) do |context|
          calls += 1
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
        bytes.should contain "\r\n\r\nxHTTP/1.0 200 OK\r\n"
        bytes.should contain "\r\n\r\nyHTTP/1.0 204 No Content\r\n"
        bytes.should end_with "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      end
    end
  end
{% end %}
