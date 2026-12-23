require "../../spec_helper"
require "../../support/http2_test_client"
require "log/spec"

# What an HTTP/2 response sends as DATA: nothing for HEAD (RFC 9110 section
# 9.3.2, #2003), at most the committed `content-length` (RFC 9113 section
# 8.1.1, #2004; decision 0034), a reset in place of END_STREAM for a body
# short of it (#2036), and nothing for a 204 or 304 (RFC 9110 sections
# 15.3.5 and 15.4.5, #2037; decision 0035). A `content-length` that is not
# 1*DIGIT within `UInt64` is never sent (RFC 9110 section 8.6, #2038;
# decision 0036).

# The handlers of this file, by path. Each refusal a handler rescues goes to
# `#list_of_refusals`, so a spec waits on it instead of on timing.
private class BodyLimitsHandler
  include HTTP::Handler

  TEN_BYTES = "0123456789"

  getter list_of_refusals = Channel(Exception).new(8)
  # What each handler's own `response.close` ended with: `nil` when it
  # returned, else the error it raised.
  getter list_of_close_results = Channel(Exception?).new(8)
  # A file /grown_file reads, which grows between its stat and its copy.
  property grown_file_path = ""
  # The `Content-Length` field /declared_length and /declared_length_at_close
  # write themselves, and the body they print.
  property declared_length_field = ""
  property declared_length_body = ""

  def call(context : HTTP::Server::Context) : Nil
    response = context.response
    case context.request.path
    when "/ten"
      response.print TEN_BYTES
    when "/huge"
      response.write(Bytes.new(70_000, 'x'.ord.to_u8))
    when "/flush_then_more"
      response.print "01234"
      response.flush
      response.print "56789"
    when "/length_5_body_5"
      response.content_length = 5
      response.print "01234"
    when "/length_5_body_6_left_buffered"
      # The excess stays in the output's buffer; the server's own close,
      # after this handler returns, is the call that carries it.
      response.content_length = 5
      response.print "012345"
    when "/length_5_body_6"
      response.content_length = 5
      refusing { response.print "012345"; response.flush }
    when "/length_5_one_write_70000"
      response.content_length = 5
      refusing { response.write(Bytes.new(70_000, 'x'.ord.to_u8)) }
    when "/length_0_body_1"
      response.content_length = 0
      refusing { response.print "x"; response.flush }
    when "/length_changed_after_commit"
      response.content_length = 5
      response.print "01"
      response.flush
      # `content_length=` refuses once the head is committed; the field
      # itself can still be changed.
      response.headers["Content-Length"] = "10"
      refusing { response.print "2345"; response.flush }
    when "/reset_before_commit"
      response.content_length = 5
      response.print "dropped"
      response.reset
      response.print "kept"
    when "/reset_after_commit"
      response.content_length = 5
      response.print "01"
      response.flush
      begin
        response.reset
      rescue error : IO::Error
        list_of_refusals.send(error)
      end
      response.print "234"
    when "/write_after_refusal"
      response.content_length = 5
      refusing { response.print "012345"; response.flush }
      refusing { response.print "6"; response.flush }
    when "/head_length_5_body_10"
      response.content_length = 5
      response.print TEN_BYTES
    when "/body"
      # ?status=, ?length= (the content-length set), ?print= (the body),
      # ?close=handler (the handler closes the response itself) and
      # ?reset=handler (the handler flushes, resets the stream, then closes).
      params = context.request.query_params
      response.status_code = params.fetch("status", "200").to_i
      if length = params["length"]?
        response.content_length = length.to_u64
      end
      text = params.fetch("print", "")
      if params["reset"]? == "handler"
        closing(response) do
          response.print text
          response.flush
          response.as(Amber::HTTP2::StreamResponse).reset_stream_with_internal_error
        end
      elsif params["close"]? == "handler"
        closing(response) { response.print text }
      else
        response.print text
      end
    when "/huge_body"
      response.status_code = context.request.query_params.fetch("status", "200").to_i
      closing(response) { response.write(Bytes.new(70_000, 'x'.ord.to_u8)) }
    when "/declared_length"
      # ?status= sets the status before the field is committed.
      response.status_code = context.request.query_params.fetch("status", "200").to_i
      response.headers["Content-Length"] = declared_length_field
      refusing { response.print declared_length_body; response.flush }
    when "/declared_length_at_close"
      # The server's own close commits the headers.
      response.headers["Content-Length"] = declared_length_field
      response.print declared_length_body
    when "/grown_file"
      # What HTTP::StaticFileHandler does: the length from the stat, then
      # a copy of the file, which grew in between.
      response.content_length = File.info(grown_file_path).size
      File.open(grown_file_path, "a", &.print("!"))
      refusing do
        File.open(grown_file_path) { |file| IO.copy(file, response) }
        response.close
      end
    end
  end

  private def refusing(&) : Nil
    yield
  rescue error : Amber::Server::ResponseLengthExceeded
    list_of_refusals.send(error)
  rescue error : ArgumentError
    # `Amber::Server::InvalidContentLength`, matched by its parent so this
    # file still compiles against a parent commit without it.
    list_of_refusals.send(error)
  end

  # Runs the block, closes *response* and reports how the close ended.
  private def closing(response : HTTP::Server::Response, &) : Nil
    yield
    response.close
    list_of_close_results.send(nil)
  rescue error
    list_of_close_results.send(error)
  end
