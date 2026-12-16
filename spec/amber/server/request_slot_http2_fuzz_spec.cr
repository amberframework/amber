# The HTTP/2 leak fuzz of design AC12, section 4: no byte of request A
# reaches request B, in either direction, through a reused response slot or
# pooled output, a kept response, or a write still in flight on a stream
# that was reset, aborted or finished.
#
# `AMBER_SLOT_FUZZ_PAIRS` sets the number of random pairs (10,000 when
# unset); `AMBER_SLOT_FUZZ_SEED` replays a run, whose seed every run prints.
# Built with `--release`, the servers do not poison returned slots.
require "../../spec_helper"
require "../../support/http2_test_client"
require "../../support/slot_fuzz_records"

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  private module H2SlotFuzz
    SECRET_ALPHABET = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    POISONING       = {{ !flag?(:release) }}
    BUFFER_BYTESIZE = 4096
    # Streams one client connection carries before the run opens a new one,
    # so the client's record of finished streams stays small.
    STREAMS_PER_CONNECTION = 200
    INTERNAL_ERROR         = ::Mica::HTTP2::ErrorCode::InternalError.value.to_u32
    STATUS_500_BODY        = "500 Internal Server Error\n"

    class Failure < Exception
    end

    @@seed : UInt64? = nil

    def self.pair_count : Int32
      ENV["AMBER_SLOT_FUZZ_PAIRS"]?.try(&.to_i) || 10_000
    end

    def self.seed : UInt64
      @@seed ||= begin
        chosen = ENV["AMBER_SLOT_FUZZ_SEED"]?.try(&.to_u64) || Random::Secure.rand(UInt64)
        STDOUT.puts "\nHTTP/2 request slot fuzz seed: #{chosen} (replay with AMBER_SLOT_FUZZ_SEED=#{chosen})"
        chosen
      end
    end

    def self.secret(random : Random) : String
      String.new(32) do |buffer|
        32.times { |index| buffer[index] = SECRET_ALPHABET.byte_at(random.rand(SECRET_ALPHABET.bytesize)) }
        {32, 32}
      end
    end

    # The response body a fuzz request asks for: its secret repeated to
    # *length* bytes.
    def self.content(secret : String, length : Int32) : String
      (secret * (length // secret.bytesize + 1)).byte_slice(0, length)
    end

    # Whether any 8-byte window of *secret* appears in *haystack*.
    def self.leaks?(secret : String, haystack : String) : Bool
      (0..secret.bytesize - 8).any? { |start| haystack.includes?(secret.byte_slice(start, 8)) }
    end

    def self.pool(count : UInt16) : Amber::Server::RequestSlotPool
      Amber::Server::RequestSlotPool.new(count, BUFFER_BYTESIZE.to_u32, poison_on_release: POISONING)
    end

    # Waits until the block returns true; raises `Failure` with *message*
    # after *timeout*.
    def self.await(message : String, timeout : Time::Span = 5.seconds, &) : Nil
      deadline = Time.instant + timeout
      until yield
        raise Failure.new(message) if Time.instant > deadline
        sleep 1.millisecond
      end
    end

    def self.await_all_slots_free(pool : Amber::Server::RequestSlotPool) : Nil
      await("slots still out: #{pool.free_count} of #{pool.count} free") { pool.all_slots_free? }
    end

    # The response must retire with no write left in flight on its lease.
    def self.await_response_finished(response : Amber::HTTP2::StreamResponse, label : String = "a response") : Nil
      await("#{label} never retired with no write in flight") { response.retired? && !response.writes_in_flight? }
    end
  end

  # What one fuzz request's handler saw, and the response it answered.
  private record H2FuzzSeen, target : String, query : String, header : String, body : String,
    response : Amber::HTTP2::StreamResponse

  # The handler of every HTTP/2 fuzz server. `/pair/...` records what the
  # request saw and answers with its secret repeated to `x-length` bytes,
  # raising after `x-raise-at` bytes when that field is set. The other
  # paths serve the single-case specs.
  private class H2FuzzHandler
    include HTTP::Handler

    @lock = Mutex.new
    @seen = {} of String => H2FuzzSeen
    # The response /keep wrongly kept after its request.
    property kept_response : Amber::HTTP2::StreamResponse? = nil
    # Lets /hold finish.
    getter hold_gate = Channel(Nil).new(1)
    # Receives once /hold has written (and so bound its buffer).
    getter hold_bound = Channel(Nil).new(1)
    # The response of the last /large, /two_waiters or /backstop request.
    property last_response : Amber::HTTP2::StreamResponse? = nil
    # What each extra writer of /two_waiters ended with.
    getter list_of_waiter_endings = [] of String
    getter waiters_blocked = Atomic(Int32).new(0)
    # Lets /backstop write once its connection has ended.
    getter backstop_gate = Channel(Nil).new(1)
    getter backstop_ending = Channel(String).new(1)
    # Writes of several writers after which `@out_count` exceeded the buffer.
    getter out_count_overflows = Atomic(Int32).new(0)

    def call(context : HTTP::Server::Context) : Nil
      request = context.request
      response = context.response.as(Amber::HTTP2::StreamResponse)
      path = request.path
      if path.starts_with?("/pair/")
        answer_pair(request, response)
      elsif path == "/closed"
        response.print "CLOSED-BY-THE-HANDLER"
        response.close
      elsif path == "/keep"
        @kept_response = response
        response.print "KEPT-RESPONSE-SECRET-OF-A"
      elsif path == "/hold"
        response.print "HOLD-SECRET-OF-B;"
        response.flush
        hold_bound.send(nil)
        hold_gate.receive
        response.print "HOLD-REST-OF-B"
      elsif path == "/large"
        @last_response = response
        chunk = Bytes.new(16_384, 'L'.ord.to_u8)
        64.times { response.write(chunk) }
      elsif path == "/fail_late"
        @last_response = response
        response.print "FAIL-LATE-HEAD"
        response.flush
        raise "fails after its headers left"
      elsif path == "/raise"
        @last_response = response
        raise "handler failure"
      elsif path == "/two_waiters"
        answer_two_waiters(request, response)
      elsif path == "/backstop"
        @last_response = response
        backstop_gate.receive
        begin
          response.print "WRITTEN-AFTER-THE-CONNECTION-ENDED"
          response.flush
          backstop_ending.send("wrote")
        rescue error : IO::Error
          backstop_ending.send("raised #{error.class}")
        end
      end
    end

    def seen?(token : String) : Bool
      @lock.synchronize { @seen.has_key?(token) }
    end

    def take(token : String) : H2FuzzSeen?
      @lock.synchronize { @seen.delete(token) }
    end

    private def answer_pair(request : HTTP::Request, response : Amber::HTTP2::StreamResponse) : Nil
      token = request.headers["x-token"]
      secret = request.headers["x-secret"]
      body = request.body.try(&.gets_to_end) || ""
      seen = H2FuzzSeen.new(request.path, request.query || "", secret, body, response)
      @lock.synchronize { @seen[token] = seen }

      writers = request.headers["x-writers"]?.try(&.to_i) || 1
      if writers > 1
        answer_with_writers(response, secret, writers)
        return
      end

      length = request.headers["x-length"].to_i
      raise_at = request.headers["x-raise-at"]?.try(&.to_i)
      content = H2SlotFuzz.content(secret, length)
      written = 0
      step = 1 + token.hash.to_i32!.abs % 3_000
      while written < length
        count = {step, length - written}.min
        count = {count, raise_at - written}.min if raise_at
        response.write(content.to_slice[written, count])
        written += count
        raise "fuzz handler raised after #{written} bytes" if raise_at && written >= raise_at
      end
    end

    # *writers* fibers, started in the handler's execution context (4
    # threads in the threaded runs), write `SlotFuzzRecords` to the one
    # response at once, through its `OutputHandle`; the handler returns when
    # all of them are done.
    private def answer_with_writers(response : Amber::HTTP2::StreamResponse, secret : String, writers : Int32) : Nil
      output = response.@original_output
      done = Channel(Nil).new(writers)
      writers.times do |writer|
        spawn do
          SlotFuzzRecords.write_records(response, secret, writer) do
            out_count_overflows.add(1) if output.@out_count > output.buffer_size
          end
        ensure
          done.send(nil)
        end
      end
      writers.times { done.receive }
    end

    # Two fibers the handler starts each write a slice larger than the
    # buffer, which goes straight to `send_response` and waits there for
    # window. With `x-also-write` the handler writes one too; otherwise it
    # returns and the stream finishes normally while both still wait.
    private def answer_two_waiters(request : HTTP::Request, response : Amber::HTTP2::StreamResponse) : Nil
      @last_response = response
      waiters_blocked.set(0)
      list_of_endings = @list_of_waiter_endings
      list_of_endings.clear
      done = Channel(Nil).new(2)
      # More than the client's 65,535-byte windows, which it never opens.
      big = Bytes.new(131_072, 'W'.ord.to_u8)
      2.times do
        spawn do
          begin
            waiters_blocked.add(1)
            response.write(big)
            list_of_endings << "wrote"
          rescue error : IO::Error | HTTP::Server::ClientError
            list_of_endings << "raised"
          end
          done.send(nil)
        end
      end
      # Both writers reach `send_response` and wait there.
      sleep 50.milliseconds
      if request.headers["x-also-write"]?
        response.write(big)
      end
    end
  end

  # A fuzz server: a real `DualProtocolServer` serving prior-knowledge h2c
  # on a loopback port, optionally under connection deadlines, with its own
  # slot pool or, with slots off, pooled outputs.
  private class H2FuzzServer
    getter handler = H2FuzzHandler.new
    getter pool : Amber::Server::RequestSlotPool?
    getter port : Int32
    getter label : String

    def initialize(@label : String, slot_count : UInt16?, deadlines : Bool = false, context : Fiber::ExecutionContext? = nil)
      settings = Amber::Configuration::HTTP2Config.new
      @pool = pool = slot_count ? H2SlotFuzz.pool(slot_count) : nil
      buffer_bytesize = pool ? pool.buffer_bytesize : H2SlotFuzz::BUFFER_BYTESIZE
      @server = server = if deadlines
                           timeouts = Amber::Server::ConnectionTimeouts.new(keep_alive: 30.seconds, request_head: 30.seconds,
                             request_body: 30.seconds, write: 30.seconds)
                           Amber::Server::HTTPServerWithConnectionLimits.new(@handler, settings, nil, timeouts,
                             request_slot_pool: pool, buffer_bytesize: buffer_bytesize)
                         else
                           Amber::HTTP2::DualProtocolServer.new(@handler, settings, pool, buffer_bytesize,
                             timeouts: Amber::Server::ConnectionTimeouts.new)
                         end
      @port = server.bind_tcp("127.0.0.1", 0).port
      if context
        context.spawn { server.listen }
      else
        spawn { server.listen }
      end
    end

    def client(initial_window_size : Int32 = 65_535) : HTTP2TestClient
      socket = TCPSocket.new("127.0.0.1", @port)
      socket.tcp_nodelay = true
      socket.read_timeout = 20.seconds
      HTTP2TestClient.new(socket, initial_window_size)
    end

    def close : Nil
      @server.close
    end
  end

  # One fuzz request and what it expects back.
  private class H2FuzzRequest
    getter token : String
    getter secret : String
    getter length : Int32
    getter raise_at : Int32?
    # Fibers writing the response at once; with more than one, the body is
    # their `SlotFuzzRecords`.
    getter writers : Int32

    def initialize(@token, @secret, @length, @raise_at, @writers = 1)
    end

    def path : String
      "/pair/#{@token}/#{@secret}?q=#{@secret}"
    end

    def list_of_fields : Array({String, String})
      list = [{"x-token", @token}, {"x-secret", @secret}, {"x-length", @length.to_s}]
      if raise_at = @raise_at
        list << {"x-raise-at", raise_at.to_s}
      end
      list << {"x-writers", @writers.to_s} if @writers > 1
      list
    end
  end

  # One client connection of the run, replaced after
  # `H2SlotFuzz::STREAMS_PER_CONNECTION` streams.
  private class H2FuzzConnection
    getter client : HTTP2TestClient
    property streams_sent = 0

    def initialize(@client)
    end
  end

  # Runs pairs of requests against the fuzz servers and checks both
  # directions of every pair.
  private class H2FuzzRun
    getter pairs_run = 0

    # With *several_writers*, every request's response is written by 2 to 4
    # fibers at once.
    def initialize(@list_of_servers : Array(H2FuzzServer), @random : Random, @several_writers : Bool = false)
      @connections = {} of {H2FuzzServer, Int32} => H2FuzzConnection
    end

    def run(pair_count : Int32) : Nil
      pair_count.times do |index|
        server = @list_of_servers.sample(@random)
        first_request = fuzz_request("a#{index}", true)
        second_request = fuzz_request("b#{index}", false)
        first_request, second_request = second_request, first_request if @random.rand(4) == 0
        case @random.rand(3)
        when 0 then one_connection_in_turn(server, first_request, second_request)
        when 1 then one_connection_at_once(server, first_request, second_request)
        else        separate_connections(server, first_request, second_request)
        end
        @pairs_run += 1
      end
      @connections.each_value(&.client.close)
    end

    private def fuzz_request(token : String, long : Bool) : H2FuzzRequest
      buffer = H2SlotFuzz::BUFFER_BYTESIZE
      length = long ? 1 + @random.rand(3 * buffer) : 1 + @random.rand(buffer // 4)
      if @several_writers
        return H2FuzzRequest.new(token, H2SlotFuzz.secret(@random), length, nil, 2 + @random.rand(3))
      end
      raise_at = @random.rand(5) == 0 ? @random.rand(length) + 1 : nil
      H2FuzzRequest.new(token, H2SlotFuzz.secret(@random), length, raise_at)
    end

    # The client connection *slot* of *server*, replaced once it has
    # carried its share of streams. Some connections open with a small
    # window, so long responses wait for flow control.
    private def connection(server : H2FuzzServer, slot : Int32, stream_count : Int32 = 1) : HTTP2TestClient
      key = {server, slot}
      current = @connections[key]?
      if current.nil? || current.streams_sent >= H2SlotFuzz::STREAMS_PER_CONNECTION || current.client.is_closed?
        current.client.close if current
        window = @random.rand(3) == 0 ? 8_192 : 65_535
        current = H2FuzzConnection.new(server.client(window))
        @connections[key] = current
      end
      current.streams_sent += stream_count
      current.client
    end

    private def send(client : HTTP2TestClient, request : H2FuzzRequest) : Int32
      client.send_request("POST", request.path, request.list_of_fields, body: request.secret.to_slice)
    end

    # The first request and then, once it has finished, the second, on one
    # connection.
    private def one_connection_in_turn(server : H2FuzzServer, first_request : H2FuzzRequest, second_request : H2FuzzRequest) : Nil
      list_of_results = [first_request, second_request].map do |request|
        client = connection(server, 0)
        {request, client.response(send(client, request))}
      end
      check(server, list_of_results)
    end

    # Both requests as two streams of one connection at the same time.
    private def one_connection_at_once(server : H2FuzzServer, first_request : H2FuzzRequest, second_request : H2FuzzRequest) : Nil
      client = connection(server, 0, 2)
      list_of_sent = [first_request, second_request].map { |request| {request, send(client, request)} }
      list_of_results = list_of_sent.map { |request, stream_id| {request, client.response(stream_id)} }
      check(server, list_of_results)
    end

    # Both requests at the same time, each on its own connection.
    private def separate_connections(server : H2FuzzServer, first_request : H2FuzzRequest, second_request : H2FuzzRequest) : Nil
      list_of_sent = [first_request, second_request].map_with_index do |request, index|
        client = connection(server, 1 + index)
        {request, client, send(client, request)}
      end
      list_of_results = list_of_sent.map { |request, client, stream_id| {request, client.response(stream_id)} }
      check(server, list_of_results)
    end

    private def check(server : H2FuzzServer, list_of_results : Array({H2FuzzRequest, HTTP2TestClient::StreamResult})) : Nil
      list_of_results.each do |request, result|
        other_pair = list_of_results.find { |candidate, _| !candidate.same?(request) }
        fail(server, request, "the pair has no other request") unless other_pair
        other = other_pair[0]
        check_wire(server, request, other, result)

        seen = await_seen(server, request)
        fail(server, request, "its handler saw another target #{seen.target}") unless seen.target == "/pair/#{request.token}/#{request.secret}"
        fail(server, request, "its handler saw another query") unless seen.query == "q=#{request.secret}"
        fail(server, request, "its handler saw another header") unless seen.header == request.secret
        fail(server, request, "its handler saw another body") unless seen.body == request.secret
        fail(server, request, "its handler saw the other request's secret") if H2SlotFuzz.leaks?(other.secret, seen.target + seen.query + seen.header + seen.body)
        begin
          H2SlotFuzz.await_response_finished(seen.response)
        rescue error : H2SlotFuzz::Failure
          fail(server, request, error.message || "its response never finished")
        end
      end
    end

    # The bytes on the wire are the request's own: its whole content, the
    # 500 that replaced a body nothing of which had left, or a prefix of its
    # content cut by RST_STREAM INTERNAL_ERROR.
    private def check_wire(server : H2FuzzServer, request : H2FuzzRequest, other : H2FuzzRequest, result : HTTP2TestClient::StreamResult) : Nil
      body = result.body_text
      content = H2SlotFuzz.content(request.secret, request.length)
      fail(server, request, "a poison marker is in its response") if body.includes?(Amber::Server::POISON_MARKER)
      head = result.list_of_headers.join(' ') { |field| "#{field.name}: #{field.value}" }
      fail(server, request, "the other request's secret is in its response head") if H2SlotFuzz.leaks?(other.secret, head)
      if raise_at = request.raise_at
        if result.reset_code
          fail(server, request, "reset with code #{result.reset_code}") unless result.reset_code == H2SlotFuzz::INTERNAL_ERROR
          fail(server, request, "body #{body.bytesize} bytes is not a prefix of its own content") unless content.starts_with?(body) && body.bytesize <= raise_at
        else
          fail(server, request, "status #{result.status} after raising, expected 500") unless result.status == 500
          fail(server, request, "the 500 carries other bytes") unless body == H2SlotFuzz::STATUS_500_BODY
        end
      else
        fail(server, request, "reset with code #{result.reset_code}") if result.reset_code
        fail(server, request, "status #{result.status}") unless result.status == 200
        if request.writers > 1
          if mismatch = SlotFuzzRecords.mismatch(request.secret, request.writers, body)
            fail(server, request, "body is not its #{request.writers} writers' records: #{mismatch}")
          end
        else
          fail(server, request, "body differs from its own bytes (#{body.bytesize} of #{request.length})") unless body == content
        end
      end
    end

    private def await_seen(server : H2FuzzServer, request : H2FuzzRequest) : H2FuzzSeen
      deadline = Time.instant + 5.seconds
      loop do
        if seen = server.handler.take(request.token)
          return seen
        end
        fail(server, request, "its handler never ran") if Time.instant > deadline
        Fiber.yield
      end
    end

    private def fail(server : H2FuzzServer, request : H2FuzzRequest, message : String) : NoReturn
      raise H2SlotFuzz::Failure.new("pair #{@pairs_run} on #{server.label}, request #{request.token} (length #{request.length}, raise at #{request.raise_at.inspect}): #{message}; seed #{H2SlotFuzz.seed}")
    end
  end

  private def h2_fuzz_servers(context : Fiber::ExecutionContext? = nil) : Array(H2FuzzServer)
    [
      H2FuzzServer.new("h2c, 1 slot", 1, context: context),
      H2FuzzServer.new("h2c, 2 slots", 2, context: context),
      H2FuzzServer.new("h2c, 1 slot under connection deadlines", 1, deadlines: true, context: context),
      H2FuzzServer.new("h2c, slots off (pooled outputs)", nil, context: context),
    ]
  end

  private def run_h2_fuzz(context : Fiber::ExecutionContext? = nil, seed_offset : UInt64 = 0_u64, several_writers : Bool = false) : Nil
    list_of_servers = h2_fuzz_servers(context)
    run = H2FuzzRun.new(list_of_servers, Random::PCG32.new(H2SlotFuzz.seed &+ seed_offset), several_writers)
    started_at = Time.instant
    begin
      run.run(H2SlotFuzz.pair_count)
    ensure
      list_of_servers.each(&.close)
    end
    elapsed_seconds = (Time.instant - started_at).total_seconds.round(2)
    list_of_misses = [] of String
    list_of_servers.each do |server|
      if pool = server.pool
        list_of_misses << "#{server.label}: #{pool.slot_miss_count} slot misses"
      end
    end
    threads = context ? " on 4 threads" : ""
    threads += ", several writers per response" if several_writers
    STDOUT.puts "\nHTTP/2 fuzz#{threads}: #{run.pairs_run} pairs in #{elapsed_seconds} s; #{list_of_misses.join(", ")}"
    run.pairs_run.should eq H2SlotFuzz.pair_count
    list_of_servers.each do |server|
      server.handler.out_count_overflows.get.should eq 0
      if pool = server.pool
        H2SlotFuzz.await_all_slots_free(pool)
      end
    end
  end

  # Runs the block with a 1-slot server and a slots-off server in turn.
  private def each_h2_server(&) : Nil
    [{"1 slot", 1_u16}, {"slots off", nil}].each do |label, slot_count|
      server = H2FuzzServer.new(label, slot_count)
      begin
        yield server
      ensure
        server.close
      end
    end
  end

  private def await_pool_free(server : H2FuzzServer) : Nil
    if pool = server.pool
      H2SlotFuzz.await_all_slots_free(pool)
    end
  end

  # A log backend whose write raises for the handler-failure entry, so
  # `Stream#run_handler` itself raises after it took the response.
  private class RaisingHandlerLogBackend < Log::Backend
    def initialize
      super(:direct)
    end

    def write(entry : Log::Entry) : Nil
      raise "log backend failed" if entry.message.includes?("Unhandled exception on HTTP::Handler")
    end
  end

  # An `OutputHandle` that pauses between its own open check and its entry
  # on the lease, until the spec opens its gate.
  private class PausingOutputHandle < Amber::HTTP2::StreamResponse::OutputHandle
    getter gate = Channel(Nil).new(1)
    getter reached_gate = Channel(Nil).new(1)

    private def open_output : Amber::HTTP2::StreamResponse::StreamOutput
      output = super
      reached_gate.send(nil)
      gate.receive
      output
    end
  end

  private class H2NoopHandler
    include HTTP::Handler

    def call(context : HTTP::Server::Context) : Nil
    end
  end

  private def detached_stream(stream_id : Int32) : Amber::HTTP2::Stream
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    connection = Amber::HTTP2::ServeConnection.new(IO::Memory.new, H2NoopHandler.new, policy)
    Amber::HTTP2::Stream.new(connection, stream_id, [] of ::Mica::HPACK::Header, false)
  end

  describe "request slot leak fuzz (HTTP/2)" do
    it "keeps every pair's bytes apart in both directions" do
      run_h2_fuzz
    end

    it "keeps every pair's bytes apart with the servers on 4 threads" do
      run_h2_fuzz(Fiber::ExecutionContext::Parallel.new("h2-slot-fuzz", 4), 1_u64)
    end

    it "keeps every response's bytes its own with several writers per response, with the servers on 4 threads" do
      run_h2_fuzz(Fiber::ExecutionContext::Parallel.new("h2-slot-fuzz-writers", 4), 3_u64, several_writers: true)
    end

    it "ends a stream whose handler closed its response itself without logging an error" do
      backend = Log::MemoryBackend.new
      Log.builder.bind("amber.http2", :warn, backend)
      begin
        each_h2_server do |server|
          client = server.client
          3.times do
            result = client.response(client.send_request("GET", "/closed"))
            result.status.should eq 200
            result.reset_code.should be_nil
            result.body_text.should eq "CLOSED-BY-THE-HANDLER"
          end
          client.close
          await_pool_free(server)
        end
        backend.entries.map(&.message).should be_empty
      ensure
        Log.builder.unbind("amber.http2", :warn, backend)
      end
    end

    it "refuses every write from a kept response while the next stream holds the buffer, and leaves its bytes as they were" do

      each_h2_server do |server|
        client = server.client
        client.response(client.send_request("GET", "/keep")).body_text.should eq "KEPT-RESPONSE-SECRET-OF-A"
        kept = server.handler.kept_response.should_not be_nil
        H2SlotFuzz.await_response_finished(kept, "the kept response")

        hold_stream = client.send_request("GET", "/hold")
        server.handler.hold_bound.receive
        writer_ending = Channel(String).new(1)
        spawn do
          kept.print "LATE-WRITE-OF-A"
          kept.flush
          writer_ending.send("wrote")
        rescue error : IO::Error
          writer_ending.send("raised")
        end
        writer_ending.receive.should eq "raised"
        expect_raises(IO::Error, /\AClosed stream\z/) { kept.output.print "LATE-WRITE-OF-A" }
        expect_raises(IO::Error, "Closed stream: this response's request has finished") { kept.respond_with_status(:ok) }
        expect_raises(IO::Error, "Closed stream: this response's request has finished") { kept.upgrade { |_io| } }
        expect_raises(IO::Error, "Closed stream: this response's request has finished") { kept.reset }
        server.handler.hold_gate.send(nil)

        result = client.response(hold_stream)
        result.status.should eq 200
        result.body_text.should eq "HOLD-SECRET-OF-B;HOLD-REST-OF-B"
        client.close
        await_pool_free(server)
      end
    end

    it "releases the lease when the client resets a stream mid-response" do
      each_h2_server do |server|
        client = server.client(initial_window_size: 4_096)
        client.opens_windows = false
        stream_id = client.send_request("GET", "/large")
        H2SlotFuzz.await("the large response never started") { client.received_data_bytesize.get > 0 }
        client.send_reset(stream_id)
        response = server.handler.last_response.should_not be_nil
        H2SlotFuzz.await_response_finished(response, "the reset response")
        await_pool_free(server)

        client.opens_windows = true
        follow_up = client.send_request("GET", "/keep")
        client.response(follow_up).body_text.should eq "KEPT-RESPONSE-SECRET-OF-A"
        client.close
        await_pool_free(server)
      end
    end

    it "releases the lease when the handler raises after its headers left" do
      each_h2_server do |server|
        client = server.client
        result = client.response(client.send_request("GET", "/fail_late"))
        result.reset_code.should eq H2SlotFuzz::INTERNAL_ERROR
        result.body_text.should eq "FAIL-LATE-HEAD"
        response = server.handler.last_response.should_not be_nil
        H2SlotFuzz.await_response_finished(response, "the failed response")
        client.close
        await_pool_free(server)
      end
    end

    it "releases every lease when the connection is aborted with streams writing" do
      each_h2_server do |server|
        client = server.client
        client.opens_windows = false
        3.times { client.send_request("GET", "/large") }
        H2SlotFuzz.await("the streams never started") { server.handler.last_response }
        sleep 50.milliseconds
        client.close
        response = server.handler.last_response.should_not be_nil
        H2SlotFuzz.await_response_finished(response, "an aborted response")
        await_pool_free(server)
      end
    end

    it "keeps a writer held by a zero window apart from a new stream on the same connection" do
      each_h2_server do |server|
        client = server.client
        client.opens_windows = false
        random = Random::PCG32.new(H2SlotFuzz.seed)
        # The held response spends the connection's whole 65,535-byte window
        # and then waits on its own stream window, which stays shut.
        held = H2FuzzRequest.new("held", H2SlotFuzz.secret(random), 100_000, nil)
        fresh = H2FuzzRequest.new("fresh", H2SlotFuzz.secret(random), 100, nil)
        held_stream = client.send_request("POST", held.path, held.list_of_fields, body: held.secret.to_slice)
        H2SlotFuzz.await("the held writer never ran") { server.handler.seen?("held") }
        sleep 20.milliseconds
        fresh_stream = client.send_request("POST", fresh.path, fresh.list_of_fields, body: fresh.secret.to_slice)
        H2SlotFuzz.await("the held stream never spent the window") { client.received_data_bytesize.get >= 65_535 }
        client.send_window_update(0, 65_535)

        fresh_result = client.response(fresh_stream)
        fresh_result.body_text.should eq H2SlotFuzz.content(fresh.secret, fresh.length)
        H2SlotFuzz.leaks?(held.secret, fresh_result.body_text).should be_false

        client.send_window_update(held_stream, 100_000)
        client.send_window_update(0, 100_000)
        held_result = client.response(held_stream)
        held_result.body_text.should eq H2SlotFuzz.content(held.secret, held.length)
        H2SlotFuzz.leaks?(fresh.secret, held_result.body_text).should be_false
        {"held", "fresh"}.each do |token|
          seen = server.handler.take(token).should_not be_nil
          H2SlotFuzz.await_response_finished(seen.response, "the #{token} response")
        end
        client.close
        await_pool_free(server)
      end
    end

    it "wakes both fibers waiting on a stream the client resets, and returns the lease" do
      each_h2_server do |server|
        client = server.client
        client.opens_windows = false
        stream_id = client.send_request("GET", "/two_waiters", [{"x-also-write", "1"}])
        H2SlotFuzz.await("the waiters never started") { server.handler.waiters_blocked.get == 2 }
        sleep 100.milliseconds
        client.send_reset(stream_id)
        H2SlotFuzz.await("both waiters did not wake") { server.handler.list_of_waiter_endings.size == 2 }
        server.handler.list_of_waiter_endings.should eq ["raised", "raised"]
        response = server.handler.last_response.should_not be_nil
        H2SlotFuzz.await_response_finished(response, "the reset response")
        client.close
        await_pool_free(server)
      end
    end

    it "wakes both fibers still waiting on a stream that finishes normally, and returns the lease" do
      each_h2_server do |server|
        client = server.client
        client.opens_windows = false
        stream_id = client.send_request("GET", "/two_waiters")
        result = client.response(stream_id)
        # Writers were still busy when the handler returned: the stream is
        # reset, never ended with a short body.
        result.reset_code.should eq H2SlotFuzz::INTERNAL_ERROR
        H2SlotFuzz.await("both waiters did not wake") { server.handler.list_of_waiter_endings.size == 2 }
        server.handler.list_of_waiter_endings.should eq ["raised", "raised"]
        response = server.handler.last_response.should_not be_nil
        H2SlotFuzz.await_response_finished(response, "the finished response")
        client.close
        await_pool_free(server)
      end
    end

    it "returns the lease when run_handler raises after it took the response" do
      backend = RaisingHandlerLogBackend.new
      Log.builder.bind("amber.http2", :error, backend)
      begin
        each_h2_server do |server|
          client = server.client
          client.send_request("GET", "/raise")
          H2SlotFuzz.await("the handler never ran") { server.handler.last_response }
          response = server.handler.last_response.should_not be_nil
          H2SlotFuzz.await_response_finished(response, "the response of the failed run_handler")
          client.close
          await_pool_free(server)
          # The server goes on serving.
          follow_up = server.client
          follow_up.response(follow_up.send_request("GET", "/keep")).status.should eq 200
          follow_up.close
          await_pool_free(server)
        end
      ensure
        Log.builder.unbind("amber.http2", :error, backend)
      end
    end

    it "retires the response of a stream still running when its connection ends" do
      each_h2_server do |server|
        client = server.client
        client.send_request("GET", "/backstop")
        H2SlotFuzz.await("the handler never ran") { server.handler.last_response }
        client.close
        response = server.handler.last_response.should_not be_nil
        H2SlotFuzz.await("the connection's backstop never retired the response") { response.retired? }
        server.handler.backstop_gate.send(nil)
        server.handler.backstop_ending.receive.should eq "raised IO::Error"
        H2SlotFuzz.await_response_finished(response, "the backstopped response")
        await_pool_free(server)
      end
    end

    it "refuses a pooled output's late write that passed its handle's check before the stream finished (slots off, 4 threads)" do
      context = Fiber::ExecutionContext::Parallel.new("h2-pool-race", 4)
      pool = Amber::HTTP2::ResponsePool.new(buffer_bytesize: H2SlotFuzz::BUFFER_BYTESIZE)
      200.times do |round|
        finished = pool.take(detached_stream(1))
        output = finished.@original_output.as(Amber::HTTP2::StreamResponse::PooledStreamOutput)
        late = PausingOutputHandle.new(output, output.lease, output.lease.generation)
        ending = Channel(String).new(1)
        context.spawn do
          late.write("SECRET-OF-A-#{round};".to_slice)
          ending.send("wrote")
        rescue error : IO::Error
          ending.send("raised")
        end
        late.reached_gate.receive

        pool.give_back(finished)
        taken = pool.take(detached_stream(3))
        taken.@original_output.should be(output)
        taken.print "BYTES-OF-B-#{round};"
        late.gate.send(nil)
        ending.receive.should eq "raised"

        buffered = output.@out_count
        String.new(output.lease.buffer.to_slice(buffered)).should eq "BYTES-OF-B-#{round};"
        output.lease.writer_count.should eq 0
        pool.give_back(taken)
      end
      pool.idle_count.should eq 1
    end

    it "drops a pooled output whose lease is still held, and takes a new one" do
      pool = Amber::HTTP2::ResponsePool.new(buffer_bytesize: H2SlotFuzz::BUFFER_BYTESIZE)
      finished = pool.take(detached_stream(1))
      output = finished.@original_output.as(Amber::HTTP2::StreamResponse::PooledStreamOutput)
      generation = output.lease.generation
      # A write of the finished request is still in flight.
      output.lease.enter(generation)
      pool.give_back(finished)
      pool.idle_count.should eq 0
      output.lease.quarantined?.should be_true
      output.lease.leave(generation)
      output.lease.free?.should be_true

      taken = pool.take(detached_stream(3))
      taken.@original_output.should_not be(output)
    end
  end
{% end %}
