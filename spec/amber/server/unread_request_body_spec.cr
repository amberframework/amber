require "../../spec_helper"

# A request body left unread ends its keep-alive connection, whatever answers
# the request and whatever that answer does to the response's headers.
#
# Crystal before 1.21.1 hands a server a `gzip` or `deflate` body as a
# decompressing reader, which its request loop does not recognize when it
# decides whether the connection serves another request. Every example sends a
# body that holds a complete request and checks that exactly one response
# comes back, that the held request never runs, and that the server closes the
# connection. CI's Crystal 1.20.0 job runs the affected loop.

private HELD_REQUEST = "GET /unread-body/held HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n\r\n"

# What `Compress::Gzip::Reader.new` reads off the connection at once. A
# deflate reader reads nothing until the body is read.
private GZIP_HEADER = String.new(Bytes[0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255])

private HELD_REQUEST_RUNS = Atomic(Int32).new(0)

private LIST_OF_CODINGS = {"identity", "gzip", "deflate"}

class UnreadBodyController < Amber::Controller::Base
  def ignore
    "ignored"
  end

  def held
    HELD_REQUEST_RUNS.add(1)
    "held"
  end

  def read_to_the_end
    request.body.try(&.gets_to_end)
    "read"
  end

  def answer_with_status
    response.respond_with_status(409)
    ""
  end

  def reset_the_response
    response.reset
    "reset"
  end

  def ask_for_keep_alive
    response.headers["Connection"] = "keep-alive"
    "kept"
  end

  def redirect
    redirect_to "/unread-body/elsewhere"
  end

  def raise_not_found
    raise Amber::Exceptions::RouteNotFound.new(request)
  end

  def raise_error
    raise "unread body spec"
  end

  def write_then_raise
    response.print "abandoned"
    raise "unread body spec"
  end
end

class UnreadBodyHaltController < Amber::Controller::Base
  before_action do
    all { halt!(403, "halted") }
  end

  def ignore
    "never"
  end
end

private class AnswerWithStatusPipe < Amber::Pipe::Base
  def call(context : HTTP::Server::Context)
    context.response.respond_with_status(:forbidden)
  end
end

# Answers without Amber's pipeline.
private class AnswerEveryRequestWithStatus
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    HELD_REQUEST_RUNS.add(1) if context.request.path == "/unread-body/held"
    context.response.respond_with_status(:conflict)
  end
end

private LIST_OF_ANSWERS = {
  "an action"                                 => "/unread-body/ignore",
  "an action that calls respond_with_status"  => "/unread-body/status",
  "an action that resets the response"        => "/unread-body/reset",
  "an action that asks for keep-alive"        => "/unread-body/keep",
  "a redirect"                                => "/unread-body/redirect",
  "a halted filter"                           => "/unread-body/halt",
  "a 404"                                     => "/unread-body/missing",
  "a rejected query string"                   => "/unread-body/ignore?" + (0..1_000).join("&") { |index| "q#{index}=1" },
  "a pipe that calls respond_with_status"     => "/unread-body/pipe",
  "an error page for a 404"                   => "/unread-body/error-page-404",
  "an error page for a 500"                   => "/unread-body/error-page-500",
  "an error page after a partly written body" => "/unread-body/error-page-partial",
  "the server's 500"                          => "/unread-body/error",
}

private def unread_body_pipeline : Amber::Pipe::Pipeline
  Amber::Server.router.draw :unread_body do
    post "/unread-body/ignore", UnreadBodyController, :ignore
    post "/unread-body/read", UnreadBodyController, :read_to_the_end
    post "/unread-body/status", UnreadBodyController, :answer_with_status
    post "/unread-body/reset", UnreadBodyController, :reset_the_response
    post "/unread-body/keep", UnreadBodyController, :ask_for_keep_alive
    post "/unread-body/redirect", UnreadBodyController, :redirect
    post "/unread-body/halt", UnreadBodyHaltController, :ignore
    post "/unread-body/error", UnreadBodyController, :raise_error
    get "/unread-body/held", UnreadBodyController, :held
  end
  Amber::Server.router.draw :unread_body_pipe do
    post "/unread-body/pipe", UnreadBodyController, :ignore
  end
  Amber::Server.router.draw :unread_body_error_page do
    post "/unread-body/error-page-404", UnreadBodyController, :raise_not_found
    post "/unread-body/error-page-500", UnreadBodyController, :raise_error
    post "/unread-body/error-page-partial", UnreadBodyController, :write_then_raise
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build(:unread_body) { }
  pipeline.build(:unread_body_pipe) { plug AnswerWithStatusPipe.new }
  pipeline.build(:unread_body_error_page) { plug Amber::Pipe::Error.new }
  pipeline.prepare_pipelines
  pipeline
