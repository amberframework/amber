require "../../spec_helper"

# Bytes allocated per HTTP/1.1 response head read by the client, against a
# ceiling.
#
# RFC 9112 section 4 sets no size limit on a status line. The client,
# `HTTP1Session#read_final_response_head` in
# `src/amber/http2/client/http1_session.cr`, reads it with
# `IO#gets(4096, chomp: true)`: at most 4,096 bytes, CRLF included.
# Each ceiling is the highest value measured over 50 runs on the Mac Studio
# on 2026-12-15, on crystal-alpha 1.22.3 and on Crystal 1.22.1, whichever
# was higher, plus 25 to 40 percent, rounded up to a multiple of 1 KiB
# (docs/decisions/0004-allocation-ceilings-are-measured-plus-a-quarter.md).
# Each head is followed by 64 KiB (a body, or more header fields), so a
# reader that takes in all it can see before it checks the limit allocates
# for those bytes too and fails its ceiling.
#
# A status line one byte longer is not refused today: the read stops at
# 4,096 bytes, on the line's CR, and the LF left behind is taken for the end
# of the header section, so the client returns a response with no header
# fields whose body starts with the real header section. The example just
# past the boundary holds that read to its ceiling; the refusal itself is
# the pending example, left for a follow-up because this change adds specs
# only.

# Measured ranges: crystal-alpha 1.22.3 first, Crystal 1.22.1 second.
private STATUS_LINE_LIMIT_CEILING = 12_288_u64 # 8,958 to 9,503; 9,164 to 9,391
private STATUS_LINE_PAST_CEILING  = 17_408_u64 # 13,030 to 13,507; 13,023 to 13,325

# The most bytes the client reads for one status line, CRLF included.
private STATUS_LINE_LIMIT = 4096_u16

# The opening of every status line, up to where its reason phrase starts.
private STATUS_LINE_OPENING = "HTTP/1.1 200 "

# 64 KiB of header fields after a status line one byte past the limit.
private PADDING_FIELDS = "Y: #{"b" * 1_019}\r\n" * 64

# The refusal the pending example expects once the reader refuses a status
# line past the limit.
private STATUS_LINE_REFUSAL = "The HTTP/1.1 status line is longer than 4096 bytes"

# A 64 KiB body after a status line at the limit, left unread.
private BODY = "b" * 65_536

# Exposes the production reader to these specs; it is private to
# `send_request`.
class Amber::HTTP2::Client::HTTP1Session
  def read_final_response_head_for_spec(io : IO, request : ::HTTP::Request) : ::HTTP::Client::Response?
    read_final_response_head(io, request)
  end
end

# A status line of *line_bytesize* bytes, CRLF included.
private def status_line_of(line_bytesize : UInt16) : String
  "#{STATUS_LINE_OPENING}#{"r" * (line_bytesize - STATUS_LINE_OPENING.bytesize - "\r\n".bytesize)}\r\n"
end

# Opens a loopback connection and yields a session over it; the reads in
# these specs come from an `IO::Memory`, not from the connection.
private def with_http1_session(& : Amber::HTTP2::Client::HTTP1Session ->) : Nil
  server = TCPServer.new("127.0.0.1", 0)
  socket = Amber::HTTP2::Client::UpstreamSocket.new("127.0.0.1", server.local_address.port)
  peer = server.accept
  session = Amber::HTTP2::Client::HTTP1Session.new(socket, socket, 0, 1.second)
  begin
    yield session
  ensure
    session.close
    peer.close
    server.close
  end
end

# Reads the response head in *raw* as the client reads the answer to a GET.
private def read_head(session : Amber::HTTP2::Client::HTTP1Session, raw : String) : ::HTTP::Client::Response?
  session.read_final_response_head_for_spec(IO::Memory.new(raw), HTTP::Request.new("GET", "/"))
end

describe "HTTP/1.1 client status line allocation ceilings" do
  context "at the boundary: a status line of 4,096 bytes, CRLF included" do
    it "is read within its ceiling" do
      with_http1_session do |session|
        raw = status_line_of(STATUS_LINE_LIMIT) + "Content-Length: #{BODY.bytesize}\r\n\r\n" + BODY
        response = read_head(session, raw).should_not be_nil
        response.status_code.should eq 200
        response.status_message.should eq "r" * (STATUS_LINE_LIMIT - STATUS_LINE_OPENING.bytesize - "\r\n".bytesize)
        response.headers["Content-Length"].should eq BODY.bytesize.to_s

        expect_allocation_under(STATUS_LINE_LIMIT_CEILING, "HTTP/1.1 status line, #{STATUS_LINE_LIMIT} bytes") do
          read_head(session, raw)
        end
      end
    end
  end

  context "just past the boundary: one byte longer, then 64 KiB of header fields" do
    it "stops reading the status line at 4,096 bytes within its ceiling" do
      with_http1_session do |session|
        raw = status_line_of(STATUS_LINE_LIMIT + 1) + "Content-Length: 2\r\n" + PADDING_FIELDS + "\r\nok"
        response = read_head(session, raw).should_not be_nil
        # The read ends at the limit, on the line's CR; the LF left behind is
        # taken for the end of the header section.
        response.status_message.should eq "r" * (STATUS_LINE_LIMIT + 1 - STATUS_LINE_OPENING.bytesize - "\r\n".bytesize)

        expect_allocation_under(STATUS_LINE_PAST_CEILING, "HTTP/1.1 status line, #{STATUS_LINE_LIMIT + 1} bytes") do
          read_head(session, raw)
        end
      end
    end

    pending "is refused with InvalidResponseError (the reader does not refuse it yet)" do
      with_http1_session do |session|
        raw = status_line_of(STATUS_LINE_LIMIT + 1) + "Content-Length: 2\r\n\r\nok"
        expect_raises(Amber::HTTP2::Client::InvalidResponseError, STATUS_LINE_REFUSAL) { read_head(session, raw) }
      end
    end
  end
end
