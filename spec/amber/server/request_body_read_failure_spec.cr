require "../../spec_helper"

# A request body whose read failed stays failed: every later read raises the
# same error again, and the connection closes after the response. A valid
# chunked body is read in full and the connection stays open for the next
# request. Each example runs with connection deadlines on and off, which hand
# the app a different body wrapper.

private NEXT_REQUEST = "GET /read-failure/next HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"

private NEXT_REQUEST_RUNS = Atomic(Int32).new(0)

# Each failed read the controller saw: the error of the first read, and the
# error of the read after it (nil when that read did not raise).
private LIST_OF_READ_FAILURES = Channel({Exception, Exception?}).new(16)

class RequestBodyReadFailureController < Amber::Controller::Base
  # Reads the body; when the read raises, reads once more and records both
  # errors.
  def read_twice
    body = request.body
    return "no body" unless body
    begin
      "read:#{body.gets_to_end}"
    rescue first_error
      second_error = begin
        body.gets_to_end
        nil
      rescue error
        error
      end
      LIST_OF_READ_FAILURES.send({first_error, second_error})
      "failed"
    end
  end

  def next_request
    NEXT_REQUEST_RUNS.add(1)
    "next"
  end
end

private def read_failure_pipeline : Amber::Pipe::Pipeline
  Amber::Server.router.draw :request_body_read_failure do
    post "/read-failure/body", RequestBodyReadFailureController, :read_twice
    get "/read-failure/next", RequestBodyReadFailureController, :next_request
  end
  pipeline = Amber::Pipe::Pipeline.new
  pipeline.build(:request_body_read_failure) { }
  pipeline.prepare_pipelines
  pipeline
end

# Upgrade handlers that ran after a chunked POST (see `UpgradeAfterBodyHandler`).
private UPGRADE_RUNS = Atomic(Int32).new(0)

# Reads the request body, rescuing a failed read, then asks for an upgrade
# whose handler counts its runs and answers "upgraded" on the connection.
private class UpgradeAfterBodyHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    begin
      context.request.body.try(&.gets_to_end)
    rescue IO::Error
      # The body read failed; the upgrade is still asked for.
    end
    context.response.status = HTTP::Status::SWITCHING_PROTOCOLS
    context.response.upgrade do |io|
      UPGRADE_RUNS.add(1)
      io << "upgraded"
      io.flush
      io.close
    end
  end
end

private def with_server(handler : HTTP::Handler, timeouts : Amber::Server::ConnectionTimeouts, & : Int32 ->)
  server = Amber::Server::HTTPServerWithConnectionLimits.new(
    handler, Amber::Configuration::HTTP2Config.new, Amber::Server::ConnectionLimit.new(256), timeouts)
  address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
  spawn { server.listen }
  yield address.port
ensure
  server.try(&.close)
end

# Sends a chunked POST with *chunked_body*, then *after_body*, and returns
# what came back, with whether the server closed the connection within two
# seconds. With *ends_input*, the client stops writing after the body.
private def post_chunked(port : Int32, chunked_body : String, after_body : String = NEXT_REQUEST,
                         *, ends_input : Bool = false, content_encoding : String? = nil) : {String, Bool}
  post_chunked(port, chunked_body.to_slice, after_body, ends_input: ends_input, content_encoding: content_encoding)
end

# The same with *chunked_body* sent as raw bytes, so a byte above 0x7F goes
# out as itself, not re-encoded as UTF-8.
private def post_chunked(port : Int32, chunked_body : Bytes, after_body : String = NEXT_REQUEST,
                         *, ends_input : Bool = false, content_encoding : String? = nil) : {String, Bool}
  socket = TCPSocket.new("127.0.0.1", port)
  socket.read_timeout = 2.seconds
  socket << "POST /read-failure/body HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n" \
            "#{content_encoding ? "Content-Encoding: #{content_encoding}\r\n" : ""}" \
            "Transfer-Encoding: chunked\r\n\r\n"
  socket.write(chunked_body)
  socket << after_body
  socket.flush
  socket.close_write if ends_input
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

# The read failure the controller recorded, or a failed expectation after
# two seconds.
private def recorded_read_failure : {Exception, Exception?}
  select
  when failure = LIST_OF_READ_FAILURES.receive
    failure
  when timeout(2.seconds)
    fail "the controller recorded no read failure"
  end
