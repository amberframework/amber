require "../../spec_helper"

# Bytes allocated per HTTP/1.1 response head read by the client, against a
# ceiling.
#
# RFC 9112 section 4 sets no size limit on a status line. The client,
# `HTTP1Session#read_final_response_head` in
# `src/amber/http2/client/http1_session.cr`, reads at most
# `HTTP1Session::STATUS_LINE_MAX_BYTES` (4,096) bytes of it, CRLF included,
# and refuses a longer line with `InvalidResponseError` before it reads more.
# Each ceiling is the highest value measured over 50 runs on the Mac Studio
# on 2026-12-15, on crystal-alpha 1.22.3 and on Crystal 1.22.1, whichever
# was higher, plus 25 to 40 percent, rounded up to a multiple of 1 KiB
# (docs/decisions/0004-allocation-ceilings-are-measured-plus-a-quarter.md).
# Each head is followed by 64 KiB (a body, or more header fields), so a
# reader that takes in all it can see before it checks the limit allocates
# for those bytes too and fails its ceiling.

# Measured ranges: crystal-alpha 1.22.3 first, Crystal 1.22.1 second.
# The accepted line costs one more string of its size than a read with
# `chomp: true` did: the reader keeps the line's end to tell a complete line
# from a cut one, then drops it.
private STATUS_LINE_LIMIT_CEILING   = 17_408_u64 # 13,361 to 13,487; 13,343 to 13,538
private STATUS_LINE_REFUSED_CEILING =  8_192_u64 # 5,923 to 6,107; 6,063 to 6,232

# `HTTP1Session::STATUS_LINE_MAX_BYTES`, written out so these specs also
# compile against a reader that lacks the constant.
private STATUS_LINE_LIMIT = 4096_u16

# The opening of every status line, up to where its reason phrase starts.
private STATUS_LINE_OPENING = "HTTP/1.1 200 "

# 64 KiB of header fields after a status line past the limit, left unread.
private PADDING_FIELDS = "Y: #{"b" * 1_019}\r\n" * 64

# The refusal of a status line past the limit.
private STATUS_LINE_REFUSAL = "The HTTP/1.1 status line is longer than 4096 bytes"

# A 64 KiB body after a status line at the limit, left unread.
private BODY = "b" * 65_536

# Exposes the production reader to these specs; it is private to
# `send_request`.
class Amber::HTTP2::Client::HTTP1Session
  def read_final_response_head_for_spec(io : Amber::HTTP2::Client::ClockedIO, request : ::HTTP::Request) : ::HTTP::Client::Response?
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

# Reads *raw*, expecting `InvalidResponseError` with exactly
# `STATUS_LINE_REFUSAL`.
private def expect_status_line_refusal(session : Amber::HTTP2::Client::HTTP1Session, raw : String) : Nil
  error = expect_raises(Amber::HTTP2::Client::InvalidResponseError, STATUS_LINE_REFUSAL) { read_head(session, raw) }
  error.class.should eq Amber::HTTP2::Client::InvalidResponseError
  error.message.should eq STATUS_LINE_REFUSAL
end

# Reads the response head in *raw* as the client reads the answer to a GET.
private def read_head(session : Amber::HTTP2::Client::HTTP1Session, raw : String) : ::HTTP::Client::Response?
  session.read_final_response_head_for_spec(Amber::HTTP2::Client::ClockedIO.new(IO::Memory.new(raw), Amber::HTTP2::Client::RequestClock.new(1.second, nil)), HTTP::Request.new("GET", "/"))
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
    it "is refused with InvalidResponseError within its ceiling" do
      with_http1_session do |session|
        raw = status_line_of(STATUS_LINE_LIMIT + 1) + "Content-Length: 2\r\n" + PADDING_FIELDS + "\r\nok"
        expect_status_line_refusal(session, raw)

        expect_allocation_under(STATUS_LINE_REFUSED_CEILING, "HTTP/1.1 status line, #{STATUS_LINE_LIMIT + 1} bytes refused") do
          expect_raises(Amber::HTTP2::Client::InvalidResponseError, STATUS_LINE_REFUSAL) { read_head(session, raw) }
        end
      end
    end
  end

  # 4,098 bytes ends the read on the line's last reason byte, leaving CRLF;
  # 4,099 leaves a reason byte and CRLF, which the parent read as a closed
  # connection.
  {4_098_u16, 4_099_u16}.each do |line_bytesize|
    context "further past the boundary: #{line_bytesize} bytes" do
      it "is refused with InvalidResponseError" do
        with_http1_session do |session|
          expect_status_line_refusal(session, status_line_of(line_bytesize) + "Content-Length: 2\r\n" + PADDING_FIELDS + "\r\nok")
        end
      end
    end
  end
end