end

# Serves *handler* with a `DualProtocolServer` on a loopback port and gives
# the block an h2c client. With `AMBER_SERVER_REQUEST_SLOTS_ENABLED=true`
# (the suite's slots-on run) responses take their buffers from a slot pool.
private def with_h2c_client(handler : HTTP::Handler, &) : Nil
  pool = nil
  if ENV["AMBER_SERVER_REQUEST_SLOTS_ENABLED"]? == "true"
    pool = Amber::Server::RequestSlotPool.new(64, Amber::Server::RequestSlotPool::DEFAULT_BUFFER_BYTESIZE, poison_on_release: true)
  end
  buffer_bytesize = pool ? pool.buffer_bytesize : Amber::Server::RequestSlotPool::DEFAULT_BUFFER_BYTESIZE
  server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new, pool, buffer_bytesize)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "response body limits server") { server.listen }
  socket = TCPSocket.new("127.0.0.1", address.port)
  client = HTTP2TestClient.new(socket)
  begin
    yield client
  ensure
    client.close
    server.close unless server.closed?
  end
end

private def next_refusal(handler : BodyLimitsHandler) : Exception
  select
  when error = handler.list_of_refusals.receive
    error
  when timeout(10.seconds)
    fail "the handler saw no refusal (ResponseLengthExceeded, InvalidContentLength or IO::Error) within 10 seconds"
  end
end

private def refusal_message(excess : UInt32) : String
  unit = excess == 1_u32 ? "byte" : "bytes"
  "Response body passed its declared Content-Length by #{excess} #{unit}; the excess was not sent and the HTTP/2 stream was reset"
end

private def expect_refusal(error : Exception, excess : UInt32) : Nil
  error.should be_a Amber::Server::ResponseLengthExceeded
  if error.is_a?(Amber::Server::ResponseLengthExceeded)
    error.excess.should eq excess
    error.message.should eq refusal_message(excess)
  end
end

# What the handler's own `response.close` ended with, waiting at most 10
# seconds.
private def next_close_result(handler : BodyLimitsHandler) : Exception?
  select
  when result = handler.list_of_close_results.receive
    result
  when timeout(10.seconds)
    fail "the handler's response.close did not end within 10 seconds"
  end
end

# Names the class by its name and reads `missing` through `responds_to?`,
# so this file also compiles against a `src/` without
# `Amber::Server::ResponseLengthShort`, where these assertions fail.
private def expect_short(error : Exception?, missing : UInt64) : Nil
  error.class.name.should eq "Amber::Server::ResponseLengthShort"
  error.should be_a IO::Error
  unit = missing == 1_u64 ? "byte" : "bytes"
  error.try(&.message).should eq "Response body ended #{missing} #{unit} short of its declared Content-Length; the HTTP/2 stream was reset"
  if error.responds_to?(:missing)
    error.missing.should eq missing
  else
    fail "#{error.class.name} has no missing byte count"
  end
