require "../../spec_helper"

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  private NEXT_RESPONSE   = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nnext"
  private CONDITIONAL_GET = "GET / HTTP/1.1\r\nHost: x\r\nIf-None-Match: \"v1\"\r\n\r\n"

  private def response_pair(status : HTTP::Status, body : String, length : String? = nil,
                            request : String = CONDITIONAL_GET) : String
    output = IO::Memory.new
    processor = Amber::Server::RequestLoop.new do |context|
      if context.request.path == "/next"
        context.response.print "next"
      else
        context.response.status = status
        context.response.headers["Content-Length"] = length if length
        context.response.print body
      end
    end
    processor.process(IO::Memory.new("#{request}GET /next HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"), output)
    output.to_s
  end

  private def expect_response_pair(bytes : String, status : HTTP::Status, body : String) : Nil
    client = HTTP::Client.new(IO::Stapled.new(IO::Memory.new(bytes), IO::Memory.new), "x")
    first = client.get("/")
    first.status.should eq status
    first.body.should eq body
    second = client.get("/next")
    second.status.should eq HTTP::Status::OK
    second.body.should eq "next"
  ensure
    client.try(&.close)
  end

  private class EchoRequestBody
    include HTTP::Handler

    getter calls = 0_u32

    def call(context : HTTP::Server::Context) : Nil
      @calls += 1
      body = context.request.body
      context.response.print(body ? body.gets_to_end : "next")
    end
  end

  # Exercise the server's normal close after RequestLoop returns.
  private class FramingServer < Amber::HTTP2::DualProtocolServer
    def serve(socket : UNIXSocket) : Nil
      handle_client(socket)
    end
  end

  private def post_then_get(version : String, framing : String) : {String, UInt32}
    handler = EchoRequestBody.new
    server = FramingServer.new(handler, Amber::Configuration::HTTP2Config.new)
    UNIXSocket.pair do |client, socket|
      client.read_timeout = 2.seconds
      socket.read_timeout = 2.seconds
      client.write("POST / HTTP/#{version}\r\nHost: x\r\nConnection: keep-alive\r\n#{framing}GET /next HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n".to_slice)
      server.serve(socket)
      {client.gets_to_end, handler.calls}
    end
  end

  describe Amber::Server::RequestLoop do
    context "at the boundary: statuses without content" do
      it "ends a buffered 204 at the empty line and lets the client read the next response" do
        expect_response_pair(response_pair(:non_authoritative_information, "keep"), :non_authoritative_information, "keep")
        response_pair(:reset_content, "").should eq "HTTP/1.1 205 Reset Content\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n#{NEXT_RESPONSE}"
        bytes = response_pair(:no_content, "discard")
        bytes.should eq "HTTP/1.1 204 No Content\r\nConnection: keep-alive\r\n\r\n#{NEXT_RESPONSE}"
        expect_response_pair(bytes, :no_content, "")
      end

      it "sends 40 KiB for 200 and ends a 304 before the first chunk" do
        body = "x" * (40 * 1024)
        expect_response_pair(response_pair(:ok, body), :ok, body)
        expect_response_pair(response_pair(:see_other, "keep"), :see_other, "keep")
        expect_response_pair(response_pair(:use_proxy, "keep"), :use_proxy, "keep")
        bytes = response_pair(:not_modified, body)
        expected = "HTTP/1.1 304 Not Modified\r\nConnection: keep-alive\r\n\r\n#{NEXT_RESPONSE}"
        bytes.bytesize.should eq expected.bytesize
        bytes.should eq expected
        expect_response_pair(bytes, :not_modified, "")
      end

      {100, 199}.each do |code|
        it "ends the interim #{code} at the empty line even with an explicit length" do
          status = HTTP::Status.new(code)
          output = IO::Memory.new
          processor = Amber::Server::RequestLoop.new do |context|
            response = context.response
            response.status = status
            response.content_length = 4
            response.print "body"
            response.flush
            response.reset
            response.print "next"
          end
          processor.process(IO::Memory.new(CONDITIONAL_GET), output)
          output.to_s.should eq "HTTP/1.1 #{code} #{status.description}\r\nConnection: keep-alive\r\n\r\n#{NEXT_RESPONSE}"
        end
      end

      it "keeps an explicit representation length on a conditional 304 and removes it on 204" do
        response_pair(:not_modified, "", "0").should eq "HTTP/1.1 304 Not Modified\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n#{NEXT_RESPONSE}"
        dated = "GET / HTTP/1.1\r\nHost: x\r\nIf-Modified-Since: Wed, 21 Oct 2015 07:28:00 GMT\r\n\r\n"
        response_pair(:not_modified, "", "42", dated).should eq "HTTP/1.1 304 Not Modified\r\nConnection: keep-alive\r\nContent-Length: 42\r\n\r\n#{NEXT_RESPONSE}"
        response_pair(:no_content, "", "42").should eq "HTTP/1.1 204 No Content\r\nConnection: keep-alive\r\n\r\n#{NEXT_RESPONSE}"
      end

      {"", "-1", "1, 2"}.each do |length|
        it "removes the invalid 304 length '#{length}'" do
          response_pair(:not_modified, "", length).should eq "HTTP/1.1 304 Not Modified\r\nConnection: keep-alive\r\n\r\n#{NEXT_RESPONSE}"
        end
      end

      {
        "an unconditional GET" => "GET / HTTP/1.1\r\nHost: x\r\n\r\n",
        "an empty validator"   => "GET / HTTP/1.1\r\nHost: x\r\nIf-None-Match: \r\n\r\n",
        "a conditional POST"   => "POST / HTTP/1.1\r\nHost: x\r\nIf-None-Match: *\r\nContent-Length: 0\r\n\r\n",
      }.each do |description, request|
        it "removes the 304 length on #{description}" do
          bytes = response_pair(:not_modified, "", "42", request)
          bytes.should eq "HTTP/1.1 304 Not Modified\r\nConnection: keep-alive\r\n\r\n#{NEXT_RESPONSE}"
        end
      end
    end

    context "just past the boundary: Transfer-Encoding on HTTP/1.0" do
      it "accepts a fixed length on 1.0 and chunked on 1.1, but closes after one 400 for chunked on 1.0" do
        chunked = "Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n"
        fixed = "Content-Length: 3\r\n\r\nabc"
        success = "200 OK\r\nConnection: keep-alive\r\nContent-Length: 3\r\n\r\nabc#{NEXT_RESPONSE}"
        post_then_get("1.0", fixed).should eq({"HTTP/1.0 #{success}", 2_u32})
        post_then_get("1.1", chunked).should eq({"HTTP/1.1 #{success}", 2_u32})
        post_then_get("1.0", chunked).should eq({"HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\n\r\n400 Bad Request\n", 0_u32})
      end
    end
  end
{% end %}
