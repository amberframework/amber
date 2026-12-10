require "../../spec_helper"

# Parses *raw* (with "\n" line ends) as Amber's request loop does.
private def parse_request(raw : String) : HTTP::Request
  request = HTTP::Request.from_io(IO::Memory.new(raw.gsub("\n", "\r\n")))
  raise "the request did not parse: #{request.inspect}" unless request.is_a?(HTTP::Request)
  request
end

describe "HTTP header names (RFC 9110 section 5.1)" do
  describe "at the boundary: names that differ only in ASCII letter case" do
    it "reads them as one field" do
      request = parse_request("GET / HTTP/1.1\nHost: x\nx-forwarded-for: 203.0.113.66\nX-FORWARDED-FOR: 198.51.100.7\n\n")
      request.headers.get("X-Forwarded-For").should eq ["203.0.113.66", "198.51.100.7"]
    end
  end

  describe "just past the boundary: names that differ by `_` and `-`" do
    it "keeps X_Forwarded_For and X-Forwarded-For as two fields" do
      request = parse_request("GET / HTTP/1.1\nHost: x\nX_Forwarded_For: 203.0.113.66\nX-Forwarded-For: 198.51.100.7\n\n")
      request.headers.get("X-Forwarded-For").should eq ["198.51.100.7"]
      request.headers.get("X_Forwarded_For").should eq ["203.0.113.66"]
      request.headers.size.should eq 3
    end

    it "does not frame a body by Content_Length" do
      request = parse_request("POST / HTTP/1.1\nHost: x\nContent_Length: 5\n\nhello")
      request.headers["Content-Length"]?.should be_nil
      request.headers["Content_Length"].should eq "5"
      request.body.should be_nil
    end

    it "does not frame a body by Transfer_Encoding" do
      request = parse_request("POST / HTTP/1.1\nHost: x\nTransfer_Encoding: chunked\n\n5\nhello\n0\n\n")
      request.headers["Transfer-Encoding"]?.should be_nil
      request.headers["Transfer_Encoding"].should eq "chunked"
      request.body.should be_nil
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