end

private INTERNAL_ERROR_CODE = Mica::HTTP2::ErrorCode::InternalError.value

# The message of the `Amber::Server::InvalidContentLength` raised for *value*.
private def invalid_length_message(value : String) : String
  "Response Content-Length #{value.inspect} is not 1*DIGIT within UInt64 " \
  "(RFC 9110 section 8.6); the response was not sent"
end

# Fails unless the handler's refusal channel is empty.
private def expect_no_refusal(handler : BodyLimitsHandler) : Nil
  select
  when error = handler.list_of_refusals.receive
    fail "the handler saw #{error.class}: #{error.message}"
  else
  end
end

# Asserts that a GET whose handler writes `Content-Length: value`, prints
# ten bytes and flushes gets no HEADERS and no DATA, only RST_STREAM
# INTERNAL_ERROR; that the flush raised `InvalidContentLength` with its
# message; and that the connection still answers the next stream. The class
# is matched by name, so this file compiles against a parent without it.
private def expect_refused_content_length(value : String) : Nil
  handler = BodyLimitsHandler.new
  handler.declared_length_field = value
  handler.declared_length_body = BodyLimitsHandler::TEN_BYTES
  with_h2c_client(handler) do |client|
    result = client.response(client.send_request("GET", "/declared_length"))
    error = next_refusal(handler)
    error.class.name.should eq "Amber::Server::InvalidContentLength"
    error.message.should eq invalid_length_message(value)
    result.list_of_headers.should be_empty
    result.count_of_data_frames.should eq 0_u32
    result.body.size.should eq 0
    result.reset_code.should eq INTERNAL_ERROR_CODE
    client.response(client.send_request("GET", "/ten")).body_text.should eq BodyLimitsHandler::TEN_BYTES
  end
end

