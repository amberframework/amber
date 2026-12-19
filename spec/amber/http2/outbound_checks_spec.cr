require "../../spec_helper"
require "../../support/http2_test_client"

# Send through a live Amber stream. Record the exception at the sending end
# so a peer rejecting a malformed message cannot pass as a local refusal.
private class OutboundChecksHandler
  include HTTP::Handler

  getter refusal = Channel(ArgumentError).new(1)

  def call(context : HTTP::Server::Context) : Nil
    response = context.response
    raise "expected an HTTP/2 response" unless response.is_a?(Amber::HTTP2::StreamResponse)
    stream = response.stream
    case context.request.path
    when "/cr", "/lf", "/nul"
      value = case context.request.path
              when "/cr" then "a\rb"
              when "/lf" then "a\nb"
              else            "a\0b"
              end
      # HTTP::Headers validates on assignment but retains the array. An
      # action can still change a value before the encoder reads it.
      list_of_values = ["ab"]
      response.headers["x-proof"] = list_of_values
      list_of_values[0] = value
    when "/101"
      response.status_code = 101
    when "/trailers"
      response.print "a"
      response.flush
      # Amber has no response trailer setter. Use the same core, stream
      # and lock that ServeConnection uses to send the response.
      connection = stream.@connection
      connection.@lock.synchronize do
        connection.@core.send_trailers(stream.id, [Mica::HPACK::Header.new(":status", "200")])
      end
      return
    when "/excess"
      # StreamResponse already caps writes. Send the second part through
      # Stream to exercise the independent check below that cap.
      response.content_length = 5
      response.print "a"
      response.flush
      stream.send_response_body("bcdef".to_slice, true)
      return
    else
      response.headers["x-proof"] = "ab"
      response.content_length = 5
      response.print "abcde"
      return
    end
    response.print "abcde"
    response.flush
  rescue error : ArgumentError
    refusal.send(error)
    raise error
  ensure
    refusal.close
  end
end

# Serves *handler* with a `DualProtocolServer` on a loopback port and gives
# the block an h2c client. With `AMBER_SERVER_REQUEST_SLOTS_ENABLED=true`
# (the suite's slots-on run) responses take their buffers from a slot pool.
private def with_h2c_client(handler : OutboundChecksHandler, & : HTTP2TestClient ->) : Nil
  pool = nil
  if ENV["AMBER_SERVER_REQUEST_SLOTS_ENABLED"]? == "true"
    pool = Amber::Server::RequestSlotPool.new(64, Amber::Server::RequestSlotPool::DEFAULT_BUFFER_BYTESIZE, poison_on_release: true)
  end
  buffer_bytesize = pool ? pool.buffer_bytesize : Amber::Server::RequestSlotPool::DEFAULT_BUFFER_BYTESIZE
  server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new, pool, buffer_bytesize)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "outbound checks server") { server.listen }
  socket = TCPSocket.new("127.0.0.1", address.port)
  client = HTTP2TestClient.new(socket)
  begin
    yield client
  ensure
    client.close
    server.close unless server.closed?
  end
end

private def expect_outbound_refusal(path : String, message : String, sent_body : String) : Nil
  handler = OutboundChecksHandler.new
  with_h2c_client(handler) do |client|
    stream_id = client.send_request("GET", path)
    select
    when error = handler.refusal.receive?
      fail "the HTTP/2 sender accepted #{path}" unless error
      error.message.should eq message
    when timeout(10.seconds)
      fail "the HTTP/2 handler did not finish #{path}"
    end
    result = client.response(stream_id)
    result.reset_code.should eq Mica::HTTP2::ErrorCode::InternalError.value
    result.has_ended?.should be_false
    result.header("x-proof").should be_nil
    result.body_text.should eq sent_body
    if sent_body.empty?
      result.list_of_headers.should be_empty
    else
      result.list_of_statuses.should eq [200]
    end

    # A legal field and exactly five bytes still complete on the same connection.
    next_result = client.response(client.send_request("GET", "/valid"))
    next_result.status.should eq 200
    next_result.header("x-proof").should eq "ab"
    next_result.body_text.should eq "abcde"
    next_result.has_ended?.should be_true
    next_result.reset_code.should be_nil
  end
end

describe "HTTP/2 outbound checks on an Amber stream" do
  {"/cr", "/lf", "/nul"}.each do |path|
    it "refuses the field value at #{path} before sending headers" do
      expect_outbound_refusal(path, "Cannot send a response on stream 1: Field x-proof has a NUL, CR or LF in its value", "")
    end
  end

  it "refuses :status in trailers after the first DATA byte" do
    expect_outbound_refusal("/trailers", "Cannot send trailers on stream 1: Pseudo-header field :status in trailers", "a")
  end

  it "refuses 101 before sending an informational response" do
    expect_outbound_refusal("/101", "Cannot send a response on stream 1: :status 101 is not allowed in HTTP/2 (RFC 9113 section 8.6)", "")
  end

  it "refuses the DATA write that would send byte six of five" do
    expect_outbound_refusal("/excess", "Cannot send DATA on stream 1: content-length 5 declared, 1 bytes sent and 5 more asked (RFC 9113 section 8.1.1)", "a")
  end
end
