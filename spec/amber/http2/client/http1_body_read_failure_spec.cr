require "../../../spec_helper"

# An HTTP/1.1 response body whose read failed stays failed: every later read
# raises the same error again, and the client closes the connection instead
# of keeping it for the next request. A valid chunked body is read in full
# and the connection is kept.

# A raw HTTP/1.1 server: the first connection answers its first request with
# a chunked response whose body is *chunked_body*, then closes when
# *closes_after_body*; every later request, on any connection, gets "ok".
private class ChunkedResponseServer
  getter accepted_count = Atomic(Int32).new(0)

  @server : TCPServer

  def initialize(@chunked_body : String, @closes_after_body : Bool = false)
    @server = TCPServer.new("127.0.0.1", 0)
    spawn(name: "http1 body read failure spec server") { accept_connections }
  end

  def port : Int32
    @server.local_address.port
  end

  def close : Nil
    @server.close
  end

  private def accept_connections : Nil
    while socket = @server.accept?
      index = @accepted_count.add(1)
      spawn(name: "http1 body read failure spec connection") { answer(socket, index) }
    end
  rescue IO::Error
    # The spec closed the server.
  end

  private def answer(socket : TCPSocket, index : Int32) : Nil
    is_first_answer = index == 0
    while HTTP::Request.from_io(socket).is_a?(HTTP::Request)
      if is_first_answer
        socket << "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n#{@chunked_body}"
        socket.flush
        return if @closes_after_body
        is_first_answer = false
      else
        socket << "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
        socket.flush
      end
    end
  rescue IO::Error
  ensure
    socket.close
  end
end

# Reads the first response's body twice and returns both errors (nil for a
# read that did not raise) with the first read's text, then the body of a
# second request.
private def read_twice_then_request_again(server : ChunkedResponseServer) : {Exception?, Exception?, String, String}
  client = Amber::HTTP2::Client.new("127.0.0.1", server.port)
  first_error = nil
  second_error = nil
  text = ""
  client.get("/") do |response|
    begin
      text = response.body_io.gets_to_end
    rescue error
      first_error = error
      begin
        response.body_io.gets_to_end
      rescue again
        second_error = again
      end
    end
  end
  next_body = client.get("/").body
  {first_error, second_error, text, next_body}
ensure
  client.try(&.close)
end

# A trailer value with a control character. Crystal 1.22.3 and later refuse
# it with `ArgumentError`, which the client reports as a malformed response;
# the strict reader Amber brings to the versions before it refuses it with
# `IO::Error`, which the client reports as a lost connection.
{% if compare_versions(Crystal::VERSION, "1.22.3") >= 0 %}
  private INVALID_TRAILER_ERROR   = Amber::HTTP2::Client::InvalidResponseError
  private INVALID_TRAILER_MESSAGE = "The HTTP/1.1 response body is malformed: Header content contains invalid character '\\u0001'"
{% else %}
  private INVALID_TRAILER_ERROR   = Amber::HTTP2::Client::ConnectionLostError
  private INVALID_TRAILER_MESSAGE = "The HTTP/1.1 connection failed while its response body was read: Invalid HTTP chunked content: invalid trailer"
{% end %}

describe "Amber::HTTP2::Client HTTP/1.1 response body whose read fails" do
  describe "at the boundary: a valid chunked body" do
    it "reads every chunk and keeps the connection for the next request" do
      server = ChunkedResponseServer.new("3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n")
      begin
        first_error, _, text, next_body = read_twice_then_request_again(server)
        first_error.should be_nil
        text.should eq "abcde"
        next_body.should eq "ok"
        server.accepted_count.get.should eq 1
      ensure
        server.close
      end
    end

    it "reads a valid final chunk with a trailer and keeps the connection for the next request" do
      server = ChunkedResponseServer.new("3\r\nabc\r\n0\r\nX-Checksum: 1\r\n\r\n")
      begin
        first_error, _, text, next_body = read_twice_then_request_again(server)
        first_error.should be_nil
        text.should eq "abc"
        next_body.should eq "ok"
        server.accepted_count.get.should eq 1
      ensure
        server.close
      end
    end
  end

  {
    "a malformed chunk size"                        => {"zz\r\nabc\r\n0\r\n\r\n", false, Amber::HTTP2::Client::ConnectionLostError, "The HTTP/1.1 connection failed while its response body was read: Invalid HTTP chunked content: invalid chunk line"},
    "chunk data with no CRLF after it"              => {"3\r\nabcXY0\r\n\r\n", false, Amber::HTTP2::Client::ConnectionLostError, "The HTTP/1.1 connection failed while its response body was read: Invalid HTTP chunked content: expected CRLF"},
    "a final chunk cut off before its closing CRLF" => {"3\r\nabc\r\n0\r\n", true, Amber::HTTP2::Client::ConnectionLostError, "The HTTP/1.1 connection failed while its response body was read: End of file reached"},
    "a trailer value with a control character"      => {"3\r\nabc\r\n0\r\nX-Checksum: 1\u00012\r\n\r\n", false, INVALID_TRAILER_ERROR, INVALID_TRAILER_MESSAGE},
  }.each do |reason, (chunked_body, closes_after_body, error_class, message)|
    describe "just past the boundary: #{reason}" do
      it "raises the same error on the read after the failed one, and opens a new connection for the next request" do
        server = ChunkedResponseServer.new(chunked_body, closes_after_body)
        begin
          first_error, second_error, _, next_body = read_twice_then_request_again(server)
          first_error.class.should eq error_class
          first_error.try(&.message).should eq message
          second_error.should be(first_error)
          next_body.should eq "ok"
          server.accepted_count.get.should eq 2
        ensure
          server.close
        end
      end
    end
  end
end