end

# The socket route's own refusals, by the headers that bring each one about.
private LIST_OF_REFUSED_HANDSHAKES = {
  "a refused Origin" => {403, "Origin: http://elsewhere.example\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"},
  "no key"           => {400, "Sec-WebSocket-Version: 13\r\n"},
  "another version"  => {426, "Sec-WebSocket-Version: 12\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"},
}

private def with_server(handler : HTTP::Handler, timeouts : Amber::Server::ConnectionTimeouts, & : Int32 ->)
  server = Amber::Server::HTTPServerWithConnectionLimits.new(
    handler, Amber::Configuration::HTTP2Config.new, Amber::Server::ConnectionLimit.new(256), timeouts)
  address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
  spawn { server.listen }
  yield address.port
ensure
  server.try(&.close)
end

private def accepting_encoded_bodies(&)
  original = Amber.settings.params.accepts_encoded_request_bodies?
  Amber.settings.params.accepts_encoded_request_bodies = true
  yield
ensure
  Amber.settings.params.accepts_encoded_request_bodies = original || false
end

# A request whose body, as it lies on the connection once the server has built
# its reader, is `HELD_REQUEST`.
private def request_holding_a_request(method : String, target : String, coding : String, is_chunked : Bool, extra_header : String = "", connection : String = "keep-alive") : String
  body = coding == "gzip" ? GZIP_HEADER + HELD_REQUEST : HELD_REQUEST
  String.build do |io|
    io << method << ' ' << target << " HTTP/1.1\r\nHost: x\r\nConnection: " << connection << "\r\n" << extra_header
    io << "Content-Encoding: " << coding << "\r\n" unless coding == "identity"
    if is_chunked
      io << "Transfer-Encoding: chunked\r\n\r\n" << body.bytesize.to_s(16) << "\r\n" << body << "\r\n0\r\n\r\n"
    else
      io << "Content-Length: " << body.bytesize << "\r\n\r\n" << body
    end
  end
end

# Sends *request_text* and returns what came back, with whether the server
# closed the connection within two seconds.
private def exchange(port : Int32, request_text : String) : {String, Bool}
  socket = TCPSocket.new("127.0.0.1", port)
  socket.read_timeout = 2.seconds
  socket << request_text
  socket.flush
  received = IO::Memory.new
  has_server_closed = begin
    IO.copy(socket, received)
    true
  rescue IO::TimeoutError
    false
  rescue IO::Error
    true # reset: the server closed with bytes still unread
  end
  socket.close
  {received.to_s, has_server_closed}
end

private def expect_one_answer_and_a_close(port : Int32, request_text : String) : String
  HELD_REQUEST_RUNS.set(0)
  received, has_server_closed = exchange(port, request_text)
  HELD_REQUEST_RUNS.get.should eq 0
  received.scan("HTTP/1.1 ").size.should be <= 1
  has_server_closed.should be_true
  received
end

private DEADLINES_ON  = Amber::Server::ConnectionTimeouts.new(keep_alive: 150.seconds)
private DEADLINES_OFF = Amber::Server::ConnectionTimeouts.new(keep_alive: nil)

