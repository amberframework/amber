require "../../spec_helper"
require "../../support/http2_test_client"

# Records what each request's response looked like when its handler began.
private class ResponseReuseSpecHandler
  include HTTP::Handler

  # The response object of each request, in order.
  getter list_of_responses = [] of HTTP::Server::Response
  # What the /clean handler found on its fresh response.
  getter list_of_observations = [] of String
  # A response a handler wrongly kept after its request (see /keep).
  property kept_response : HTTP::Server::Response? = nil
  # What /second saw when it wrote through the response /keep kept.
  getter list_of_stale_writes = [] of String

  def call(context : HTTP::Server::Context)
    response = context.response
    @list_of_responses << response
    case context.request.path
    when "/dirty"
      response.status_code = 201
      response.status_message = "Made"
      response.headers["X-Once"] = "yes"
      response.headers["Content-Type"] = "text/plain"
      response.cookies << HTTP::Cookie.new("session", "abc")
      response.upgrade_handler = ->(_io : IO) { }
      response.print "dirty body"
    when "/keep"
      @kept_response = response
      response.print "kept"
    when "/second"
      # Stands in for a fiber of /keep's request that outlived it and still
      # holds that request's response.
      if kept = @kept_response
        kept.headers["X-Leaked"] = "stale"
        kept.cookies << HTTP::Cookie.new("leaked", "stale")
        begin
          kept.print "stale "
          @list_of_stale_writes << "written"
        rescue error : IO::Error
          @list_of_stale_writes << "raised"
        end
      end
      response.print "second"
    when "/clean"
      @list_of_observations << [response.status_code, response.status_message.inspect, response.headers.empty?,
                                response.cookies.size, response.closed?, response.upgrade_handler.nil?,
                                response.headers_sent?].join(" ")
      response.print "clean"
    end
  end
end

# Serves one connection with *handler* and *response_pool*, and yields the
# client and the server side of it; returns once the connection is over.
private def serving_one_connection(handler : HTTP::Handler, response_pool : Amber::HTTP2::ResponsePool, &)
  listener = TCPServer.new("127.0.0.1", 0)
  begin
    client_socket = TCPSocket.new("127.0.0.1", listener.local_address.port)
    client_socket.tcp_nodelay = true
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    connection = Amber::HTTP2::ServeConnection.new(listener.accept, handler, policy, response_pool)
    has_ended = Channel(Nil).new(1)
    spawn(name: "http2 reuse spec connection") do
      connection.perform
      has_ended.send(nil)
    end
    client = HTTP2TestClient.new(client_socket)
    yield client, connection
    client.close
    select
    when has_ended.receive
    when timeout(10.seconds)
      raise "the connection did not end"
    end
  ensure
    listener.close
  end
end

# Waits until the block returns true, for at most a second.
private def wait_until_reuse_spec(&) : Nil
  deadline = Time.instant + 1.second
  until yield
    raise "condition not reached within a second" if Time.instant > deadline
    sleep 2.milliseconds
  end
end

private def serving_reuse_specs(handler : HTTP::Handler, &)
  server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "http2 reuse spec server") { server.listen }
  begin
    socket = TCPSocket.new("127.0.0.1", address.port)
    socket.tcp_nodelay = true
    client = HTTP2TestClient.new(socket)
    yield client
    client.close
  ensure
    server.close unless server.closed?
  end
end

