require "../../spec_helper"

# RFC 9110 section 9.3.2: a response to HEAD carries the headers a GET would
# and no content. Each case sends the request and then a GET on the same
# connection, so a body byte left after the HEAD response would show up in
# front of the second response.
{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  class HeadResponseController < Amber::Controller::Base
    def show
      "Hello world"
    end
  end

  private def head_response_pipeline : Amber::Pipe::Pipeline
    Amber::Server.router.draw :head_response do
      get "/head-response/hello", HeadResponseController, :show
    end
    pipeline = Amber::Pipe::Pipeline.new
    pipeline.build(:head_response) { plug Amber::Pipe::Error.new }
    pipeline.prepare_pipelines
    pipeline
  end

  # Runs *raw* (with "\n" line ends) through Amber's request loop with
  # *handler* and returns every byte written back.
  private def exchange(raw : String, handler : HTTP::Handler | HTTP::Handler::HandlerProc) : String
    output = IO::Memory.new
    Amber::Server::RequestLoop.new(handler).process(IO::Memory.new(raw.gsub("\n", "\r\n")), output)
    output.to_s
  end

  # The status line and headers of the first response in *bytes*, and what
  # follows them.
  private def split_after_head(bytes : String) : {String, String}
    head_end = bytes.index("\r\n\r\n").should_not be_nil
    {bytes[0, head_end + 4], bytes[(head_end + 4)..]}
  end

  private class PrintEverywhere
    include HTTP::Handler

    def initialize(@body : String)
    end

    def call(context : HTTP::Server::Context) : Nil
      context.response.content_type = "text/plain"
      context.response.print(@body)
    end
  end

  private class EchoRequestFields
    include HTTP::Handler

    def call(context : HTTP::Server::Context) : Nil
      if body = context.request.body
        context.response.print(body.gets_to_end)
      else
        context.response.print(context.request.headers["X-Value"]? || "missing")
      end
    end
  end

  # Answers with the routed path and the trimmed X-Value field.
  private class EchoPathAndValue
    include HTTP::Handler

    def call(context : HTTP::Server::Context) : Nil
      context.response.print("#{context.request.path} #{context.request.headers["X-Value"]?}")
    end
  end

  # Exercises the line reader used when the transport cannot offer a complete line.
  private class UnbufferedFieldInput < IO::Stapled
    def peek : Bytes?
      nil
    end
  end

  private def read_field_request(raw : String, *, buffered : Bool, limit : UInt32 = 1024_u32,
                                 handler : HTTP::Handler = EchoRequestFields.new) : String
    input = IO::Memory.new(raw.gsub("\n", "\r\n"))
    output = IO::Memory.new
    processor = Amber::Server::RequestLoop.new(handler)
    processor.max_headers_size = limit.to_i
    processor.process(buffered ? input : UnbufferedFieldInput.new(input, output), output)
    output.to_s
  end

  describe "request field whitespace before evaluation (RFC 9110 section 5.5)" do
    it "delivers one byte for a decimal length with outer spaces and tabs" do
      {true, false}.each do |buffered|
        {"1 ", "1\t", " \t1 \t", "1"}.each do |length|
          raw = "POST / HTTP/1.1\nHost: x\ncOnTeNt-LeNgTh: #{length}\nConnection: close\n\nx"
          head, body = split_after_head(read_field_request(raw, buffered: buffered))
          head.should start_with("HTTP/1.1 200 OK\r\n")
          body.should eq "x"
        end
      end
    end

    it "leaves the length absent when the field is missing" do
      raw = "GET / HTTP/1.1\nHost: x\nConnection: close\n\n"
      head, body = split_after_head(exchange(raw, EchoRequestFields.new))
      head.should start_with("HTTP/1.1 200 OK\r\n")
      body.should eq "missing"
    end

    it "refuses empty and internally spaced decimal lengths before dispatch" do
      {true, false}.each do |buffered|
        {"", " \t", "1 0 ", "1\t0\t", "x "}.each do |length|
          raw = "POST / HTTP/1.1\nHost: x\nContent-Length: #{length}\nConnection: close\n\nx"
          head, body = split_after_head(read_field_request(raw, buffered: buffered))
          head.should start_with("HTTP/1.1 400 Bad Request\r\n")
          body.should eq "400 Bad Request\n"
        end
      end
    end

    it "charges the original padded field at the byte limit and refuses one more space" do
      # Host takes nine bytes and the padded length takes twenty, including CRLF.
      {"1 ", "1  "}.each do |length|
        raw = "POST / HTTP/1.1\nHost: x\nContent-Length: #{length}\n\nx"
        head, body = split_after_head(read_field_request(raw, buffered: true, limit: 29_u32))
        if length == "1 "
          head.should start_with("HTTP/1.1 200 OK\r\n")
          body.should eq "x"
        else
          head.should start_with("HTTP/1.1 431 Request Header Fields Too Large\r\n")
          body.should eq "431 Request Header Fields Too Large\n"
        end
      end
    end

    # Without a peek buffer the request line is read byte by byte and
    # replayed through RequestLineReplay, so both readers are covered.
    context "at the boundary: a request line that ends in SP" do
      it "keeps the request line's bytes, including a colon in the target, and trims the fields" do
        {true, false}.each do |buffered|
          {"http://x/" => "/", "/a:b" => "/a:b"}.each do |target, path|
            raw = "GET #{target} HTTP/1.1 \nHost: x\nX-Value: \t a \t\nConnection: close\n\n"
            head, body = split_after_head(read_field_request(raw, buffered: buffered, handler: EchoPathAndValue.new))
            head.should start_with("HTTP/1.1 200 OK\r\n")
            body.should eq "#{path} a"
          end
        end
      end
    end

    context "just past the boundary: a request line that ends in HTAB" do
      it "refuses the line with 400 instead of trimming it like a field" do
        {true, false}.each do |buffered|
          {"http://x/", "/a:b"}.each do |target|
            raw = "GET #{target} HTTP/1.1\t\nHost: x\nX-Value: \t a \t\nConnection: close\n\n"
            head, body = split_after_head(read_field_request(raw, buffered: buffered, handler: EchoPathAndValue.new))
            head.should start_with("HTTP/1.1 400 Bad Request\r\n")
            head.should contain("\r\nConnection: close\r\n")
            body.should eq "400 Bad Request\n"
          end
        end
      end
    end

    it "keeps field-like body bytes intact and trims the next request on the same connection" do
      payload = "X: a \t\r\n"
      first = "POST / HTTP/1.1\nHost: x\nContent-Length: 8 \t\n\nX: a \t\n"
      second = "GET / HTTP/1.1\nHost: x\nX-Value: \t b \t c \t\nConnection: close\n\n"
      {true, false}.each do |buffered|
        head, rest = split_after_head(read_field_request(first + second, buffered: buffered))
        head.should start_with("HTTP/1.1 200 OK\r\n")
        following, body = split_after_head(rest)
        following.should start_with("#{payload}HTTP/1.1 200 OK\r\n")
        body.should eq "b \t c"
      end
    end
  end

  describe "HTTP/1 request fields (RFC 9110 sections 5.5 and 10.1.1)" do
    it "trims only leading and trailing SP and HTAB in ordinary fields" do
      raw = "GET / HTTP/1.1\nHost: x\nX-Value: \t a \t b \t \nConnection: close\n\n"
      _, body = split_after_head(exchange(raw, EchoRequestFields.new))
      body.should eq "a \t b"
    end

    context "at the boundary: HTTP/1.1 100-continue" do
      it "sends one interim response before reading the body" do
        ["100-continue", "100-Continue", "100-continue \t", "100-continue, 100-Continue",
         ",\t100-continue, ,", "100-Continue\nExpect: 100-continue"].each do |expectation|
          raw = "POST / HTTP/1.1\nHost: x\nConnection: close\nContent-Length: 1\nExpect: #{expectation}\n\nx"
          interim, remaining = split_after_head(exchange(raw, EchoRequestFields.new))
          interim.should eq "HTTP/1.1 100 Continue\r\n\r\n"
          final, body = split_after_head(remaining)
          final.should start_with("HTTP/1.1 200 OK\r\n")
          body.should eq "x"
        end
      end
    end

    context "just past the boundary: an older version or an unsupported expectation" do
      it "ignores 100-continue on HTTP/1.0 and sends no interim response" do
        ["100-continue", "100-continue, 100-Continue"].each do |expectation|
          raw = "POST / HTTP/1.0\nContent-Length: 1\nExpect: #{expectation}\n\nx"
          final, body = split_after_head(exchange(raw, EchoRequestFields.new))
          final.should start_with("HTTP/1.0 200 OK\r\n")
          body.should eq "x"
        end
      end

      it "returns 417 with Connection: close without dispatching mixed expectations or a pipelined request" do
        calls = 0_u8
        raw = "POST / HTTP/1.1\nHost: x\nContent-Length: 1\nExpect: 100-continue, foo\n\nxGET / HTTP/1.1\nHost: x\n\n"
        answer = exchange(raw, HTTP::Handler::HandlerProc.new { calls += 1_u8 })
        answer.should start_with("HTTP/1.1 417 Expectation Failed\r\n")
        answer.includes?("100 Continue").should be_false
        head, body = split_after_head(answer)
        head.should contain("\r\nConnection: close\r\n")
        # One response only: the unread body and the next request get no answer.
        body.should eq "417 Expectation Failed\n"
        calls.should eq 0_u8
      end
    end
  end

  private SECOND_REQUEST = "GET /head-response/hello HTTP/1.1\nHost: x\nConnection: close\n\n"

  describe "Amber::Server::RequestLoop answering HEAD (RFC 9110 section 9.3.2)" do
    context "at the boundary: GET, which carries its body" do
      it "sends the body after the headers" do
        bytes = exchange("GET /any HTTP/1.1\nHost: x\nConnection: close\n\n", PrintEverywhere.new("Hello world"))
        bytes.should eq "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: close\r\n\r\nHello world"
      end
    end

    context "just past the boundary: HEAD" do
      it "sends the headers of a handler that prints a body, without the body, and answers the next request" do
        bytes = exchange("HEAD /any HTTP/1.1\nHost: x\n\n" + SECOND_REQUEST, PrintEverywhere.new("Hello world"))
        first, rest = split_after_head(bytes)
        first.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Type: text/plain\r\nContent-Length: 11\r\n\r\n"
        rest.should eq "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: close\r\n\r\nHello world"
      end

      it "sends a body too large for one buffer as headers only, chunked as a GET would be" do
        large_body = "x" * (IO::DEFAULT_BUFFER_SIZE * 2)
        bytes = exchange("HEAD /any HTTP/1.1\nHost: x\n\n" + SECOND_REQUEST, PrintEverywhere.new(large_body))
        first, rest = split_after_head(bytes)
        first.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n"
        rest.should start_with "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
      end

      it "sends the corresponding GET coding and length without a HEAD body" do
        compressed = ->(method : String) do
          pipe = Amber::Pipe::Compression.new
          pipe.next = PrintEverywhere.new("compressible" * 500)
          exchange("#{method} /any HTTP/1.1\nHost: x\nAccept-Encoding: gzip\nConnection: close\n\n", pipe)
        end
        get_headers, get_body = split_after_head(compressed.call("GET"))
        get_headers.should contain "Content-Encoding: gzip\r\n"
        get_body.should_not be_empty
        head_headers, head_body = split_after_head(compressed.call("HEAD"))
        head_headers.should eq get_headers
        head_body.should eq ""
      end

      it "sends a controller action's headers with the Content-Length its GET reports" do
        pipeline = head_response_pipeline
        get_bytes = exchange(SECOND_REQUEST, pipeline)
        get_head, get_body = split_after_head(get_bytes)
        get_body.should eq "Hello world"

        bytes = exchange("HEAD /head-response/hello HTTP/1.1\nHost: x\n\n" + SECOND_REQUEST, pipeline)
        first, rest = split_after_head(bytes)
        get_head.should contain "\r\nConnection: close\r\n"
        first.should eq get_head.sub("Connection: close\r\n", "").sub("HTTP/1.1 200 OK\r\n", "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\n")
        first.should contain "Content-Length: 11\r\n"
        rest.should eq get_bytes
      end

      it "sends Amber's 404 error page as headers only, with the Content-Length its GET reports" do
        pipeline = head_response_pipeline
        get_bytes = exchange("GET /head-response/missing HTTP/1.1\nHost: x\nConnection: close\n\n", pipeline)
        get_head, get_body = split_after_head(get_bytes)
        get_head.should start_with "HTTP/1.1 404 Not Found\r\n"
        get_body.should_not be_empty
        get_head.should contain "Content-Length: #{get_body.bytesize}\r\n"

        bytes = exchange("HEAD /head-response/missing HTTP/1.1\nHost: x\n\n" + SECOND_REQUEST, pipeline)
        first, rest = split_after_head(bytes)
        first.should start_with "HTTP/1.1 404 Not Found\r\n"
        get_head.should contain "\r\nConnection: close\r\n"
        first.should eq get_head.sub("Connection: close\r\n", "").sub("HTTP/1.1 404 Not Found\r\n", "HTTP/1.1 404 Not Found\r\nConnection: keep-alive\r\n")
        first.should contain "Content-Length: #{get_body.bytesize}\r\n"
        rest.should start_with "HTTP/1.1 200 OK\r\n"
        rest.should end_with "\r\n\r\nHello world"
      end

      it "keeps the body of a lowercase head, which is another method (RFC 9110 section 9.1)" do
        bytes = exchange("head /any HTTP/1.1\nHost: x\nConnection: close\n\n", PrintEverywhere.new("Hello world"))
        bytes.should eq "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: close\r\n\r\nHello world"
      end

      it "sends a status the server answers itself as headers only" do
        status_handler = HTTP::Handler::HandlerProc.new do |context|
          context.response.respond_with_status(:service_unavailable)
        end
        bytes = exchange("HEAD /any HTTP/1.1\nHost: x\n\nGET /any HTTP/1.1\nHost: x\nConnection: close\n\n", status_handler)
        first, rest = split_after_head(bytes)
        first.should contain "HTTP/1.1 503 Service Unavailable\r\n"
        first.should contain "Content-Length: 24\r\n"
        rest.should eq "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/plain\r\nContent-Length: 24\r\nConnection: close\r\n\r\n503 Service Unavailable\n"
      end
    end

    # RFC 9110 section 9.3.2 follows the method on the request line. A POST
    # whose `_method` or `X-HTTP-Method-Override` names HEAD is a POST on the
    # wire, so the client reads the body its Content-Length announces.
    context "just past the boundary: a POST whose method override names HEAD" do
      it "sends the body of a POST with an X-HTTP-Method-Override: HEAD header, then answers the next request" do
        bytes = exchange("POST /any HTTP/1.1\nHost: x\nX-HTTP-Method-Override: HEAD\nContent-Length: 0\n\n" + SECOND_REQUEST, PrintEverywhere.new("Hello world"))
        first, rest = split_after_head(bytes)
        first.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Type: text/plain\r\nContent-Length: 11\r\n\r\n"
        rest.should eq "Hello worldHTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: close\r\n\r\nHello world"
      end

      it "sends the body of a POST with _method=HEAD in its query, then answers the next request" do
        bytes = exchange("POST /any?_method=HEAD HTTP/1.1\nHost: x\nContent-Length: 0\n\n" + SECOND_REQUEST, PrintEverywhere.new("Hello world"))
        first, rest = split_after_head(bytes)
        first.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Type: text/plain\r\nContent-Length: 11\r\n\r\n"
        rest.should eq "Hello worldHTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: close\r\n\r\nHello world"
      end

      it "sends a controller action's full body and Content-Length for a POST with _method=HEAD in its query" do
        bytes = exchange("POST /head-response/hello?_method=HEAD HTTP/1.1\nHost: x\nContent-Length: 0\n\n" + SECOND_REQUEST, head_response_pipeline)
        first, rest = split_after_head(bytes)
        first.should start_with "HTTP/1.1 200 OK\r\n"
        first.should contain "Content-Length: 11\r\n"
        rest.should start_with "Hello worldHTTP/1.1 200 OK\r\n"
        rest.should end_with "\r\n\r\nHello world"
      end

      it "sends a controller action's full body and Content-Length for a POST with _method=HEAD in its form body" do
        bytes = exchange("POST /head-response/hello HTTP/1.1\nHost: x\nConnection: close\nContent-Type: application/x-www-form-urlencoded\nContent-Length: 12\n\n_method=HEAD", head_response_pipeline)
        first, rest = split_after_head(bytes)
        first.should start_with "HTTP/1.1 200 OK\r\n"
        first.should contain "Content-Length: 11\r\n"
        rest.should eq "Hello world"
      end
    end
  end

  describe "field lines across requests (RFC 9110 section 5.5)" do
    it "traces a missing field, repeated values in order and a final clean field on one connection" do
      observed = [] of Array(String)
      handler = HTTP::Handler::HandlerProc.new do |context|
        observed << (context.request.headers.get?("X-Value") || [] of String)
        context.response.print "ok"
      end
      raw = "GET / HTTP/1.1\nHost: a\n\n" \
            "GET / HTTP/1.1\nHost: a\nX-Value: first \t\nX-Value: a \t b\nX-Value: \t\n\n" \
            "GET / HTTP/1.1\nHost: a\nX-Value: last\nConnection: close\n\n"
      exchange(raw, handler)
      observed.should eq [[] of String, ["first", "a \t b", ""], ["last"]]
    end
  end
{% end %}