describe "an unread request body on a keep-alive connection" do
  {"on" => DEADLINES_ON, "off" => DEADLINES_OFF}.each do |state, timeouts|
    describe "with connection deadlines #{state}" do
      LIST_OF_ANSWERS.each do |answer, target|
        it "ends the connection after #{answer}, for every coding and framing" do
          accepting_encoded_bodies do
            with_server(unread_body_pipeline, timeouts) do |port|
              LIST_OF_CODINGS.each do |coding|
                {false, true}.each do |is_chunked|
                  expect_one_answer_and_a_close(port, request_holding_a_request("POST", target, coding, is_chunked))
                end
              end
            end
          end
        end
      end

      it "ends the connection after the 415 an encoded body gets by default" do
        with_server(unread_body_pipeline, timeouts) do |port|
          {"gzip", "deflate"}.each do |coding|
            {false, true}.each do |is_chunked|
              expect_one_answer_and_a_close(port, request_holding_a_request("POST", "/unread-body/ignore", coding, is_chunked))
            end
          end
        end
      end
    end
  end

  it "ends the connection when a handler other than Amber's pipeline answers" do
    with_server(AnswerEveryRequestWithStatus.new, DEADLINES_ON) do |port|
      LIST_OF_CODINGS.each do |coding|
        {false, true}.each do |is_chunked|
          expect_one_answer_and_a_close(port, request_holding_a_request("POST", "/", coding, is_chunked))
        end
      end
    end
  end
end

describe "a refused WebSocket handshake that carries a body" do
  {"on" => DEADLINES_ON, "off" => DEADLINES_OFF}.each do |state, timeouts|
    LIST_OF_REFUSED_HANDSHAKES.each do |reason, (status, headers)|
      it "ends the connection after #{reason}, with connection deadlines #{state}" do
        Amber::WebSockets::Server::Handler.new("/unread-body/socket") { }
        accepting_encoded_bodies do
          with_server(unread_body_pipeline, timeouts) do |port|
            LIST_OF_CODINGS.each do |coding|
              {false, true}.each do |is_chunked|
                received = expect_one_answer_and_a_close(port, request_holding_a_request(
                  "GET", "/unread-body/socket", coding, is_chunked, "Upgrade: websocket\r\n" + headers, "keep-alive, Upgrade"))
                # With deadlines on, every upgrade request with a body gets a
                # 400 before routing. A reset can take the answer.
                expected_status = timeouts == DEADLINES_ON ? 400 : status
                received.should start_with("HTTP/1.1 #{expected_status} ") unless received.empty?
              end
            end
          end
        end
      end
    end
  end
end

describe "a WebSocket upgrade request that carries a body" do
  {"on" => DEADLINES_ON, "off" => DEADLINES_OFF}.each do |state, timeouts|
    it "gets one answer and a close with connection deadlines #{state}, for every coding and framing" do
      {"GET", "POST"}.each do |method|
        LIST_OF_CODINGS.each do |coding|
          {false, true}.each do |is_chunked|
            with_server(unread_body_pipeline, timeouts) do |port|
              request_text = request_holding_a_request(method, "/unread-body/ignore", coding, is_chunked, "Upgrade: websocket\r\n")
              expect_one_answer_and_a_close(port, request_text)
              accepting_encoded_bodies { expect_one_answer_and_a_close(port, request_text) }
            end
          end
        end
      end
    end
  end

  it "is told that the connection closes" do
    with_server(unread_body_pipeline, DEADLINES_ON) do |port|
      received = expect_one_answer_and_a_close(port, request_holding_a_request("GET", "/", "identity", false, "Upgrade: websocket\r\n"))
      # A reset after the answer can take it from the client's buffer.
      unless received.empty?
        received.should start_with("HTTP/1.1 400 Bad Request\r\n")
        received.should contain("\r\nConnection: close\r\n")
        received.should end_with("\r\n\r\n400 Bad Request\n")
      end
    end
  end
end