end

private DEADLINES_ON  = Amber::Server::ConnectionTimeouts.new(keep_alive: 150.seconds)
private DEADLINES_OFF = Amber::Server::ConnectionTimeouts.new(keep_alive: nil)

# A trailer value with a control character. Crystal 1.22.3 and later refuse
# it with `ArgumentError`; the strict reader Amber brings to the versions
# before it refuses it with `IO::Error`.
{% if compare_versions(Crystal::VERSION, "1.22.3") >= 0 %}
  private INVALID_TRAILER_ERROR   = ArgumentError
  private INVALID_TRAILER_MESSAGE = "Header content contains invalid character '\\u0001'"
{% else %}
  private INVALID_TRAILER_ERROR   = IO::Error
  private INVALID_TRAILER_MESSAGE = "Invalid HTTP chunked content: invalid trailer"
{% end %}

# For each content coding Crystal before 1.21.1 inflates: "abc" compressed
# with it, and the start of a compressed body that a malformed chunk size
# follows. Written as bytes so the file compiles with `-Dwithout_zlib`.
private COMPRESSED_BODIES = [
  {"gzip",
   String.new(Bytes[0x1f, 0x8b, 0x08, 0x00, 0x3a, 0xb1, 0x1a, 0x6b, 0x00, 0x03, 0x4b, 0x4c, 0x4a, 0x06, 0x00, 0xc2, 0x41, 0x24, 0x35, 0x03, 0x00, 0x00, 0x00]),
   String.new(Bytes[0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03])},
  {"deflate",
   String.new(Bytes[0x4b, 0x4c, 0x4a, 0x06, 0x00]),
   String.new(Bytes[0x4b, 0x4c])},
]

# Crystal before 1.21.1 hands the app a decompressing reader for a gzip or
# deflate body, which hides whether the body under it failed; with deadlines
# off Amber then closes the connection after any upgrade
# (`CloseUpgradeAfterFailedBody`).
{% if !flag?(:without_zlib) && compare_versions(Crystal::VERSION, "1.21.1") < 0 %}
  private INFLATED_BODY_CLOSES_AN_UPGRADE_WITH_DEADLINES_OFF = true
{% else %}
  private INFLATED_BODY_CLOSES_AN_UPGRADE_WITH_DEADLINES_OFF = false
{% end %}