describe "Amber::HTTP2 response reuse on one connection" do
  it "gives each request on a connection its own response, with nothing of the last one on it" do
    handler = ResponseReuseSpecHandler.new
    serving_reuse_specs(handler) do |client|
      dirty = client.response(client.send_request("GET", "/dirty"))
      dirty.status.should eq 201
      dirty.header("x-once").should eq "yes"
      dirty.header("set-cookie").should_not be_nil

      clean = client.response(client.send_request("GET", "/clean"))
      clean.status.should eq 200
      clean.header("x-once").should be_nil
      clean.header("set-cookie").should be_nil
      clean.header("content-type").should be_nil
      clean.body_text.should eq "clean"
    end
    handler.list_of_responses.size.should eq 2
    handler.list_of_responses[1].should_not be(handler.list_of_responses[0])
    handler.list_of_observations.should eq ["200 \"OK\" true 0 false true false"]
  end

  it "leaves a finished response closed for good, so writing to it raises" do
    handler = ResponseReuseSpecHandler.new
    serving_reuse_specs(handler) do |client|
      client.response(client.send_request("GET", "/keep")).body_text.should eq "kept"
      kept = handler.kept_response.should_not be_nil
      kept.closed?.should be_true
      expect_raises(IO::Error, /\AClosed stream\z/) { kept.print "written after the request ended" }
      expect_raises(Amber::HTTP2::StreamClosedError, "This HTTP/2 response is finished") { kept.as(Amber::HTTP2::StreamResponse).stream }
      # The next request still starts clean.
      client.response(client.send_request("GET", "/clean")).body_text.should eq "clean"
    end
    handler.list_of_observations.should eq ["200 \"OK\" true 0 false true false"]
  end

  it "lets a response kept from one request reach no later request on the connection" do
    handler = ResponseReuseSpecHandler.new
    serving_reuse_specs(handler) do |client|
      client.response(client.send_request("GET", "/keep")).body_text.should eq "kept"
      # The connection takes back /keep's response and output meanwhile.
      sleep 50.milliseconds
      second = client.response(client.send_request("GET", "/second"))
      second.status.should eq 200
      second.header("x-leaked").should be_nil
      second.header("set-cookie").should be_nil
      second.body_text.should eq "second"
    end
    handler.list_of_stale_writes.should eq ["raised"]
  end

  it "gives each of two requests in flight at once its own response" do
    handler = ResponseReuseSpecHandler.new
    serving_reuse_specs(handler) do |client|
      first = client.send_request("GET", "/clean")
      second = client.send_request("GET", "/clean")
      client.response(first).body_text.should eq "clean"
      client.response(second).body_text.should eq "clean"
    end
    handler.list_of_observations.should eq ["200 \"OK\" true 0 false true false"] * 2
  end
end

module Amber::HTTP2
  describe StreamResponse do
    it "is made without the output stdlib's constructor would make and drop" do
      policy = ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
      connection = ServeConnection.new(IO::Memory.new, ResponseReuseSpecHandler.new, policy)
      stream = Stream.new(connection, 1, [] of ::Mica::HPACK::Header, false)
      output = StreamResponse::StreamOutput.new(stream)
      StreamResponse.new(stream, output)
      # Fibers left by earlier specs may allocate meanwhile, so the
      # smallest of several measurements counts.
      list_of_bytesizes = Array.new(5) do
        before = GC.stats.total_bytes
        StreamResponse.new(stream, output)
        GC.stats.total_bytes - before
      end
      response = StreamResponse.new(stream, output)
      # The response, its headers and its output handle: stdlib's own
      # `Output` alone would add more than this.
      list_of_bytesizes.min.should be < instance_sizeof(StreamResponse) + instance_sizeof(StreamResponse::OutputHandle) + 64
      response.version.should eq "HTTP/2"
      response.status_code.should eq 200
      response.output.should be_a(StreamResponse::OutputHandle)
    end
  end

  describe Stream do
    it "lowercases common response field names into shared Strings" do
      Stream.lowercase_name("Content-Type").should be(Stream.lowercase_name("Content-Type"))
      Stream.lowercase_name("Content-Type").should eq "content-type"
      Stream.lowercase_name("X-Custom-Thing").should eq "x-custom-thing"
      Stream.lowercase_name("already-lower").should eq "already-lower"
    end
  end
end