describe "HTTP/2 response body limits" do
  describe "a response to HEAD (RFC 9110 section 9.3.2, #2003)" do
    it "sends one HEADERS frame with END_STREAM and no DATA for a handler that prints 10 bytes" do
      with_h2c_client(BodyLimitsHandler.new) do |client|
        result = client.response(client.send_request("HEAD", "/ten"))
        result.status.should eq 200
        result.header("content-length").should eq "10"
        result.count_of_data_frames.should eq 0_u32
        result.body.size.should eq 0
        result.ended_by_headers?.should be_true
        result.reset_code.should be_nil
      end
    end

    it "still sends the 10 bytes to a GET of the same route" do
      with_h2c_client(BodyLimitsHandler.new) do |client|
        result = client.response(client.send_request("GET", "/ten"))
        result.status.should eq 200
        result.header("content-length").should eq "10"
        result.body_text.should eq "0123456789"
        result.has_ended?.should be_true
        result.ended_by_headers?.should be_false
        result.reset_code.should be_nil
      end
    end

    context "at the boundary: every way a handler writes a HEAD body" do
      it "sends no DATA for a static file served by Amber::Pipe::Static" do
        directory = File.tempname("amber-h2-head")
        Dir.mkdir(directory)
        begin
          File.write(File.join(directory, "app.js"), "0123456789")
          with_h2c_client(Amber::Pipe::Static.new(directory)) do |client|
            head = client.response(client.send_request("HEAD", "/app.js"))
            head.status.should eq 200
            head.header("content-length").should eq "10"
            head.count_of_data_frames.should eq 0_u32
            head.ended_by_headers?.should be_true
            get = client.response(client.send_request("GET", "/app.js"))
            get.body_text.should eq "0123456789"
          end
        ensure
          FileUtils.rm_rf(directory)
        end
      end

      it "sends no DATA when the body passes the output buffer before the head is decided" do
        with_h2c_client(BodyLimitsHandler.new) do |client|
          result = client.response(client.send_request("HEAD", "/huge"))
          result.status.should eq 200
          result.header("content-length").should be_nil
          result.count_of_data_frames.should eq 0_u32
          result.ended_by_headers?.should be_true
        end
      end

      it "sends no DATA when the handler flushes and then writes more" do
        with_h2c_client(BodyLimitsHandler.new) do |client|
          result = client.response(client.send_request("HEAD", "/flush_then_more"))
          result.status.should eq 200
          result.count_of_data_frames.should eq 0_u32
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
        end
      end
    end

    context "just past the boundary: a HEAD body longer than its content-length" do
      it "applies no content-length limit, since nothing is sent" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("HEAD", "/head_length_5_body_10"))
          result.header("content-length").should eq "5"
          result.count_of_data_frames.should eq 0_u32
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
          select
          when error = handler.list_of_refusals.receive
            fail "a HEAD response raised #{error.message}"
          else
          end
        end
      end
    end
  end

  describe "a committed content-length (RFC 9113 section 8.1.1, #2004)" do
    context "at the boundary: exactly n bytes" do
      it "ends the stream normally at exactly n bytes" do
        with_h2c_client(BodyLimitsHandler.new) do |client|
          result = client.response(client.send_request("GET", "/length_5_body_5"))
          result.header("content-length").should eq "5"
          result.body_text.should eq "01234"
          result.has_ended?.should be_true
          result.reset_code.should be_nil
        end
      end

      it "lets reset clear a length its HEADERS have not sent yet" do
        with_h2c_client(BodyLimitsHandler.new) do |client|
          result = client.response(client.send_request("GET", "/reset_before_commit"))
          result.header("content-length").should eq "4"
          result.body_text.should eq "kept"
          result.has_ended?.should be_true
          result.reset_code.should be_nil
        end
      end
    end

    context "just past the boundary: byte n + 1 and later" do
      it "sends n bytes, resets the stream and raises at byte n + 1" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/length_5_body_6"))
          expect_refusal(next_refusal(handler), 1_u32)
          result.body_text.should eq "01234"
          result.has_ended?.should be_false
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end

      it "sends n bytes and resets the stream when the server's own close carries byte n + 1" do
        with_h2c_client(BodyLimitsHandler.new) do |client|
          result = client.response(client.send_request("GET", "/length_5_body_6_left_buffered"))
          result.header("content-length").should eq "5"
          result.body_text.should eq "01234"
          result.has_ended?.should be_false
          result.reset_code.should eq INTERNAL_ERROR_CODE
          client.response(client.send_request("GET", "/ten")).body_text.should eq "0123456789"
        end
      end

      it "sends n bytes of one write larger than the output buffer" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/length_5_one_write_70000"))
          expect_refusal(next_refusal(handler), 69_995_u32)
          result.body_text.should eq "xxxxx"
          result.has_ended?.should be_false
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end

      it "refuses the first byte of a body declared empty" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/length_0_body_1"))
          expect_refusal(next_refusal(handler), 1_u32)
          result.header("content-length").should eq "0"
          result.count_of_data_frames.should eq 0_u32
          result.has_ended?.should be_false
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end

      it "keeps the length committed by a flush when the handler changes content-length afterward" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/length_changed_after_commit"))
          expect_refusal(next_refusal(handler), 1_u32)
          result.header("content-length").should eq "5"
          result.body_text.should eq "01234"
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end

      it "keeps the status and length committed by a flush when the handler calls reset afterward" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/reset_after_commit"))
          error = next_refusal(handler)
          error.should be_a IO::Error
          error.message.should eq "Headers already sent"
          result.header("content-length").should eq "5"
          result.body_text.should eq "01234"
          result.has_ended?.should be_true
          result.reset_code.should be_nil
        end
      end

      it "refuses every later write the same way and sends none of it" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/write_after_refusal"))
          expect_refusal(next_refusal(handler), 1_u32)
          expect_refusal(next_refusal(handler), 1_u32)
          result.body_text.should eq "01234"
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end

      it "sends the stat's bytes of a file that grew between the stat and the copy" do
        handler = BodyLimitsHandler.new
        path = File.tempname("amber-h2-grown", ".txt")
        File.write(path, "0123456789")
        handler.grown_file_path = path
        begin
          with_h2c_client(handler) do |client|
            result = client.response(client.send_request("GET", "/grown_file"))
            expect_refusal(next_refusal(handler), 1_u32)
            result.header("content-length").should eq "10"
            result.body_text.should eq "0123456789"
            result.reset_code.should eq INTERNAL_ERROR_CODE
            # The connection carries on: the next stream is answered.
            client.response(client.send_request("GET", "/ten")).body_text.should eq "0123456789"
          end
        ensure
          File.delete?(path)
        end
      end
    end
  end

  describe "a body that ends short of its committed content-length (RFC 9113 section 8.1.1, #2036)" do
    context "at the boundary: exactly n bytes, and bodies that are never short" do
      it "ends the stream with END_STREAM after exactly 10 of 10 bytes, with no reset" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?length=10&print=0123456789&close=handler"))
          next_close_result(handler).should be_nil
          result.header("content-length").should eq "10"
          result.body_text.should eq "0123456789"
          result.has_ended?.should be_true
          result.reset_code.should be_nil
        end
      end

      it "ends a body declared empty with one HEADERS frame carrying END_STREAM" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?length=0&close=handler"))
          next_close_result(handler).should be_nil
          result.header("content-length").should eq "0"
          result.count_of_data_frames.should eq 0_u32
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
        end
      end

      it "never counts a HEAD with content-length: 10 and no body as short" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("HEAD", "/body?length=10&close=handler"))
          next_close_result(handler).should be_nil
          result.header("content-length").should eq "10"
          result.count_of_data_frames.should eq 0_u32
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
        end
      end

      it "closes quietly after the handler reset the stream itself, 5 bytes short" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?length=10&print=01234&reset=handler"))
          next_close_result(handler).should be_nil
          result.body_text.should eq "01234"
          result.has_ended?.should be_false
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end

      it "never counts a 304 with content-length: 10 and no body as short" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?status=304&length=10&close=handler"))
          next_close_result(handler).should be_nil
          result.status.should eq 304
          result.header("content-length").should eq "10"
          result.count_of_data_frames.should eq 0_u32
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
        end
      end
    end

    context "just past the boundary: fewer than n bytes" do
      it "sends 5 bytes of the largest legal length, resets the stream and raises with the rest missing" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?length=18446744073709551615&print=01234&close=handler"))
          expect_short(next_close_result(handler), 18446744073709551610_u64)
          result.header("content-length").should eq "18446744073709551615"
          result.body_text.should eq "01234"
          result.has_ended?.should be_false
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end

      it "sends 5 of 10 bytes, resets the stream and raises from close with 5 missing" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?length=10&print=01234&close=handler"))
          expect_short(next_close_result(handler), 5_u64)
          result.header("content-length").should eq "10"
          result.body_text.should eq "01234"
          result.has_ended?.should be_false
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end

      it "sends 9 of 10 bytes, resets the stream and raises from close with 1 missing" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?length=10&print=012345678&close=handler"))
          expect_short(next_close_result(handler), 1_u64)
          result.body_text.should eq "012345678"
          result.has_ended?.should be_false
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end

      it "sends the HEADERS and no DATA for 0 of 10 bytes, resets the stream and raises with 10 missing" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?length=10&close=handler"))
          expect_short(next_close_result(handler), 10_u64)
          result.status.should eq 200
          result.header("content-length").should eq "10"
          result.count_of_data_frames.should eq 0_u32
          result.ended_by_headers?.should be_false
          result.has_ended?.should be_false
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end

      it "resets the stream when the server closes a handler's 5 of 10 bytes, and the connection carries on" do
        with_h2c_client(BodyLimitsHandler.new) do |client|
          result = client.response(client.send_request("GET", "/body?length=10&print=01234"))
          result.body_text.should eq "01234"
          result.has_ended?.should be_false
          result.reset_code.should eq INTERNAL_ERROR_CODE
          client.response(client.send_request("GET", "/ten")).body_text.should eq "0123456789"
        end
      end

      it "resets the stream when the server closes a handler's 0 of 10 bytes" do
        with_h2c_client(BodyLimitsHandler.new) do |client|
          result = client.response(client.send_request("GET", "/body?length=10"))
          result.count_of_data_frames.should eq 0_u32
          result.has_ended?.should be_false
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end
    end
  end

  describe "a 204 or 304 response (RFC 9110 sections 15.3.5 and 15.4.5, #2037)" do
    context "at the boundary: the statuses that keep their body or their length field" do
      it "sends the body of a 200 from the same route (golden case)" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?status=200&print=x&close=handler"))
          next_close_result(handler).should be_nil
          result.status.should eq 200
          result.body_text.should eq "x"
          result.has_ended?.should be_true
          result.ended_by_headers?.should be_false
        end
      end

      it "still sends the body of a 205, the next status" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?status=205&print=x&close=handler"))
          next_close_result(handler).should be_nil
          result.status.should eq 205
          result.body_text.should eq "x"
          result.has_ended?.should be_true
        end
      end

      it "keeps a 304's content-length: 10 on HEADERS with END_STREAM" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?status=304&length=10&close=handler"))
          next_close_result(handler).should be_nil
          result.header("content-length").should eq "10"
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
        end
      end
    end

    context "just past the boundary: a body written to a 204 or 304" do
      it "sends one HEADERS frame with END_STREAM, no DATA and no content-length for a 204 that prints x" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?status=204&print=x&close=handler"))
          next_close_result(handler).should be_nil
          result.status.should eq 204
          result.header("content-length").should be_nil
          result.count_of_data_frames.should eq 0_u32
          result.body.size.should eq 0
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
        end
      end

      it "removes the content-length: 1 a 204's handler set" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?status=204&length=1&print=x&close=handler"))
          next_close_result(handler).should be_nil
          result.header("content-length").should be_nil
          result.count_of_data_frames.should eq 0_u32
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
        end
      end

      it "sends no DATA and raises nothing for a 204 body past the output buffer (70,000 bytes)" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/huge_body?status=204"))
          next_close_result(handler).should be_nil
          result.status.should eq 204
          result.header("content-length").should be_nil
          result.count_of_data_frames.should eq 0_u32
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
        end
      end

      it "sends one HEADERS frame with END_STREAM and no DATA for a 304 that prints x" do
        handler = BodyLimitsHandler.new
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/body?status=304&print=x&close=handler"))
          next_close_result(handler).should be_nil
          result.status.should eq 304
          result.count_of_data_frames.should eq 0_u32
          result.body.size.should eq 0
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
        end
      end
    end
  end

  describe "a content-length that is not 1*DIGIT within UInt64 (RFC 9110 section 8.6, #2038)" do
    context "at the boundary: the smallest, largest and zero-padded values are sent as written" do
      it "sends \"0\" and ends the stream" do
        handler = BodyLimitsHandler.new
        handler.declared_length_field = "0"
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/declared_length"))
          result.status.should eq 200
          result.header("content-length").should eq "0"
          result.body.size.should eq 0
          result.has_ended?.should be_true
          result.reset_code.should be_nil
          expect_no_refusal(handler)
        end
      end

      it "sends \"18446744073709551615\" in the HEADERS of a HEAD" do
        handler = BodyLimitsHandler.new
        handler.declared_length_field = "18446744073709551615"
        handler.declared_length_body = "abc"
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("HEAD", "/declared_length"))
          result.status.should eq 200
          result.header("content-length").should eq "18446744073709551615"
          result.count_of_data_frames.should eq 0_u32
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
          expect_no_refusal(handler)
        end
      end

      it "sends \"007\" (1*DIGIT allows leading zeros) with its 7 bytes" do
        handler = BodyLimitsHandler.new
        handler.declared_length_field = "007"
        handler.declared_length_body = "0123456"
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/declared_length"))
          result.header("content-length").should eq "007"
          result.body_text.should eq "0123456"
          result.has_ended?.should be_true
          result.reset_code.should be_nil
          expect_no_refusal(handler)
        end
      end

      it "limits a body declared \"007\" to 7 bytes" do
        handler = BodyLimitsHandler.new
        handler.declared_length_field = "007"
        handler.declared_length_body = "01234567"
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/declared_length"))
          expect_refusal(next_refusal(handler), 1_u32)
          result.header("content-length").should eq "007"
          result.body_text.should eq "0123456"
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end
    end

    context "golden: content_length = 5" do
      it "sends \"5\" and the five bytes, as before" do
        with_h2c_client(BodyLimitsHandler.new) do |client|
          result = client.response(client.send_request("GET", "/length_5_body_5"))
          result.status.should eq 200
          result.header("content-length").should eq "5"
          result.body_text.should eq "01234"
          result.has_ended?.should be_true
          result.reset_code.should be_nil
        end
      end
    end

    context "just past the boundary: not digits" do
      it "refuses \"5x\" at the handler's flush with the exact message, and sends only RST_STREAM" do
        handler = BodyLimitsHandler.new
        handler.declared_length_field = "5x"
        handler.declared_length_body = BodyLimitsHandler::TEN_BYTES
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/declared_length"))
          error = next_refusal(handler)
          error.class.name.should eq "Amber::Server::InvalidContentLength"
          error.should be_a ArgumentError
          error.message.should eq "Response Content-Length \"5x\" is not 1*DIGIT within UInt64 " \
                                  "(RFC 9110 section 8.6); the response was not sent"
          result.list_of_headers.should be_empty
          result.count_of_data_frames.should eq 0_u32
          result.reset_code.should eq INTERNAL_ERROR_CODE
        end
      end

      it "refuses \" 5\" (a leading space)" do
        expect_refused_content_length(" 5")
      end

      it "refuses \"+5\" (a sign, which String#to_u64? would accept)" do
        expect_refused_content_length("+5")
      end

      it "refuses \"0x5\" (a prefix)" do
        expect_refused_content_length("0x5")
      end

      it "refuses \"5_0\" (an underscore)" do
        expect_refused_content_length("5_0")
      end

      it "refuses \"-1\" (a negative value)" do
        expect_refused_content_length("-1")
      end

      it "refuses \"\" (no digits)" do
        expect_refused_content_length("")
      end
    end

    context "just past the boundary: one past UInt64::MAX" do
      it "refuses \"18446744073709551616\"" do
        expect_refused_content_length("18446744073709551616")
      end
    end

    context "just past the boundary: two values in one field" do
      it "refuses \"5, 5\"" do
        expect_refused_content_length("5, 5")
      end
    end

    context "a 204, whose content-length is removed before the check (#2037)" do
      it "sends a 204 whose handler set \"5x\" without the field, and refuses nothing" do
        handler = BodyLimitsHandler.new
        handler.declared_length_field = "5x"
        handler.declared_length_body = "x"
        with_h2c_client(handler) do |client|
          result = client.response(client.send_request("GET", "/declared_length?status=204"))
          result.status.should eq 204
          result.header("content-length").should be_nil
          result.count_of_data_frames.should eq 0_u32
          result.ended_by_headers?.should be_true
          result.reset_code.should be_nil
          expect_no_refusal(handler)
        end
      end
    end

    context "just past the boundary: committed by the server's own close" do
      it "resets the stream with INTERNAL_ERROR and sends no HEADERS when the handler left \"5x\" and a short body buffered" do
        handler = BodyLimitsHandler.new
        handler.declared_length_field = "5x"
        handler.declared_length_body = "01234"
        ::Log.capture("*", :error) do |logs|
          with_h2c_client(handler) do |client|
            result = client.response(client.send_request("GET", "/declared_length_at_close"))
            result.list_of_headers.should be_empty
            result.count_of_data_frames.should eq 0_u32
            result.reset_code.should eq INTERNAL_ERROR_CODE
            expect_no_refusal(handler)
            logs.check("the server's close raised InvalidContentLength for \"5x\"") do |entry|
              error = entry.exception
              entry.message.ends_with?(": the response could not end") && !error.nil? &&
                error.class.name == "Amber::Server::InvalidContentLength" &&
                error.message == invalid_length_message("5x")
            end
            # The connection carries on: the next stream is answered.
            client.response(client.send_request("GET", "/ten")).body_text.should eq BodyLimitsHandler::TEN_BYTES
          end
        end
      end
    end
  end
end