# Crystal 1.22's parser refuses these itself; before that, Amber does, except
# that Crystal answers 400 to a `POST` or `PUT` whose `Transfer-Encoding` it
# builds no body for.
describe "a request whose body framing Crystal may misread" do
  {"on" => DEADLINES_ON, "off" => DEADLINES_OFF}.each do |state, timeouts|
    {"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"}.each do |method|
      it "gets one refusal and a close for #{method}, with connection deadlines #{state}" do
        as_one_chunk = "#{HELD_REQUEST.bytesize.to_s(16)}\r\n#{HELD_REQUEST}\r\n0\r\n\r\n"
        list_of_framings = [
          "Transfer-Encoding: chunked, chunked", "Transfer-Encoding: gzip",
          "Transfer-Encoding: gzip, chunked", "Transfer-Encoding: identity", "Transfer-Encoding:",
          "Transfer-Encoding: chunked\r\nTransfer-Encoding: chunked", "Transfer-Encoding : chunked",
          "Content-Length : #{HELD_REQUEST.bytesize}", "Content-Length\t: #{HELD_REQUEST.bytesize}",
          " Content-Length: #{HELD_REQUEST.bytesize}",
        ]
        # From Crystal 1.22 Amber reads `Chunked` as chunked (decision 0044,
        # spec/amber/server/rfc_9112_spec.cr); before that it is refused.
        {% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
          list_of_framings << "Transfer-Encoding: Chunked"
        {% end %}
        with_server(unread_body_pipeline, timeouts) do |port|
          list_of_framings.each do |framing|
            {"", "Upgrade: websocket\r\n"}.each do |extra_header|
              {HELD_REQUEST, as_one_chunk}.each do |body|
                received = expect_one_answer_and_a_close(port, "#{method} /unread-body/ignore HTTP/1.1\r\nHost: x\r\n" \
                                                               "Connection: keep-alive\r\n#{extra_header}#{framing}\r\n\r\n#{body}")
                # A reset after the answer can take it from the client's buffer.
                received.should match(/\AHTTP\/1\.1 (400|501) /) unless received.empty?
              end
            end
          end
        end
      end
    end
  end
end

# RFC 9112 §6.1: an HTTP/1.0 request with Transfer-Encoding has faulty
# framing. Amber's request loop refuses it from Crystal 1.22 and the
# misread-framing check before that (#2117, decision 0054), so this runs on
# every compiler CI uses.
#
# Before Crystal 1.22, when the parser builds no body (any coding but exactly
# `chunked`), `HTTP::Request#body=(nil)` adds `Content-Length: 0` to a POST or
# PUT, and the stdlib request processor refuses Content-Length together with
# Transfer-Encoding with a bare 400 and closes before Amber sees the request,
# so that answer has no `Connection: close` field. A GET reaches Amber's
# refusal on every version.
{% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
  private STDLIB_REFUSES_A_BODILESS_POST_OR_PUT = true
{% else %}
  private STDLIB_REFUSES_A_BODILESS_POST_OR_PUT = false
{% end %}

describe "an HTTP/1.0 request with Transfer-Encoding" do
  {"on" => DEADLINES_ON, "off" => DEADLINES_OFF}.each do |state, timeouts|
    {"chunked", "gzip", "Chunked"}.each do |coding|
      {"POST", "PUT", "GET"}.each do |method|
        it "gets exactly 400 and a close for a #{method} with #{coding.inspect}, with connection deadlines #{state}" do
          with_server(unread_body_pipeline, timeouts) do |port|
            HELD_REQUEST_RUNS.set(0)
            # Nothing follows the head, so no unread byte can reset the answer away.
            received, has_server_closed = exchange(port, "#{method} /unread-body/ignore HTTP/1.0\r\nHost: x\r\n" \
                                                         "Connection: keep-alive\r\nTransfer-Encoding: #{coding}\r\n\r\n")
            has_server_closed.should be_true
            received.should match(/\AHTTP\/1\.[01] 400 Bad Request\r\n/)
            unless STDLIB_REFUSES_A_BODILESS_POST_OR_PUT && method.in?("POST", "PUT") && coding != "chunked"
              received.should contain("\r\nConnection: close\r\n")
            end
            received.scan(/HTTP\/1\.[01] /).size.should eq 1
          end
        end
      end

      it "never runs a request held in its body for #{coding.inspect}, with connection deadlines #{state}" do
        with_server(unread_body_pipeline, timeouts) do |port|
          HELD_REQUEST_RUNS.set(0)
          body = coding == "gzip" ? HELD_REQUEST : "#{HELD_REQUEST.bytesize.to_s(16)}\r\n#{HELD_REQUEST}\r\n0\r\n\r\n"
          received, has_server_closed = exchange(port, "POST /unread-body/ignore HTTP/1.0\r\nHost: x\r\n" \
                                                       "Connection: keep-alive\r\nTransfer-Encoding: #{coding}\r\n\r\n#{body}#{HELD_REQUEST}")
          has_server_closed.should be_true
          HELD_REQUEST_RUNS.get.should eq 0
          # A reset after the answer can take it from the client's buffer.
          received.should match(/\AHTTP\/1\.[01] 400 Bad Request\r\n/) unless received.empty?
          received.scan(/HTTP\/1\.[01] /).size.should be <= 1
        end
      end
    end

    it "keeps serving an HTTP/1.0 request framed by Content-Length, with connection deadlines #{state}" do
      with_server(unread_body_pipeline, timeouts) do |port|
        HELD_REQUEST_RUNS.set(0)
        received, _ = exchange(port, "POST /unread-body/read HTTP/1.0\r\nHost: x\r\nConnection: keep-alive\r\n" \
                                     "Content-Length: 3\r\n\r\nabc#{HELD_REQUEST}")
        HELD_REQUEST_RUNS.get.should eq 1
        received.should start_with("HTTP/1.0 200 OK\r\n")
      end
    end
  end
end

describe "a chunked body that the action reads to its end" do
  {"on" => DEADLINES_ON, "off" => DEADLINES_OFF}.each do |state, timeouts|
    it "ends the connection after an invalid trailer, with connection deadlines #{state}" do
      with_server(unread_body_pipeline, timeouts) do |port|
        {"", "Content-Type: application/x-www-form-urlencoded\r\n"}.each do |extra_header|
          expect_one_answer_and_a_close(port, "POST /unread-body/read HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n#{extra_header}" \
                                              "Transfer-Encoding: chunked\r\n\r\n3\r\na=1\r\n0\r\nX: \u0001\r\n#{HELD_REQUEST}")
        end
      end
    end

    # From Crystal 1.22 a chunked coding named in any letter case frames the
    # body (decision 0044): the action reads it and the connection serves
    # the request after it.
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      {"Chunked", "CHUNKED"}.each do |coding|
        it "reads a #{coding} body to its end and keeps the connection, with connection deadlines #{state}" do
          with_server(unread_body_pipeline, timeouts) do |port|
            HELD_REQUEST_RUNS.set(0)
            received, _ = exchange(port, "POST /unread-body/read HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n" \
                                         "Transfer-Encoding: #{coding}\r\n\r\n3\r\na=1\r\n0\r\n\r\n" + HELD_REQUEST.sub("keep-alive", "close"))
            received.scan("HTTP/1.1 200 ").size.should eq 2
            received.should contain "read"
            HELD_REQUEST_RUNS.get.should eq 1
          end
        end
      end
    {% end %}

    it "keeps the connection after a valid trailer, with connection deadlines #{state}" do
      with_server(unread_body_pipeline, timeouts) do |port|
        HELD_REQUEST_RUNS.set(0)
        received, _ = exchange(port, "POST /unread-body/read HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n" \
                                     "Transfer-Encoding: chunked\r\n\r\n3\r\na=1\r\n0\r\nX: 1\r\n\r\n" + HELD_REQUEST.sub("keep-alive", "close"))
        received.scan("HTTP/1.1 200 ").size.should eq 2
        HELD_REQUEST_RUNS.get.should eq 1
      end
    end
  end
end

# A GET reaches Amber's framing decision on both sides of the Crystal 1.22
# parser change. Sending only the head makes the exact answer observable.
describe "HTTP/1.1 transfer coding across request field lines" do
  {"on" => DEADLINES_ON, "off" => DEADLINES_OFF}.each do |state, timeouts|
    {
      {"gzip", "400 Bad Request"},
      {"gzip, chunked", "501 Not Implemented"},
      {"gzip\r\nTransfer-Encoding: chunked", "501 Not Implemented"},
      {"chunked\r\nTransfer-Encoding:", "400 Bad Request"},
      {"\r\nTransfer-Encoding: chunked", "400 Bad Request"},
      {"ext;a=\"x\r\nTransfer-Encoding: \", chunked", "400 Bad Request"},
    }.each do |value, status|
      it "answers #{value.inspect} with #{status} and closes with deadlines #{state}" do
        with_server(unread_body_pipeline, timeouts) do |port|
          raw = "GET /unread-body/ignore HTTP/1.1\r\nHost: x\r\nTransfer-Encoding:#{value}\r\n\r\n"
          received, has_server_closed = exchange(port, raw)
          has_server_closed.should be_true
          received.should start_with "HTTP/1.1 #{status}\r\n"
          received.should contain "\r\nConnection: close\r\n"
        end
      end
    end
  end
end