module Amber::HTTP2
  # Marks its own stream reset, as a client's RST_STREAM would, and returns
  # without closing the response.
  private class ResetOwnStreamSpecHandler
    include ::HTTP::Handler

    def call(context : ::HTTP::Server::Context)
      context.response.as(StreamResponse).stream.mark_reset
    end
  end

  private def self.new_spare_spec_connection(response_pool : ResponsePool, socket : IO = IO::Memory.new) : ServeConnection
    policy = ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    ServeConnection.new(socket, ResetOwnStreamSpecHandler.new, policy, response_pool)
  end

  private def self.new_spare_spec_stream(connection : ServeConnection, stream_id : Int32) : Stream
    list_of_headers = [::Mica::HPACK::Header.new(":method", "GET"), ::Mica::HPACK::Header.new(":scheme", "http"),
                       ::Mica::HPACK::Header.new(":authority", "localhost"), ::Mica::HPACK::Header.new(":path", "/")]
    Stream.new(connection, stream_id, list_of_headers, false)
  end

  describe ServeConnection do
    describe "spare output" do
      it "keeps a finished request's output for the next request, and clears it when that request takes it" do
        pool = ResponsePool.new
        connection = new_spare_spec_connection(pool)
        first = connection.take_response(new_spare_spec_stream(connection, 1))
        connection.give_back_response(first)
        spare = connection.spare_output.should_not be_nil

        second = connection.take_response(new_spare_spec_stream(connection, 3))
        connection.spare_output.should be_nil
        # A request in flight meanwhile gets an output of its own.
        third = connection.take_response(new_spare_spec_stream(connection, 5))
        second.should_not be(first)
        connection.give_back_response(second)
        connection.spare_output.should be(spare)
        connection.give_back_response(third)
        connection.spare_output.should be(spare)
        pool.idle_count.should eq 1
      end

      it "keeps nothing of the finished response on the spare output" do
        connection = new_spare_spec_connection(ResponsePool.new)
        finished = connection.take_response(new_spare_spec_stream(connection, 1))
        finished.headers["X-Once"] = "yes"
        finished.upgrade_handler = ->(_io : IO) { }
        connection.give_back_response(finished)

        spare = connection.spare_output.should_not be_nil
        spare.response?.should be_nil
        finished.closed?.should be_true
      end

      it "gives the output to the pool, not to the connection, once the connection is over" do
        pool = ResponsePool.new
        connection = new_spare_spec_connection(pool)
        # The empty socket ends at once.
        connection.perform
        connection.over?.should be_true

        finished = connection.take_response(new_spare_spec_stream(connection, 1))
        connection.give_back_response(finished)
        connection.spare_output.should be_nil
        pool.idle_count.should eq 1
      end

      it "keeps no output of a response whose stream was reset before it closed" do
        pool = ResponsePool.new
        connection = new_spare_spec_connection(pool)
        new_spare_spec_stream(connection, 1).serve(ResetOwnStreamSpecHandler.new)
        connection.spare_output.should be_nil
        pool.idle_count.should eq 0
      end

      it "gives a tunnel's output back to the pool at the hand-off, not to the connection as its spare" do
        pool = ResponsePool.new
        connection = new_spare_spec_connection(pool)
        tunneled = connection.take_response(new_spare_spec_stream(connection, 1))
        output = tunneled.@original_output.as(StreamResponse::PooledStreamOutput)
        connection.give_back_response_before_tunnel(tunneled).should be_true
        connection.spare_output.should be_nil
        pool.idle_count.should eq 1
        tunneled.closed?.should be_true
        expect_raises(IO::Error, /\AClosed stream\z/) { tunneled.print "written after the hand-off" }

        # The connection's next stream takes that output from the pool.
        connection.take_response(new_spare_spec_stream(connection, 3)).@original_output.should be(output)
        pool.idle_count.should eq 0
      end

      it "returns the spare output to the pool when the connection ends" do
        pool = ResponsePool.new
        handler = ResponseReuseSpecHandler.new
        serving_one_connection(handler, pool) do |client, connection|
          client.response(client.send_request("GET", "/clean")).body_text.should eq "clean"
          wait_until_reuse_spec { !connection.spare_output.nil? }
          pool.idle_count.should eq 0
        end
        pool.idle_count.should eq 1
      end
    end
  end
end
