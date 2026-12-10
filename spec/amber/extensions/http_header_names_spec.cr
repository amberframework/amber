require "../../spec_helper"

# Parses *raw* (with "\n" line ends) as Amber's request loop does.
private def parse_request(raw : String) : HTTP::Request
  parse_request_and_rest(raw)[0]
end

# Parses *raw* as `parse_request` does and returns the request with the
# bytes the parser left unread on the connection.
private def parse_request_and_rest(raw : String) : {HTTP::Request, String}
  io = IO::Memory.new(raw.gsub("\n", "\r\n"))
  request = HTTP::Request.from_io(io)
  raise "the request did not parse: #{request.inspect}" unless request.is_a?(HTTP::Request)
  {request, io.gets_to_end}
end

describe "HTTP header names (RFC 9110 section 5.1)" do
  context "at the boundary: names that differ only in ASCII letter case" do
    it "reads them as one field" do
      request = parse_request("GET / HTTP/1.1\nHost: x\nx-forwarded-for: 203.0.113.66\nX-FORWARDED-FOR: 198.51.100.7\n\n")
      request.headers.get("X-Forwarded-For").should eq ["203.0.113.66", "198.51.100.7"]
    end
  end

  context "just past the boundary: names that differ by `_` and `-`" do
    it "keeps X_Forwarded_For and X-Forwarded-For as two fields" do
      request = parse_request("GET / HTTP/1.1\nHost: x\nX_Forwarded_For: 203.0.113.66\nX-Forwarded-For: 198.51.100.7\n\n")
      request.headers.get("X-Forwarded-For").should eq ["198.51.100.7"]
      request.headers.get("X_Forwarded_For").should eq ["203.0.113.66"]
      request.headers.size.should eq 3
    end

    # Crystal 1.20 and 1.21 give every bodiless POST or PUT a
    # `Content-Length: 0` when they build the request, so the framing is
    # checked by the length it states and the bytes left on the connection.
    it "does not frame a body by Content_Length" do
      request, rest = parse_request_and_rest("POST / HTTP/1.1\nHost: x\nContent_Length: 5\n\nhello")
      request.headers["Content_Length"].should eq "5"
      (request.content_length || 0).should eq 0
      request.body.should be_nil
      rest.should eq "hello"
    end

    it "does not frame a body by Transfer_Encoding" do
      request, rest = parse_request_and_rest("POST / HTTP/1.1\nHost: x\nTransfer_Encoding: chunked\n\n5\nhello\n0\n\n")
      request.headers["Transfer-Encoding"]?.should be_nil
      request.headers["Transfer_Encoding"].should eq "chunked"
      request.body.should be_nil
      rest.should eq "5\r\nhello\r\n0\r\n\r\n"
    end

    it "keeps the two names apart in a response's headers" do
      headers = HTTP::Headers.new
      headers["X-Request-Id"] = "hyphen"
      headers["X_Request_Id"] = "underscore"
      headers["x-request-id"].should eq "hyphen"
      headers["x_request_id"].should eq "underscore"
      headers.size.should eq 2
    end
  end
end
