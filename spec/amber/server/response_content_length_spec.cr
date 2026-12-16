require "../../spec_helper"
require "log/spec"

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  private NEXT_REQUEST   = "GET /next HTTP/1.1\r\nHost: x\r\n\r\n"
  private FIRST_REQUEST  = "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
  private HEAD_OF_THREE  = "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 3\r\n\r\n"
  private NEXT_RESPONSE  = "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
  private OVERRUN_BY_ONE = "Response body passed its declared Content-Length by 1 byte; " \
                           "the excess was not sent and the connection closes after this response"
  private HEAD_OF_TEN = "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 10\r\n\r\n"

  # Closes *response* as a handler would and returns what the close raised.
  private def close_and_capture(response : HTTP::Server::Response) : Exception?
    response.close
    nil
  rescue error : IO::Error
    error
  end

  # Names the class by its name and reads `missing` through `responds_to?`,
  # so this file also compiles against a `src/` without
  # `Amber::Server::ResponseLengthShort`, where these assertions fail.
  private def expect_short(error : Exception?, missing : UInt64) : Nil
    error.class.name.should eq "Amber::Server::ResponseLengthShort"
    error.should be_a IO::Error
    unit = missing == 1_u64 ? "byte" : "bytes"
    error.try(&.message).should eq "Response body ended #{missing} #{unit} short of its declared Content-Length; " \
                                   "the connection closes after this response"
    if error.responds_to?(:missing)
      error.missing.should eq missing
    else
      fail "#{error.class.name} has no missing byte count"
    end
  end

  # Serves FIRST_REQUEST (or *first*) followed by NEXT_REQUEST, running
  # *handler* for the first one only. Returns the wire bytes and how many
  # requests the loop dispatched: 2 means the connection was reused.
  private def serve_with_next(first : String = FIRST_REQUEST, &handler : HTTP::Server::Context ->) : {String, UInt8}
    output = IO::Memory.new
    calls = 0_u8
    processor = Amber::Server::RequestLoop.new do |context|
      calls += 1_u8
      handler.call(context) if calls == 1_u8
    end
    processor.process(IO::Memory.new(first + NEXT_REQUEST), output)
    {output.to_s, calls}
  end

  # The message of the `Amber::Server::InvalidContentLength` raised for *value*.
  private def invalid_length_message(value : String) : String
    "Response Content-Length #{value.inspect} is not 1*DIGIT within UInt64 " \
    "(RFC 9110 section 8.6); the response was not sent"
  end

  # The head a GET gets for a handler-written `Content-Length: value`.
  private def head_with_length(value : String) : String
    "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: #{value}\r\n\r\n"
  end

  # Serves a handler that sets the `Content-Length` field to *value*, prints
  # ten bytes and flushes. Returns the class name and message of what the
  # flush raised (empty when nothing), the wire bytes and how many requests
  # the loop dispatched. The class is matched by name, so this file still
  # compiles against a parent without `Amber::Server::InvalidContentLength`.
  private def flush_with_content_length(value : String) : {String, String, String, UInt8}
    error_class = ""
    message = ""
    bytes, calls = serve_with_next do |context|
      response = context.response
      response.headers["Content-Length"] = value
      response.print "0123456789"
      begin
        response.flush
      rescue error : ArgumentError
        error_class = error.class.name
        message = error.message || ""
      end
    end
    {error_class, message, bytes, calls}
  end

  # Asserts the handler's flush raised `InvalidContentLength` for *value*,
  # that no byte of the response reached the wire, and that the loop then
  # ended the connection instead of reading the next request.
  private def expect_refused_at_flush(value : String) : Nil
    error_class, message, bytes, calls = flush_with_content_length(value)
    error_class.should eq "Amber::Server::InvalidContentLength"
    message.should eq invalid_length_message(value)
    bytes.should eq ""
    calls.should eq 1_u8
  end

  describe Amber::Server::SlotOutput do
    context "at the boundary: a body of exactly its committed Content-Length (RFC 9112 §§6.3 and 9.3)" do
      it "keeps the connection for the next response at exactly n bytes" do
        bytes, calls = serve_with_next do |context|
          context.response.content_length = 3_u8
          context.response.print "abc"
        end
        calls.should eq 2_u8
        bytes.should eq HEAD_OF_THREE + "abc" + NEXT_RESPONSE
      end

      it "keeps the connection at exactly n bytes when a flush committed the headers first" do
        bytes, calls = serve_with_next do |context|
          response = context.response
          response.content_length = 3_u8
          response.print "ab"
          response.flush
          response.print "c"
        end
        calls.should eq 2_u8
        bytes.should eq HEAD_OF_THREE + "abc" + NEXT_RESPONSE
      end

      it "keeps the connection for a body declared empty that writes nothing" do
        bytes, calls = serve_with_next do |context|
          context.response.content_length = 0_u8
        end
        calls.should eq 2_u8
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n" + NEXT_RESPONSE
      end

      it "leaves a HEAD response alone, since none of its body reaches the wire" do
        bytes, calls = serve_with_next("HEAD / HTTP/1.1\r\nHost: x\r\n\r\n") do |context|
          context.response.content_length = 3_u8
          context.response.print "abcd"
        end
        calls.should eq 2_u8
        bytes.should eq HEAD_OF_THREE + NEXT_RESPONSE
      end
    end

    context "at the boundary: a body that reaches its committed Content-Length is never short (RFC 9112 §§6.3 and 9.3)" do
      it "keeps the connection after the handler closes exactly 10 of 10 bytes" do
        error : Exception? = nil
        bytes, calls = serve_with_next do |context|
          context.response.content_length = 10_u8
          context.response.print "0123456789"
          error = close_and_capture(context.response)
        end
        error.should be_nil
        calls.should eq 2_u8
        bytes.should eq HEAD_OF_TEN + "0123456789" + NEXT_RESPONSE
      end

      it "keeps the connection after the handler closes 0 of 0 bytes" do
        error : Exception? = nil
        bytes, calls = serve_with_next do |context|
          context.response.content_length = 0_u8
          error = close_and_capture(context.response)
        end
        error.should be_nil
        calls.should eq 2_u8
        bytes.should eq NEXT_RESPONSE + NEXT_RESPONSE
      end

      it "never counts a HEAD with Content-Length: 10 and no body as short" do
        error : Exception? = nil
        bytes, calls = serve_with_next("HEAD / HTTP/1.1\r\nHost: x\r\n\r\n") do |context|
          context.response.content_length = 10_u8
          error = close_and_capture(context.response)
        end
        error.should be_nil
        calls.should eq 2_u8
        bytes.should eq HEAD_OF_TEN + NEXT_RESPONSE
      end

      it "never counts a 304 with Content-Length: 10 and no body as short" do
        error : Exception? = nil
        bytes, calls = serve_with_next do |context|
          context.response.status = HTTP::Status::NOT_MODIFIED
          context.response.content_length = 10_u8
          error = close_and_capture(context.response)
        end
        error.should be_nil
        calls.should eq 2_u8
        bytes.should eq "HTTP/1.1 304 Not Modified\r\nConnection: keep-alive\r\nContent-Length: 10\r\n\r\n" + NEXT_RESPONSE
      end

      it "never counts a chunked body as short" do
        error : Exception? = nil
        bytes, calls = serve_with_next do |context|
          context.response.headers["Transfer-Encoding"] = "chunked"
          context.response.print "01234"
          error = close_and_capture(context.response)
        end
        error.should be_nil
        calls.should eq 2_u8
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nTransfer-Encoding: chunked\r\n\r\n" \
                        "5\r\n01234\r\n0\r\n\r\n" + NEXT_RESPONSE
      end
    end

    context "at the boundary: the per-request allocation keeps whether a length was committed (decision 0041)" do
      it "keeps SlotOutput at 160 bytes, ten 16-byte granules of the collector's heap" do
        instance_sizeof(Amber::Server::SlotOutput).should eq 160
      end

      it "keeps SlotResponse at 168 bytes, with the flag in its padding" do
        instance_sizeof(Amber::Server::SlotResponse).should eq 168
      end
    end

    context "just past the boundary: a body that ends short of its committed Content-Length (RFC 9112 §§6.3 and 9.6)" do
      it "sends 5 of 10 bytes, closes the connection and raises from close with 5 missing" do
        error : Exception? = nil
        bytes, calls = serve_with_next do |context|
          context.response.content_length = 10_u8
          context.response.print "01234"
          error = close_and_capture(context.response)
        end
        expect_short(error, 5_u64)
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_TEN + "01234"
      end

      it "sends 5 of 10 bytes when a flush already sent the head, closes the connection and raises with 5 missing" do
        error : Exception? = nil
        bytes, calls = serve_with_next do |context|
          response = context.response
          response.content_length = 10_u8
          response.print "012"
          response.flush
          response.print "34"
          error = close_and_capture(response)
        end
        expect_short(error, 5_u64)
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_TEN + "01234"
      end

      it "sends 9 of 10 bytes, closes the connection and raises from close with 1 missing" do
        error : Exception? = nil
        bytes, calls = serve_with_next do |context|
          context.response.content_length = 10_u8
          context.response.print "012345678"
          error = close_and_capture(context.response)
        end
        expect_short(error, 1_u64)
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_TEN + "012345678"
      end

      it "sends only the head for 0 of 10 bytes, closes the connection and raises with 10 missing" do
        error : Exception? = nil
        bytes, calls = serve_with_next do |context|
          context.response.content_length = 10_u8
          error = close_and_capture(context.response)
        end
        expect_short(error, 10_u64)
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_TEN
      end

      it "counts 5 of 18446744073709551615 bytes as short by 18446744073709551610" do
        error : Exception? = nil
        bytes, calls = serve_with_next do |context|
          context.response.headers["Content-Length"] = "18446744073709551615"
          context.response.print "01234"
          error = close_and_capture(context.response)
        end
        expect_short(error, 18446744073709551610_u64)
        calls.should eq 1_u8
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 18446744073709551615\r\n\r\n01234"
      end

      it "closes an HTTP/1.0 keep-alive connection after 5 of 10 bytes" do
        error : Exception? = nil
        request = "GET / HTTP/1.0\r\nHost: x\r\nConnection: keep-alive\r\n\r\n"
        bytes, calls = serve_with_next(request) do |context|
          context.response.content_length = 10_u8
          context.response.print "01234"
          error = close_and_capture(context.response)
        end
        expect_short(error, 5_u64)
        calls.should eq 1_u8
        bytes.should eq "HTTP/1.0 200 OK\r\nConnection: keep-alive\r\nContent-Length: 10\r\n\r\n01234"
      end

      it "closes the connection after 5 of 10 buffered bytes when the server's own close commits them, and logs the error" do
        bytes = ""
        calls = 0_u8
        ::Log.capture("http.server", :debug) do |logs|
          bytes, calls = serve_with_next do |context|
            context.response.content_length = 10_u8
            context.response.print "01234"
          end
          logs.check(:debug, "Response output did not close cleanly")
          expect_short(logs.entry.exception, 5_u64)
        end
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_TEN + "01234"
      end
    end

    context "just past the boundary: byte n + 1 of a body whose committed Content-Length is n" do
      it "sends n bytes and closes when n + 1 are buffered and the loop commits them" do
        bytes, calls = serve_with_next do |context|
          context.response.content_length = 3_u8
          context.response.print "abcd"
        end
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_THREE + "abc"
      end

      it "refuses byte n + 1 at the handler's flush with the named error" do
        message = ""
        excess = 0_u32
        closes = false
        bytes, calls = serve_with_next do |context|
          response = context.response
          response.content_length = 3_u8
          response.print "abcd"
          begin
            response.flush
          rescue error : Amber::Server::ResponseLengthExceeded
            message = error.message || ""
            excess = error.excess
          end
          closes = response.closes_connection? if response.is_a?(Amber::Server::SlotResponse)
        end
        message.should eq OVERRUN_BY_ONE
        excess.should eq 1_u32
        closes.should be_true
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_THREE + "abc"
      end

      it "refuses byte n + 1 after a flush committed the headers, and every byte after it" do
        list_of_messages = [] of String
        closes = false
        bytes, calls = serve_with_next do |context|
          response = context.response
          response.content_length = 3_u8
          response.print "abc"
          response.flush
          {"d", "e"}.each do |extra|
            response.print extra
            begin
              response.flush
            rescue error : Amber::Server::ResponseLengthExceeded
              list_of_messages << (error.message || "")
            end
          end
          closes = response.closes_connection? if response.is_a?(Amber::Server::SlotResponse)
        end
        list_of_messages.should eq [OVERRUN_BY_ONE, OVERRUN_BY_ONE]
        closes.should be_true
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_THREE + "abc"
      end

      it "keeps the length committed by a flush when the handler changes Content-Length afterward" do
        excess = 0_u32
        bytes, calls = serve_with_next do |context|
          response = context.response
          response.content_length = 3_u8
          response.print "ab"
          response.flush
          # Content-Length= refuses once headers are sent; a direct field edit does not.
          response.headers["Content-Length"] = "10"
          response.print "cd"
          begin
            response.flush
          rescue error : Amber::Server::ResponseLengthExceeded
            excess = error.excess
          end
        end
        excess.should eq 1_u32
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_THREE + "abc"
      end

      it "bounds the body by the last Content-Length set before the first flush" do
        excess = 0_u32
        bytes, calls = serve_with_next do |context|
          response = context.response
          response.content_length = 10_u8
          response.content_length = 3_u8
          response.print "abcd"
          begin
            response.flush
          rescue error : Amber::Server::ResponseLengthExceeded
            excess = error.excess
          end
        end
        excess.should eq 1_u32
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_THREE + "abc"
      end

      it "has flushed the n bytes to a buffered socket by the time the handler sees the refusal" do
        listener = TCPServer.new("127.0.0.1", 0)
        client = TCPSocket.new("127.0.0.1", listener.local_address.port)
        accepted = listener.accept? || raise "no connection accepted"
        accepted.sync = false # as HTTP::Server#handle_client sets it
        client.read_timeout = 5.seconds
        calls = 0_u8
        excess = 0_u32
        at_refusal = ""
        processor = Amber::Server::RequestLoop.new do |context|
          calls += 1_u8
          response = context.response
          response.content_length = 3_u8
          response.print "abcd"
          begin
            response.flush
          rescue error : Amber::Server::ResponseLengthExceeded
            excess = error.excess
            # The connection is still open: only a flush put these bytes on the wire.
            received = Bytes.new(HEAD_OF_THREE.bytesize + 3)
            client.read_fully(received)
            at_refusal = String.new(received)
          end
        end
        finished = Channel(Nil).new(1)
        begin
          # Only one request: an unread one would make the close a reset.
          client << FIRST_REQUEST
          client.flush
          spawn do
            processor.process(accepted)
          ensure
            finished.send(nil)
          end
          # A connection kept open would wait here for a second request.
          select
          when finished.receive
          when timeout(10.seconds)
            fail "the loop kept the connection open after the refusal"
          end
          accepted.close rescue IO::Error
          excess.should eq 1_u32
          at_refusal.should eq HEAD_OF_THREE + "abc"
          client.gets_to_end.should eq ""
          calls.should eq 1_u8
        ensure
          accepted.close rescue IO::Error
          client.close
          listener.close
        end
      end

      it "refuses the first byte of a body declared empty" do
        excess = 0_u32
        bytes, calls = serve_with_next do |context|
          response = context.response
          response.content_length = 0_u8
          response.print "x"
          begin
            response.flush
          rescue error : Amber::Server::ResponseLengthExceeded
            excess = error.excess
          end
        end
        excess.should eq 1_u32
        calls.should eq 1_u8
        bytes.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      end

      it "sends only the bytes up to n from one write larger than the buffer" do
        excess = 0_u32
        bytes, calls = serve_with_next do |context|
          response = context.response
          response.content_length = 3_u8
          begin
            response.write(("abc" + "z" * 70_000).to_slice)
          rescue error : Amber::Server::ResponseLengthExceeded
            excess = error.excess
          end
        end
        excess.should eq 70_000_u32
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_THREE + "abc"
      end

      it "holds one write of exactly the buffer's size like a smaller write, and sends only the bytes up to n when the loop commits it (#1978)" do
        raised_at_write = false
        bytes, calls = serve_with_next do |context|
          response = context.response
          response.content_length = 3_u8
          buffer_bytesize = response.is_a?(Amber::Server::SlotResponse) ? response.source.buffer_bytesize : fail("not a SlotResponse")
          begin
            response.write(("abc" + "z" * (buffer_bytesize - 3)).to_slice)
          rescue Amber::Server::ResponseLengthExceeded
            raised_at_write = true
          end
        end
        raised_at_write.should be_false
        calls.should eq 1_u8
        bytes.should eq HEAD_OF_THREE + "abc"
      end
    end
  end

  describe "a response Content-Length that is not 1*DIGIT within UInt64 (RFC 9110 section 8.6, #2038)" do
    context "at the boundary: the smallest, largest and zero-padded values are sent as written" do
      it "sends \"0\" and keeps the connection" do
        bytes, calls = serve_with_next do |context|
          context.response.headers["Content-Length"] = "0"
        end
        calls.should eq 2_u8
        bytes.should eq head_with_length("0") + NEXT_RESPONSE
      end

      it "sends \"18446744073709551615\" with the body the handler wrote, then closes the short body (#2084)" do
        error : Exception? = nil
        bytes, calls = serve_with_next do |context|
          context.response.headers["Content-Length"] = "18446744073709551615"
          context.response.print "abc"
          error = close_and_capture(context.response)
        end
        # The field is accepted as written; 3 bytes of it leave the body short.
        expect_short(error, 18446744073709551612_u64)
        calls.should eq 1_u8
        bytes.should eq head_with_length("18446744073709551615") + "abc"
      end

      it "sends \"007\" (1*DIGIT allows leading zeros) with its 7 bytes" do
        bytes, calls = serve_with_next do |context|
          context.response.headers["Content-Length"] = "007"
          context.response.print "abcdefg"
        end
        calls.should eq 2_u8
        bytes.should eq head_with_length("007") + "abcdefg" + NEXT_RESPONSE
      end

      it "limits a body declared \"007\" to 7 bytes" do
        excess = 0_u32
        message = ""
        bytes, calls = serve_with_next do |context|
          response = context.response
          response.headers["Content-Length"] = "007"
          response.print "abcdefgh"
          begin
            response.flush
          rescue error : Amber::Server::ResponseLengthExceeded
            excess = error.excess
            message = error.message.to_s
          end
        end
        excess.should eq 1_u32
        message.should eq OVERRUN_BY_ONE
        calls.should eq 1_u8
        bytes.should eq head_with_length("007") + "abcdefg"
      end
    end

    context "golden: content_length = 5" do
      it "sends \"5\" and the five bytes, as before" do
        bytes, calls = serve_with_next do |context|
          context.response.content_length = 5
          context.response.print "01234"
        end
        calls.should eq 2_u8
        bytes.should eq head_with_length("5") + "01234" + NEXT_RESPONSE
      end
    end

    context "just past the boundary: not digits" do
      it "refuses \"5x\" at the handler's flush with the exact message, and sends nothing" do
        error_class, message, bytes, calls = flush_with_content_length("5x")
        error_class.should eq "Amber::Server::InvalidContentLength"
        message.should eq "Response Content-Length \"5x\" is not 1*DIGIT within UInt64 " \
                          "(RFC 9110 section 8.6); the response was not sent"
        bytes.should eq ""
        calls.should eq 1_u8
      end

      it "refuses \" 5\" (a leading space)" do
        expect_refused_at_flush(" 5")
      end

      it "refuses \"+5\" (a sign, which String#to_u64? would accept)" do
        expect_refused_at_flush("+5")
      end

      it "refuses \"0x5\" (a prefix)" do
        expect_refused_at_flush("0x5")
      end

      it "refuses \"5_0\" (an underscore)" do
        expect_refused_at_flush("5_0")
      end

      it "refuses \"-1\" (a negative value)" do
        expect_refused_at_flush("-1")
      end

      it "refuses \"\" (no digits)" do
        expect_refused_at_flush("")
      end
    end

    context "just past the boundary: one past UInt64::MAX" do
      it "refuses \"18446744073709551616\"" do
        expect_refused_at_flush("18446744073709551616")
      end
    end

    context "just past the boundary: two values in one field" do
      it "refuses \"5, 5\"" do
        expect_refused_at_flush("5, 5")
      end
    end

    context "just past the boundary: committed by the loop's own close" do
      it "closes the connection with no response bytes when the handler left \"5x\" and a short body buffered" do
        listener = TCPServer.new("127.0.0.1", 0)
        client = TCPSocket.new("127.0.0.1", listener.local_address.port)
        accepted = listener.accept? || raise "no connection accepted"
        accepted.sync = false # as HTTP::Server#handle_client sets it
        client.read_timeout = 5.seconds
        calls = 0_u8
        processor = Amber::Server::RequestLoop.new do |context|
          calls += 1_u8
          context.response.headers["Content-Length"] = "5x"
          context.response.print "01234"
        end
        finished = Channel(Nil).new(1)
        begin
          ::Log.capture("*", :error) do |logs|
            client << FIRST_REQUEST
            client.flush
            spawn do
              processor.process(accepted)
            ensure
              finished.send(nil)
            end
            select
            when finished.receive
            when timeout(10.seconds)
              fail "the loop kept the connection open after its close raised"
            end
            logs.check("the loop's close raised InvalidContentLength for \"5x\"") do |entry|
              error = entry.exception
              entry.message == "Response output raised while closing" && !error.nil? &&
                error.class.name == "Amber::Server::InvalidContentLength" &&
                error.message == invalid_length_message("5x")
            end
          end
          accepted.close rescue IO::Error
          client.gets_to_end.should eq ""
          calls.should eq 1_u8
        ensure
          client.close
          listener.close
        end
      end
    end
  end
{% end %}
