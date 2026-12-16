require "../../spec_helper"

# Bytes allocated per request head read by the server, against a ceiling.
#
# RFC 9112 section 5 sets no size limit on a request's field lines. The
# server passes `HTTP::MAX_HEADERS_SIZE` (16,384) to Crystal's parser as
# `max_headers_size`, counting every field line with its CRLF, and answers
# one byte more with 431 before any handler runs. The parser reads through
# `Amber::Server::RequestHeadIO` (`src/amber/server/request_head_io.cr`),
# which checks each line as it is read.
# Each ceiling is the highest value measured over 50 runs on the Mac Studio
# on 2026-12-15, on crystal-alpha 1.22.3 and on Crystal 1.22.1, whichever
# was higher, plus 25 to 40 percent, rounded up to a multiple of 1 KiB
# (docs/decisions/0004-allocation-ceilings-are-measured-plus-a-quarter.md).
# Each head is followed by 64 KiB the server must leave unread: further
# field lines after the refused head, bytes past the end of a
# `Connection: close` request after the accepted one. A reader that takes in
# all it can see before it checks the limit allocates for those bytes too
# and fails its ceiling.

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  # Measured ranges: crystal-alpha 1.22.3 first, Crystal 1.22.1 second.
  private REQUEST_HEAD_LIMIT_CEILING   = 65_536_u64 # 51,811 to 52,069; 51,676 to 51,830
  private REQUEST_HEAD_REFUSED_CEILING = 65_536_u64 # 51,640 to 52,133; 51,648 to 51,873

  private REFUSED_RESPONSE = "HTTP/1.1 431 Request Header Fields Too Large\r\nContent-Type: text/plain\r\n" \
                             "Content-Length: 36\r\nConnection: close\r\n\r\n431 Request Header Fields Too Large\n"

  # The field line every head starts with: 9 bytes with its CRLF.
  private HOST_FIELD = "Host: x\r\n"

  # The opening of the padded field line, up to where its value starts.
  private PADDED_FIELD_OPENING = "X: "

  # The field line that ends the connection after the accepted request, so
  # the bytes after its head stay unread: 19 bytes with its CRLF.
  private CLOSE_FIELD = "Connection: close\r\n"

  # 64 KiB after a head: further field lines after a refused head, unread
  # bytes after the accepted one.
  private TRAILING_FIELDS = "Y: #{"b" * 1_019}\r\n" * 64

  # A GET request whose field lines take *field_bytesize* bytes, each CRLF
  # included: *leading_fields* and one padded field.
  private def request_head_with_fields_of(field_bytesize : UInt16, leading_fields : String = HOST_FIELD) : String
    value = "a" * (field_bytesize - leading_fields.bytesize - PADDED_FIELD_OPENING.bytesize - "\r\n".bytesize)
    "GET / HTTP/1.1\r\n#{leading_fields}#{PADDED_FIELD_OPENING}#{value}\r\n"
  end

  # Serves *raw* through the server's HTTP/1 request loop and returns the
  # bytes written back and the number of handler calls.
  private def serve_head(raw : String) : {String, UInt8}
    output = IO::Memory.new
    calls = 0_u8
    Amber::Server::RequestLoop.new { calls += 1_u8 }.process(IO::Memory.new(raw), output)
    {output.to_s, calls}
  end

  private def field_limit : UInt16
    HTTP::MAX_HEADERS_SIZE.to_u16
  end

  describe "Request head allocation ceilings" do
    context "at the boundary: field lines of max_headers_size bytes, each CRLF included, then 64 KiB left unread" do
      it "is served within its ceiling" do
        head = request_head_with_fields_of(field_limit, HOST_FIELD + CLOSE_FIELD) + "\r\n"
        head.bytesize.should eq "GET / HTTP/1.1\r\n".bytesize + field_limit + "\r\n".bytesize
        raw = head + TRAILING_FIELDS
        written, calls = serve_head(raw)
        calls.should eq 1
        written.should eq "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"

        expect_allocation_under(REQUEST_HEAD_LIMIT_CEILING, "request head, #{field_limit} field bytes") do
          serve_head(raw)
        end
      end
    end

    context "just past the boundary: one byte longer, then 64 KiB more field lines" do
      it "is refused with 431 within its ceiling" do
        raw = request_head_with_fields_of(field_limit + 1) + TRAILING_FIELDS + "\r\n"
        written, calls = serve_head(raw)
        calls.should eq 0
        written.should eq REFUSED_RESPONSE

        expect_allocation_under(REQUEST_HEAD_REFUSED_CEILING, "request head, #{field_limit + 1} field bytes refused") do
          serve_head(raw)
        end
      end
    end
  end
{% end %}