describe "a request body whose read fails" do
  {"on" => DEADLINES_ON, "off" => DEADLINES_OFF}.each do |state, timeouts|
    describe "with connection deadlines #{state}" do
      describe "at the boundary: a valid chunked body" do
        it "reads every chunk and serves the next request on the same connection" do
          NEXT_REQUEST_RUNS.set(0)
          with_server(read_failure_pipeline, timeouts) do |port|
            received, _ = post_chunked(port, "3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n")
            received.should contain("read:abcde")
            received.scan("HTTP/1.1 200 ").size.should eq 2
            NEXT_REQUEST_RUNS.get.should eq 1
          end
        end

        it "reads a valid final chunk with a trailer and serves the next request on the same connection" do
          NEXT_REQUEST_RUNS.set(0)
          with_server(read_failure_pipeline, timeouts) do |port|
            received, _ = post_chunked(port, "3\r\nabc\r\n0\r\nX-Checksum: 1\r\n\r\n")
            received.should contain("read:abc")
            received.scan("HTTP/1.1 200 ").size.should eq 2
            NEXT_REQUEST_RUNS.get.should eq 1
          end
        end
      end

      describe "at the boundary: a valid chunked body, then an upgrade" do
        it "hands the connection to the upgrade handler" do
          UPGRADE_RUNS.set(0)
          with_server(UpgradeAfterBodyHandler.new, timeouts) do |port|
            received, has_server_closed = post_chunked(port, "3\r\nabc\r\n0\r\n\r\n", "")
            received.should contain("101 Switching Protocols")
            received.should end_with("upgraded")
            has_server_closed.should be_true
            UPGRADE_RUNS.get.should eq 1
          end
        end
      end

      describe "just past the boundary: a malformed chunk size, then an upgrade" do
        it "closes the connection instead of handing it to the upgrade handler" do
          UPGRADE_RUNS.set(0)
          with_server(UpgradeAfterBodyHandler.new, timeouts) do |port|
            received, has_server_closed = post_chunked(port, "zz\r\n0\r\n\r\n", "")
            received.should_not contain("upgraded")
            has_server_closed.should be_true
            UPGRADE_RUNS.get.should eq 0
          end
        end
      end

      # Crystal before 1.21.1 built with `-Dwithout_zlib` refuses a compressed
      # request body before the app runs, so these examples need a server that
      # reads one.
      {% if !flag?(:without_zlib) || compare_versions(Crystal::VERSION, "1.21.1") >= 0 %}
        COMPRESSED_BODIES.each do |coding, valid_body, body_start|
          describe "at the boundary: a valid #{coding} body, then an upgrade" do
            it "hands the connection to the upgrade handler, except with deadlines off on Crystal before 1.21.1" do
              UPGRADE_RUNS.set(0)
              with_server(UpgradeAfterBodyHandler.new, timeouts) do |port|
                chunked_body = "#{valid_body.bytesize.to_s(16)}\r\n#{valid_body}\r\n0\r\n\r\n"
                received, has_server_closed = post_chunked(port, chunked_body, "", content_encoding: coding)
                received.should contain("101 Switching Protocols")
                has_server_closed.should be_true
                if timeouts == DEADLINES_OFF && INFLATED_BODY_CLOSES_AN_UPGRADE_WITH_DEADLINES_OFF
                  received.should_not contain("upgraded")
                  UPGRADE_RUNS.get.should eq 0
                else
                  received.should end_with("upgraded")
                  UPGRADE_RUNS.get.should eq 1
                end
              end
            end
          end

          describe "just past the boundary: a #{coding} body with a malformed chunk size, then an upgrade" do
            it "closes the connection instead of handing it to the upgrade handler" do
              UPGRADE_RUNS.set(0)
              with_server(UpgradeAfterBodyHandler.new, timeouts) do |port|
                chunked_body = "#{body_start.bytesize.to_s(16)}\r\n#{body_start}\r\nzz\r\n0\r\n\r\n"
                received, has_server_closed = post_chunked(port, chunked_body, "", content_encoding: coding)
                received.should_not contain("upgraded")
                has_server_closed.should be_true
                UPGRADE_RUNS.get.should eq 0
              end
            end
          end
        end
      {% end %}

      describe "just past the boundary: a malformed chunk size" do
        it "raises the same error on the read after the failed one, and closes the connection" do
          NEXT_REQUEST_RUNS.set(0)
          with_server(read_failure_pipeline, timeouts) do |port|
            received, has_server_closed = post_chunked(port, "zz\r\nabc\r\n0\r\n\r\n")
            first_error, second_error = recorded_read_failure
            first_error.should be_a(IO::Error)
            first_error.message.should eq "Invalid HTTP chunked content: invalid chunk line"
            second_error.should be(first_error)
            received.scan("HTTP/1.1 ").size.should eq 1
            has_server_closed.should be_true
            NEXT_REQUEST_RUNS.get.should eq 0
          end
        end
      end

      # RFC 9112 §7.1: chunk-size is 1*HEXDIG. The largest size the reader
      # takes is 7FFFFFFF (Int32::MAX); the client then ends its input, so
      # the read stops at the end of the input, not at the size line, and
      # nothing the size of the chunk is allocated.
      {"7FFFFFFF", "7fffffff"}.each do |size|
        describe "at the boundary: chunk size #{size}, the largest taken" do
          it "takes the size line, then fails the read at the end of the input with IO::EOFError, and closes the connection" do
            NEXT_REQUEST_RUNS.set(0)
            with_server(read_failure_pipeline, timeouts) do |port|
              received, has_server_closed = post_chunked(port, "#{size}\r\nabc", "", ends_input: true)
              first_error, second_error = recorded_read_failure
              first_error.class.should eq IO::EOFError
              first_error.message.should eq "Invalid HTTP chunked content"
              second_error.should be(first_error)
              received.scan("HTTP/1.1 ").size.should be <= 1
              has_server_closed.should be_true
              NEXT_REQUEST_RUNS.get.should eq 0
            end
          end
        end
      end

      # The edges of HEXDIG: each digit at an end of its range is a size.
      {"9" => 9, "a" => 10, "A" => 10, "f" => 15, "F" => 15}.each do |size, bytesize|
        describe "at the boundary: chunk size #{size}, a hex digit at an end of its range" do
          it "reads #{bytesize} bytes and serves the next request on the same connection" do
            NEXT_REQUEST_RUNS.set(0)
            with_server(read_failure_pipeline, timeouts) do |port|
              received, _ = post_chunked(port, "#{size}\r\n#{"x" * bytesize}\r\n0\r\n\r\n")
              received.should contain("read:#{"x" * bytesize}")
              received.scan("HTTP/1.1 200 ").size.should eq 2
              NEXT_REQUEST_RUNS.get.should eq 1
            end
          end
        end
      end

      {"80000000" => "one past the largest size", "" => "an empty size", "-1" => "a signed size", "+1" => "a size with a plus sign",
       "/" => "the byte before 0", ":" => "the byte after 9", "@" => "the byte before A",
       "G" => "the byte after F", "`" => "the byte before a", "g" => "the byte after f"}.each do |size, reason|
        describe "just past the boundary: #{reason} (#{size.inspect})" do
          it "raises IO::Error \"Invalid HTTP chunked content: invalid chunk line\" before any chunk data, again on the next read, and closes the connection" do
            NEXT_REQUEST_RUNS.set(0)
            with_server(read_failure_pipeline, timeouts) do |port|
              received, has_server_closed = post_chunked(port, "#{size}\r\nabc\r\n0\r\n\r\n")
              first_error, second_error = recorded_read_failure
              first_error.class.should eq IO::Error
              first_error.message.should eq "Invalid HTTP chunked content: invalid chunk line"
              second_error.should be(first_error)
              received.scan("HTTP/1.1 ").size.should eq 1
              has_server_closed.should be_true
              NEXT_REQUEST_RUNS.get.should eq 0
            end
          end
        end
      end

      # RFC 9112 §7.1: a chunk-size line holds 1*HEXDIG, an optional
      # chunk-ext and CRLF, so a control byte, DEL or a byte above 0x7F in
      # it is refused wherever it sits (#2114). Each line goes out as bytes.
      {Bytes[0x00] => "NUL alone", Bytes[0x33, 0x00] => "NUL after a digit",
       Bytes[0x01] => "SOH, the C0 control after NUL", Bytes[0x33, 0x1F] => "US, the last C0 control, after a digit",
       Bytes[0x7F] => "DEL alone", Bytes[0x33, 0x7F] => "DEL after a digit",
       Bytes[0x33, 0xFF] => "the last obs-text byte after a digit", Bytes[0x33, 0x80] => "the first obs-text byte after a digit",
       "3;e=1 ".to_slice => "whitespace after the last chunk extension", "3 ".to_slice => "whitespace with no chunk extension after it"}.each do |size, reason|
        describe "just past the boundary: #{reason} (#{size.inspect})" do
          it "raises IO::Error \"Invalid HTTP chunked content: invalid chunk line\" before any chunk data, again on the next read, and closes the connection" do
            NEXT_REQUEST_RUNS.set(0)
            with_server(read_failure_pipeline, timeouts) do |port|
              chunked_body = IO::Memory.new
              chunked_body.write(size)
              chunked_body << "\r\nabc\r\n0\r\n\r\n"
              received, has_server_closed = post_chunked(port, chunked_body.to_slice)
              first_error, second_error = recorded_read_failure
              first_error.class.should eq IO::Error
              first_error.message.should eq "Invalid HTTP chunked content: invalid chunk line"
              second_error.should be(first_error)
              received.scan("HTTP/1.1 ").size.should eq 1
              has_server_closed.should be_true
              NEXT_REQUEST_RUNS.get.should eq 0
            end
          end
        end
      end

      # RFC 9112 §7.1.1: chunk-ext = *( BWS ";" BWS chunk-ext-name
      # [ BWS "=" BWS chunk-ext-val ] ), so SP or HTAB may sit before ";".
      {"3 ;e=1", "3\t;e=1"}.each do |size|
        describe "at the boundary: BWS before a chunk extension (#{size.inspect})" do
          it "reads abc and serves the next request on the same connection" do
            NEXT_REQUEST_RUNS.set(0)
            with_server(read_failure_pipeline, timeouts) do |port|
              received, _ = post_chunked(port, "#{size}\r\nabc\r\n0\r\n\r\n".to_slice)
              received.should contain("read:abc")
              received.scan("HTTP/1.1 200 ").size.should eq 2
              NEXT_REQUEST_RUNS.get.should eq 1
            end
          end
        end
      end

      # RFC 9112 §7.1.1 and RFC 9110 §5.6.4: BWS may sit around "=", and a
      # chunk-ext-val is a token or a quoted-string (qdtext: HTAB, SP, 0x21,
      # 0x23-0x5B, 0x5D-0x7E, obs-text; quoted-pair: "\" then HTAB, SP,
      # VCHAR or obs-text) (#2141). Each line goes out as bytes. BWS is SP or
      # HTAB only, so VT and FF beside "=" are refused.
      {"3;e = 1".to_slice, "3;e\t=\t1".to_slice, "3;e=\"\"".to_slice, "3;e=\"a b\"".to_slice,
       "3;e=\"a\\\"b\"".to_slice, Bytes[0x33, 0x3B, 0x65, 0x3D, 0x22, 0x80, 0xFF, 0x22],
       Bytes[0x33, 0x3B, 0x65, 0x3D, 0x22, 0x09, 0x21, 0x23, 0x5B, 0x5D, 0x7E, 0x22],
       "3; e=1".to_slice, "3;\te=1".to_slice, "3;a=1;b=\"x\"".to_slice,
       Bytes[0x33, 0x3B, 0x65, 0x3D, 0x22, 0x5C, 0x09, 0x5C, 0x20, 0x5C, 0x80, 0x5C, 0xFF, 0x22]}.each do |size|
        # The name shows the line as text: `String#inspect` escapes control
        # bytes, DEL and bytes above 0x7F.
        describe "at the boundary: chunk extension #{String.new(size).inspect}" do
          it "reads abc and serves the next request on the same connection" do
            NEXT_REQUEST_RUNS.set(0)
            with_server(read_failure_pipeline, timeouts) do |port|
              chunked_body = IO::Memory.new
              chunked_body.write(size)
              chunked_body << "\r\nabc\r\n0\r\n\r\n"
              received, _ = post_chunked(port, chunked_body.to_slice)
              received.should contain("read:abc")
              received.scan("HTTP/1.1 200 ").size.should eq 2
              NEXT_REQUEST_RUNS.get.should eq 1
            end
          end
        end
      end

      {"3;e=\"ab".to_slice => "an unterminated quoted-string", "3;e=".to_slice => "\"=\" with no value",
       Bytes[0x33, 0x3B, 0x65, 0x3D, 0x22, 0x61, 0x7F, 0x22] => "DEL inside a quoted-string",
       Bytes[0x33, 0x3B, 0x65, 0x3D, 0x22, 0x61, 0x1F, 0x22] => "US inside a quoted-string",
       Bytes[0x33, 0x3B, 0x65, 0x3D, 0x22, 0x5C, 0x7F, 0x22] => "DEL after a backslash in a quoted-string",
       "3;e=\"a\"b".to_slice => "text after the closing quote",
       Bytes[0x33, 0x3B, 0x65, 0x3D, 0x22, 0x5C, 0x1F, 0x22] => "US after a backslash in a quoted-string",
       "3;e\v=1".to_slice => "VT before \"=\"", "3;e=\v1".to_slice => "VT after \"=\"",
       "3;e\f=1".to_slice => "FF before \"=\"", "3;e=\f1".to_slice => "FF after \"=\""}.each do |size, reason|
        describe "just past the boundary: #{reason} (#{String.new(size).inspect})" do
          it "raises IO::Error \"Invalid HTTP chunked content: invalid chunk line\" before any chunk data, again on the next read, and closes the connection" do
            NEXT_REQUEST_RUNS.set(0)
            with_server(read_failure_pipeline, timeouts) do |port|
              chunked_body = IO::Memory.new
              chunked_body.write(size)
              chunked_body << "\r\nabc\r\n0\r\n\r\n"
              received, has_server_closed = post_chunked(port, chunked_body.to_slice)
              first_error, second_error = recorded_read_failure
              first_error.class.should eq IO::Error
              first_error.message.should eq "Invalid HTTP chunked content: invalid chunk line"
              second_error.should be(first_error)
              received.scan("HTTP/1.1 ").size.should eq 1
              has_server_closed.should be_true
              NEXT_REQUEST_RUNS.get.should eq 0
            end
          end
        end
      end

      # The trailer section's cap: `ChunkedContent`'s default 16,384 bytes
      # (HTTP::MAX_HEADERS_SIZE), field lines counted without their CRLF,
      # in Crystal 1.22.3's reader and Amber's copy alike (#2141).
      {[16_384] => "one trailer line of", [8_192, 8_192] => "two trailer lines totaling"}.each do |sizes, shape|
        describe "at the boundary: #{shape} 16384 bytes" do
          it "reads abc and serves the next request on the same connection" do
            NEXT_REQUEST_RUNS.set(0)
            with_server(read_failure_pipeline, timeouts) do |port|
              trailer = sizes.map_with_index { |size, index| "X#{index}: #{"a" * (size - 4)}\r\n" }.join
              received, _ = post_chunked(port, "3\r\nabc\r\n0\r\n#{trailer}\r\n")
              received.should contain("read:abc")
              received.scan("HTTP/1.1 200 ").size.should eq 2
              NEXT_REQUEST_RUNS.get.should eq 1
            end
          end
        end
      end

      {[16_385] => "one trailer line of", [8_192, 8_193] => "two trailer lines totaling"}.each do |sizes, shape|
        describe "just past the boundary: #{shape} 16385 bytes" do
          it "raises IO::Error \"Invalid HTTP chunked content: invalid trailer\", again on the next read, and closes the connection" do
            NEXT_REQUEST_RUNS.set(0)
            with_server(read_failure_pipeline, timeouts) do |port|
              trailer = sizes.map_with_index { |size, index| "X#{index}: #{"a" * (size - 4)}\r\n" }.join
              received, has_server_closed = post_chunked(port, "3\r\nabc\r\n0\r\n#{trailer}\r\n")
              first_error, second_error = recorded_read_failure
              first_error.class.should eq IO::Error
              first_error.message.should eq "Invalid HTTP chunked content: invalid trailer"
              second_error.should be(first_error)
              received.scan("HTTP/1.1 ").size.should eq 1
              has_server_closed.should be_true
              NEXT_REQUEST_RUNS.get.should eq 0
            end
          end
        end
      end

      describe "just past the boundary: chunk data with no CRLF after it" do
        it "raises the same error on the read after the failed one, and closes the connection" do
          NEXT_REQUEST_RUNS.set(0)
          with_server(read_failure_pipeline, timeouts) do |port|
            received, has_server_closed = post_chunked(port, "3\r\nabcXY0\r\n\r\n")
            first_error, second_error = recorded_read_failure
            first_error.should be_a(IO::Error)
            first_error.message.should eq "Invalid HTTP chunked content: expected CRLF"
            second_error.should be(first_error)
            received.scan("HTTP/1.1 ").size.should eq 1
            has_server_closed.should be_true
            NEXT_REQUEST_RUNS.get.should eq 0
          end
        end
      end

      describe "just past the boundary: a trailer value with a control character" do
        it "raises the same error on the read after the failed one, and closes the connection" do
          NEXT_REQUEST_RUNS.set(0)
          with_server(read_failure_pipeline, timeouts) do |port|
            received, has_server_closed = post_chunked(port, "3\r\nabc\r\n0\r\nX-Checksum: 1\u00012\r\n\r\n")
            first_error, second_error = recorded_read_failure
            first_error.class.should eq INVALID_TRAILER_ERROR
            first_error.message.should eq INVALID_TRAILER_MESSAGE
            second_error.should be(first_error)
            received.scan("HTTP/1.1 ").size.should eq 1
            has_server_closed.should be_true
            NEXT_REQUEST_RUNS.get.should eq 0
          end
        end
      end

      describe "just past the boundary: a final chunk cut off before its closing CRLF" do
        it "raises the same error on the read after the failed one, and closes the connection" do
          with_server(read_failure_pipeline, timeouts) do |port|
            received, has_server_closed = post_chunked(port, "3\r\nabc\r\n0\r\n", "", ends_input: true)
            first_error, second_error = recorded_read_failure
            first_error.should be_a(IO::EOFError)
            first_error.message.should eq "End of file reached"
            second_error.should be(first_error)
            received.scan("HTTP/1.1 ").size.should be <= 1
            has_server_closed.should be_true
          end
        end
      end
    end
  end
end
