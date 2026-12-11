require "../../spec_helper"

# `RequestBodyWithDeadline` keeps the error of the first failed read: every
# later read, peek or skip raises that same error, and `#read_failed?` tells
# the server to close the connection after the response.

# A body under a deadline that has not expired, reading *chunked_body* as
# stdlib's chunked reader does.
private def body_with_deadline(chunked_body : String) : Amber::Server::RequestBodyWithDeadline
  reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(request_body: 1.hour))
  connection = IO::Memory.new
  deadline = reaper.register(connection, connection)
  deadline.start_handling_request
  Amber::Server::RequestBodyWithDeadline.new(HTTP::ChunkedContent.new(IO::Memory.new(chunked_body)), deadline)
end

private VALID_CHUNKED_BODY       = "3\r\nabc\r\n0\r\n\r\n"
private MALFORMED_CHUNK_SIZE     = "zz\r\nabc\r\n0\r\n\r\n"
private INVALID_CHUNK_LINE_ERROR = "Invalid HTTP chunked content: invalid chunk line"

describe Amber::Server::RequestBodyWithDeadline do
  describe "#read" do
    it "reads a chunked body" do
      body = body_with_deadline(VALID_CHUNKED_BODY)
      body.gets_to_end.should eq "abc"
      body.read_failed?.should be_false
    end

    context "at the boundary: a valid body read to its end" do
      it "reads 0 bytes at the end and has not failed" do
        body = body_with_deadline(VALID_CHUNKED_BODY)
        body.gets_to_end
        body.read(Bytes.new(4)).should eq 0
        body.read_failed?.should be_false
      end
    end

    context "just past the boundary: a malformed chunk size" do
      it "raises the first read's error again on the next read" do
        body = body_with_deadline(MALFORMED_CHUNK_SIZE)
        first_error = expect_raises(IO::Error, INVALID_CHUNK_LINE_ERROR) { body.read(Bytes.new(4)) }
        second_error = expect_raises(IO::Error, INVALID_CHUNK_LINE_ERROR) { body.read(Bytes.new(4)) }
        second_error.should be(first_error)
        # A failed body stays failed, even for a read into an empty buffer.
        expect_raises(IO::Error, INVALID_CHUNK_LINE_ERROR) { body.read(Bytes.empty) }.should be(first_error)
        body.read_failed?.should be_true
      end
    end
  end

  describe "#peek" do
    it "peeks at the first chunk" do
      body = body_with_deadline(VALID_CHUNKED_BODY)
      body.peek.try { |bytes| String.new(bytes) }.should eq "abc"
    end

    context "at the boundary: a valid body read to its end" do
      it "peeks no bytes at the end and has not failed" do
        body = body_with_deadline(VALID_CHUNKED_BODY)
        body.gets_to_end
        body.peek.try(&.empty?).should_not be_false
        body.read_failed?.should be_false
      end
    end

    context "just past the boundary: a malformed chunk size" do
      it "raises the first peek's error again on the next peek and on a read" do
        body = body_with_deadline(MALFORMED_CHUNK_SIZE)
        first_error = expect_raises(IO::Error, INVALID_CHUNK_LINE_ERROR) { body.peek }
        expect_raises(IO::Error, INVALID_CHUNK_LINE_ERROR) { body.peek }.should be(first_error)
        expect_raises(IO::Error, INVALID_CHUNK_LINE_ERROR) { body.read(Bytes.new(4)) }.should be(first_error)
        body.read_failed?.should be_true
      end
    end
  end

  describe "#skip" do
    it "skips bytes of the body" do
      body = body_with_deadline(VALID_CHUNKED_BODY)
      body.skip(2)
      body.gets_to_end.should eq "c"
    end

    context "at the boundary: skipping exactly the whole body" do
      it "skips every byte and has not failed" do
        body = body_with_deadline(VALID_CHUNKED_BODY)
        body.skip(3)
        body.gets_to_end.should eq ""
        body.read_failed?.should be_false
      end
    end

    context "just past the boundary: a malformed chunk size" do
      it "raises the first skip's error again on the next skip" do
        body = body_with_deadline(MALFORMED_CHUNK_SIZE)
        first_error = expect_raises(IO::Error, INVALID_CHUNK_LINE_ERROR) { body.skip(1) }
        expect_raises(IO::Error, INVALID_CHUNK_LINE_ERROR) { body.skip(1) }.should be(first_error)
        body.read_failed?.should be_true
      end
    end
  end
end
