require "../../../spec_helper"

# A raw HTTP/1.1 server: every accepted connection reads requests one at a
# time and answers each with the next answer in *list_of_answers* (raw
# bytes, "\n" line ends), until the list runs out.
private class InterimResponseServer
  getter accepted_count = Atomic(Int32).new(0)

  @server : TCPServer

  def initialize(@list_of_answers : Array(String))
    @server = TCPServer.new("127.0.0.1", 0)
    spawn(name: "interim response spec server") { accept_connections }
  end

  def port : Int32
    @server.local_address.port
  end

  def close : Nil
    @server.close
  end

  private def accept_connections : Nil
    while socket = @server.accept?
      @accepted_count.add(1)
      answer(socket)
    end
  rescue IO::Error
    # The spec closed the server.
  end

  private def answer(socket : TCPSocket) : Nil
    spawn(name: "interim response spec connection") do
      while (request = HTTP::Request.from_io(socket)).is_a?(HTTP::Request)
        answer_text = @list_of_answers.shift?
        break unless answer_text
        # "PAUSE:<milliseconds>" between parts of an answer waits that long.
        answer_text.split(/(PAUSE:\d+)/).each do |part|
          if pause = part.lchop?("PAUSE:")
            sleep pause.to_i.milliseconds
          else
            socket << part.gsub("\n", "\r\n")
            socket.flush
          end
        end
      end
    rescue IO::Error
    ensure
      socket.close
    end
  end
end

private def with_client(list_of_answers : Array(String), & : Amber::HTTP2::Client, InterimResponseServer ->) : Nil
  server = InterimResponseServer.new(list_of_answers)
  client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
  begin
    yield client, server
  ensure
    client.close
    server.close
  end
end

# The reason phrase length that makes `HTTP/1.1 200 <reason>` plus CRLF take
# *line_bytesize* bytes.
private def status_line_reason_bytesize(line_bytesize : UInt16) : UInt16
  line_bytesize - "HTTP/1.1 200 \r\n".bytesize
end

private EARLY_HINTS = "HTTP/1.1 103 Early Hints\nLink: </style.css>; rel=preload\n\n"
private CONTINUE    = "HTTP/1.1 100 Continue\n\n"

