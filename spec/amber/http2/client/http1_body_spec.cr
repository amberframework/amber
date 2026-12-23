require "../../../spec_helper"

# `HTTP1Body` keeps the error of its first failed read: every later read
# raises that same error, the session closes, and `#read_to_its_end?` answers
# false so the client never keeps the connection.

# Opens a loopback connection and yields an `HTTP1Body` over it that reads
# *chunked_body* as stdlib's chunked reader does.
private def with_http1_body(chunked_body : String, & : Amber::HTTP2::Client::HTTP1Body, Amber::HTTP2::Client::HTTP1Session ->) : Nil
  server = TCPServer.new("127.0.0.1", 0)
  socket = Amber::HTTP2::Client::UpstreamSocket.new("127.0.0.1", server.local_address.port)
  peer = server.accept
  session = Amber::HTTP2::Client::HTTP1Session.new(socket, socket, 0, 1.second)
  begin
    yield Amber::HTTP2::Client::HTTP1Body.new(session, HTTP::ChunkedContent.new(IO::Memory.new(chunked_body))), session
  ensure
    session.close
    peer.close
    server.close
  end
end

private VALID_CHUNKED_BODY   = "3\r\nabc\r\n0\r\n\r\n"
private MALFORMED_CHUNK_SIZE = "zz\r\nabc\r\n0\r\n\r\n"
private MALFORMED_BODY_ERROR = "The HTTP/1.1 connection failed while its response body was read: Invalid HTTP chunked content: invalid chunk line"

describe Amber::HTTP2::Client::HTTP1Body do
  describe "#read" do
    it "reads a chunked body" do
      with_http1_body(VALID_CHUNKED_BODY) do |body, session|
        body.gets_to_end.should eq "abc"
        session.usable?.should be_true
      end
    end

    context "at the boundary: a valid body read to its end" do
      it "reads 0 bytes at the end and keeps the session" do
        with_http1_body(VALID_CHUNKED_BODY) do |body, session|
          body.gets_to_end
          body.read(Bytes.new(4)).should eq 0
          session.usable?.should be_true
        end
      end
    end

    context "just past the boundary: a malformed chunk size" do
      it "raises the first read's error again on the next read and closes the session" do
        with_http1_body(MALFORMED_CHUNK_SIZE) do |body, session|
          first_error = expect_raises(Amber::HTTP2::Client::ConnectionLostError, MALFORMED_BODY_ERROR) { body.read(Bytes.new(4)) }
          second_error = expect_raises(Amber::HTTP2::Client::ConnectionLostError, MALFORMED_BODY_ERROR) { body.read(Bytes.new(4)) }
          second_error.should be(first_error)
          session.usable?.should be_false
        end
      end
    end
  end

  describe "#read_to_its_end?" do
    it "is true for a chunked body the caller read to its end" do
      with_http1_body(VALID_CHUNKED_BODY) do |body, _|
        body.gets_to_end
        body.read_to_its_end?.should be_true
      end
    end

    context "at the boundary: a body whose last chunk is still unread" do
      it "reads the terminating chunk itself and is true" do
        with_http1_body(VALID_CHUNKED_BODY) do |body, _|
          body.read(Bytes.new(3)).should eq 3
          body.read_to_its_end?.should be_true
        end
      end
    end

    context "just past the boundary: a body whose read failed" do
      it "is false, and the failed read's error is raised on the next read" do
        with_http1_body(MALFORMED_CHUNK_SIZE) do |body, _|
          first_error = expect_raises(Amber::HTTP2::Client::ConnectionLostError, MALFORMED_BODY_ERROR) { body.read(Bytes.new(4)) }
          body.read_to_its_end?.should be_false
          expect_raises(Amber::HTTP2::Client::ConnectionLostError, MALFORMED_BODY_ERROR) { body.read(Bytes.new(4)) }.should be(first_error)
        end
      end
    end
  end
end
