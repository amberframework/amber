require "../../spec_helper"

# Bytes allocated per request by the router, against a ceiling.
#
# RFC 9112 section 3 asks a server to accept request lines of at least 8,000
# octets and lets it answer a longer line than it accepts with 414.
# Crystal's `HTTP::Request.from_io` accepts a line of up to
# `HTTP::MAX_REQUEST_LINE_SIZE` (8,192) bytes, counted up to the line feed,
# so the carriage return is counted and the line feed is not. The RFC sets
# no allocation figure, so each ceiling is the highest value measured
# over 50 runs on 2026-12-10, plus 25 to 40 percent, rounded up
# (docs/decisions/0004-allocation-ceilings-are-measured-plus-a-quarter.md).

private ROUTER_MATCH_CEILING      =    256_u64 # measured 187 to 199
private ROUTER_AT_LIMIT_CEILING   = 22_528_u64 # measured 16,984 to 17,541
private ROUTER_PAST_LIMIT_CEILING =    144_u64 # measured 89 to 109

private def notes_router : Amber::Router::Router
  router = Amber::Router::Router.new
  router.draw :web do
    resources "/notes", HelloController
  end
  router
end

# The bytes of a GET request whose request line, carriage return included,
# is *line_bytesize* bytes long: the length `HTTP::Request.from_io`
# compares with `HTTP::MAX_REQUEST_LINE_SIZE`.
private def request_bytes_with_line_of(line_bytesize : Int32) : String
  prefix = "GET /notes/"
  suffix = " HTTP/1.1\r"
  padding = "a" * (line_bytesize - prefix.bytesize - suffix.bytesize)
  "#{prefix}#{padding}#{suffix}\nHost: example.com\r\n\r\n"
end

# Parses *bytes* as the server does and matches the request when it parses.
private def parse_and_match(router : Amber::Router::Router, bytes : String) : HTTP::Request | HTTP::Status | Nil
  parsed = HTTP::Request.from_io(IO::Memory.new(bytes))
  router.match_by_request(parsed).found?.should be_true if parsed.is_a?(HTTP::Request)
  parsed
end

describe "Router allocation ceilings" do
  describe "Amber::Router::Router#match_by_request" do
    it "matches GET /notes/42 within its ceiling" do
      router = notes_router
      request = HTTP::Request.new("GET", "/notes/42")

      expect_allocation_under(ROUTER_MATCH_CEILING, "router match GET /notes/42", calls: 1_000) do
        router.match_by_request(request).found?.should be_true
      end
    end
  end

  describe "a request line parsed and matched" do
    context "at the boundary: the longest request line, HTTP::MAX_REQUEST_LINE_SIZE bytes" do
      it "parses, matches and stays within its ceiling" do
        router = notes_router
        bytes = request_bytes_with_line_of(HTTP::MAX_REQUEST_LINE_SIZE)
        parse_and_match(router, bytes).should be_a(HTTP::Request)

        expect_allocation_under(ROUTER_AT_LIMIT_CEILING, "router parse and match, #{HTTP::MAX_REQUEST_LINE_SIZE}-byte request line") do
          parse_and_match(router, bytes)
        end
      end
    end

    context "just past the boundary: a request line of HTTP::MAX_REQUEST_LINE_SIZE + 1 bytes" do
      it "is answered 414 URI Too Long before it allocates past its ceiling" do
        router = notes_router
        bytes = request_bytes_with_line_of(HTTP::MAX_REQUEST_LINE_SIZE + 1)
        parse_and_match(router, bytes).should eq HTTP::Status::URI_TOO_LONG

        expect_allocation_under(ROUTER_PAST_LIMIT_CEILING, "router parse, #{HTTP::MAX_REQUEST_LINE_SIZE + 1}-byte request line refused", calls: 1_000) do
          parse_and_match(router, bytes)
        end
      end
    end

    context "at the boundary: the shortest request line, GET / HTTP/1.1" do
      it "parses and matches" do
        router = Amber::Router::Router.new
        router.draw :web do
          get "/", HelloController, :index
        end
        parse_and_match(router, "GET / HTTP/1.1\r\nHost: example.com\r\n\r\n").should be_a(HTTP::Request)
      end
    end

    context "just past the boundary: a request line with no request target, GET HTTP/1.1" do
      it "is answered 400 Bad Request" do
        parse_and_match(notes_router, "GET HTTP/1.1\r\nHost: example.com\r\n\r\n").should eq HTTP::Status::BAD_REQUEST
      end
    end
  end
end