# Interim responses (RFC 9110 section 15.2), driven through `Client`, which
# sends each HTTP/1.1 request with `HTTP1Session#send_request`.
describe Amber::HTTP2::Client::HTTP1Session do
  describe "#send_request" do
    it "reads past a 103 to the 200, and the next request gets its own answer" do
      answers = [EARLY_HINTS + "HTTP/1.1 200 OK\nContent-Length: 1\n\nA", "HTTP/1.1 200 OK\nContent-Length: 1\n\nB"]
      with_client(answers) do |client, server|
        first = client.get("/first")
        first.status_code.should eq 200
        first.body.should eq "A"
        first.headers["Link"]?.should be_nil
        second = client.get("/second")
        second.status_code.should eq 200
        second.body.should eq "B"
        server.accepted_count.get.should eq 1
      end
    end

    it "reads past two interim responses (100, then 103) to the 200" do
      with_client([CONTINUE + EARLY_HINTS + "HTTP/1.1 200 OK\nContent-Length: 1\n\nA"]) do |client, _server|
        response = client.post("/upload", body: "x")
        response.status_code.should eq 200
        response.body.should eq "A"
      end
    end

    it "returns a 101 Switching Protocols as the response, and sends the next request on a new connection" do
      answers = ["HTTP/1.1 101 Switching Protocols\nConnection: Upgrade\nUpgrade: example/1\n\n", "HTTP/1.1 200 OK\nContent-Length: 1\n\nB"]
      with_client(answers) do |client, server|
        upgrade_headers = HTTP::Headers{"Connection" => "Upgrade", "Upgrade" => "example/1"}
        response = client.get("/upgrade", headers: upgrade_headers)
        response.status_code.should eq 101
        response.headers["Upgrade"].should eq "example/1"
        second = client.get("/second")
        second.body.should eq "B"
        server.accepted_count.get.should eq 2
      end
    end

    it "reads a 103 that carries Content-Length as bodiless (RFC 9112 section 6.3)" do
      answers = ["HTTP/1.1 103 Early Hints\nContent-Length: 5\n\nHTTP/1.1 200 OK\nContent-Length: 1\n\nA", "HTTP/1.1 200 OK\nContent-Length: 1\n\nB"]
      with_client(answers) do |client, server|
        client.get("/first").body.should eq "A"
        client.get("/second").body.should eq "B"
        server.accepted_count.get.should eq 1
      end
    end

    it "reads a 103 that carries Transfer-Encoding as bodiless (RFC 9112 section 6.3)" do
      answers = ["HTTP/1.1 103 Early Hints\nTransfer-Encoding: chunked\n\nHTTP/1.1 200 OK\nContent-Length: 1\n\nA", "HTTP/1.1 200 OK\nContent-Length: 1\n\nB"]
      with_client(answers) do |client, server|
        client.get("/first").body.should eq "A"
        client.get("/second").body.should eq "B"
        server.accepted_count.get.should eq 1
      end
    end

    context "at the boundary: the final head arrives within the response head timeout, counted from the request" do
      it "returns the 200 sent 100 ms after a 103, with a 1 s timeout" do
        server = InterimResponseServer.new([EARLY_HINTS + "PAUSE:100" + "HTTP/1.1 200 OK\nContent-Length: 1\n\nA"])
        client = Amber::HTTP2::Client.new("127.0.0.1", server.port, response_head_timeout: 1.second)
        begin
          client.get("/first").body.should eq "A"
        ensure
          client.close
          server.close
        end
      end
    end

    context "just past the boundary: an interim head does not restart the response head timeout" do
      it "raises TimeoutError when the 200 comes 400 ms after the request, past a 300 ms timeout, though a 103 came at 200 ms" do
        server = InterimResponseServer.new(["PAUSE:200" + EARLY_HINTS + "PAUSE:200" + "HTTP/1.1 200 OK\nContent-Length: 1\n\nA"])
        client = Amber::HTTP2::Client.new("127.0.0.1", server.port, response_head_timeout: 300.milliseconds)
        begin
          expect_raises(Amber::HTTP2::Client::TimeoutError, "No HTTP/1.1 response bytes arrived within the response head timeout of 00:00:00.300000000") { client.get("/first") }
        ensure
          client.close
          server.close
        end
      end
    end

    context "at the boundary: no interim response" do
      it "returns the final response" do
        with_client(["HTTP/1.1 200 OK\nContent-Length: 1\n\nA"]) do |client, _server|
          response = client.get("/first")
          response.status_code.should eq 200
          response.body.should eq "A"
        end
      end
    end

    context "at the boundary: MAX_INTERIM_RESPONSES (5) interim responses" do
      it "reads past all five to the 200" do
        with_client([EARLY_HINTS * 5 + "HTTP/1.1 200 OK\nContent-Length: 1\n\nA"]) do |client, _server|
          response = client.get("/first")
          response.status_code.should eq 200
          response.body.should eq "A"
        end
      end
    end

    context "just past the boundary: six interim responses" do
      it "raises InvalidResponseError" do
        with_client([EARLY_HINTS * 6 + "HTTP/1.1 200 OK\nContent-Length: 1\n\nA", "HTTP/1.1 200 OK\nContent-Length: 1\n\nB"]) do |client, server|
          expect_raises(Amber::HTTP2::Client::InvalidResponseError, "The server sent more than 5 interim (1xx) responses before its final response") do
            client.get("/first")
          end
          # The session is closed: the next request opens a new connection.
          client.get("/second").body.should eq "B"
          server.accepted_count.get.should eq 2
        end
      end
    end

    context "at the boundary: a status line of STATUS_LINE_MAX_BYTES (4,096) bytes, CRLF included" do
      it "reads the response and keeps the connection" do
        reason = "r" * status_line_reason_bytesize(4_096_u16)
        answers = ["HTTP/1.1 200 #{reason}\nContent-Length: 1\n\nA", "HTTP/1.1 200 OK\nContent-Length: 1\n\nB"]
        with_client(answers) do |client, server|
          first = client.get("/first")
          first.status_code.should eq 200
          first.status_message.should eq reason
          first.body.should eq "A"
          client.get("/second").body.should eq "B"
          server.accepted_count.get.should eq 1
        end
      end
    end

    context "far past the boundary: a status line of 4,200 bytes" do
      it "raises InvalidResponseError and closes the session" do
        reason = "r" * status_line_reason_bytesize(4_200_u16)
        answers = ["HTTP/1.1 200 #{reason}\nContent-Length: 1\n\nA", "HTTP/1.1 200 OK\nContent-Length: 1\n\nB"]
        with_client(answers) do |client, server|
          error = expect_raises(Amber::HTTP2::Client::InvalidResponseError, "The HTTP/1.1 status line is longer than 4096 bytes") do
            client.get("/first")
          end
          error.message.should eq "The HTTP/1.1 status line is longer than 4096 bytes"
          # The session is closed: the next request opens a new connection.
          client.get("/second").body.should eq "B"
          server.accepted_count.get.should eq 2
        end
      end
    end
  end
end
