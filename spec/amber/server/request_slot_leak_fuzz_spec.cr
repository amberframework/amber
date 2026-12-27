# The HTTP/1.1 leak fuzz of design AC12, section 4: no byte of request A
# reaches request B, in either direction, through a reused response slot,
# a kept response, a kept request body or a write still in flight.
#
# `AMBER_SLOT_FUZZ_PAIRS` sets the number of random pairs (10,000 when
# unset); `AMBER_SLOT_FUZZ_SEED` replays a run, whose seed every run prints.
# Built with `--release`, the servers do not poison returned slots.
require "../../spec_helper"
require "../../support/slot_fuzz_records"

# Each example runs thousands of request pairs: on the Crystal 1.22.1 CI
# runner this file took 8 min 43 s (one example passed 90 s), so its
# examples get 900 s instead of the suite's default.
ExampleDeadline.allow(900.seconds, __FILE__)

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  private module SlotFuzz
    SECRET_ALPHABET = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    POISONING       = {{ !flag?(:release) }}

    class Failure < Exception
    end

    class FramingError < Exception
    end

    @@seed : UInt64? = nil

    def self.pair_count : Int32
      ENV["AMBER_SLOT_FUZZ_PAIRS"]?.try(&.to_i) || 10_000
    end

    def self.seed : UInt64
      @@seed ||= begin
        chosen = ENV["AMBER_SLOT_FUZZ_SEED"]?.try(&.to_u64) || Random::Secure.rand(UInt64)
        STDOUT.puts "\nrequest slot fuzz seed: #{chosen} (replay with AMBER_SLOT_FUZZ_SEED=#{chosen})"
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
  end

  # What one fuzz request's handler saw, and the output it answered through.
  private record SlotFuzzSeen, target : String, query : String, header : String, body : String,
    output : Amber::Server::SlotOutput

  # The handler of every fuzz server: records what each request saw and
  # answers with its secret repeated to `X-Length` bytes, raising after
  # `X-Raise-At` bytes when that header is set.
  private class SlotFuzzHandler
    include HTTP::Handler

    @lock = Mutex.new
    @seen = {} of String => SlotFuzzSeen
    # Writes of several writers after which `@out_count` exceeded the buffer.
    getter out_count_overflows = Atomic(Int32).new(0)

    def call(context : HTTP::Server::Context) : Nil
      request = context.request
      response = context.response.as(Amber::Server::SlotResponse)
      token = request.headers["X-Token"]
      secret = request.headers["X-Secret"]
      body = request.body.try(&.gets_to_end) || ""
      seen = SlotFuzzSeen.new(request.path, request.query || "", secret, body, response.slot_output)
      @lock.synchronize { @seen[token] = seen }

      writers = request.headers["X-Writers"]?.try(&.to_i) || 1
      if writers > 1
        answer_with_writers(response, secret, writers)
        return
      end

      length = request.headers["X-Length"].to_i
      raise_at = request.headers["X-Raise-At"]?.try(&.to_i)
      content = SlotFuzz.content(secret, length)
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

    def take(token : String) : SlotFuzzSeen?
      @lock.synchronize { @seen.delete(token) }
    end

    # *writers* fibers, started in the handler's execution context (4
    # threads in the threaded runs), write `SlotFuzzRecords` to the one
    # response at once; the handler returns when all of them are done.
    private def answer_with_writers(response : Amber::Server::SlotResponse, secret : String, writers : Int32) : Nil
      output = response.slot_output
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
  end

  # One response as read from the wire by its framing.
  private record SlotFuzzResponse, status : Int32, head : String, body : String, raw : String do
    def keeps_connection? : Bool
      head.downcase.includes?("connection: keep-alive")
    end
  end

  # Reads one response by its framing (Content-Length or chunked); anything
  # else is a `SlotFuzz::FramingError`.
  private def read_framed_response(io : IO) : SlotFuzzResponse
    raw = IO::Memory.new
    status_line = io.gets("\r\n", chomp: true) || raise SlotFuzz::FramingError.new("connection closed before a status line")
    raw << status_line << "\r\n"
    parts = status_line.split(' ', 3)
    raise SlotFuzz::FramingError.new("bad status line #{status_line.inspect}") unless parts.size >= 2 && parts[0] == "HTTP/1.1"
    status = parts[1].to_i? || raise SlotFuzz::FramingError.new("bad status #{status_line.inspect}")

    head = IO::Memory.new
    content_length = nil
    chunked = false
    loop do
      line = io.gets("\r\n", chomp: true) || raise SlotFuzz::FramingError.new("connection closed inside the headers")
      raw << line << "\r\n"
      break if line.empty?
      head << line << "\n"
      name, _, value = line.partition(':')
      case name.strip.downcase
      when "content-length"    then content_length = value.strip.to_i? || raise SlotFuzz::FramingError.new("bad Content-Length #{line.inspect}")
      when "transfer-encoding" then chunked = value.strip.downcase == "chunked"
      end
    end

    body = IO::Memory.new
    if chunked
      raise SlotFuzz::FramingError.new("both Content-Length and chunked") if content_length
      loop do
        size_line = io.gets("\r\n", chomp: true) || raise SlotFuzz::FramingError.new("connection closed inside a chunk size")
        raw << size_line << "\r\n"
        size = size_line.to_i?(16) || raise SlotFuzz::FramingError.new("bad chunk size #{size_line.inspect}")
        if size > 0
          chunk = Bytes.new(size)
          io.read_fully(chunk)
          body.write(chunk)
          raw.write(chunk)
        end
        crlf = io.gets("\r\n", chomp: true)
        raise SlotFuzz::FramingError.new("chunk not followed by CRLF") unless crlf == ""
        raw << "\r\n"
        break if size == 0
      end
    elsif length = content_length
      chunk = Bytes.new(length)
      io.read_fully(chunk)
      body.write(chunk)
      raw.write(chunk)
    else
      raise SlotFuzz::FramingError.new("response with neither Content-Length nor chunked framing")
    end
    SlotFuzzResponse.new(status, head.to_s, body.to_s, raw.to_s)
  rescue error : IO::EOFError
    raise SlotFuzz::FramingError.new("connection closed inside a response: #{error.message}")
  end

  # One request of a pair.
  private class SlotFuzzRequest
    getter token : String
    getter secret : String
    getter length : Int32
    getter raise_at : Int32?
    # Fibers writing the response at once; with more than one, the body is
    # their `SlotFuzzRecords`.
    getter writers : Int32

    def initialize(@token, @secret, @length, @raise_at, @writers = 1)
    end

    # Whether *response* carries exactly this request's own bytes.
    def own_body?(response : SlotFuzzResponse) : Bool
      return response.body == expected_body(response) if @writers == 1
      SlotFuzzRecords.mismatch(@secret, @writers, response.body).nil?
    end

    def to_wire : String
      raise_header = (raise_at = @raise_at) ? "X-Raise-At: #{raise_at}\r\n" : ""
      raise_header += "X-Writers: #{@writers}\r\n" if @writers > 1
      "POST /pair/#{@token}/#{@secret}?q=#{@secret} HTTP/1.1\r\nHost: fuzz\r\nX-Token: #{@token}\r\nX-Secret: #{@secret}\r\n" \
      "X-Length: #{@length}\r\n#{raise_header}Content-Length: #{@secret.bytesize}\r\n\r\n#{@secret}"
    end

    # The body this request's response must carry exactly.
    def expected_body(response : SlotFuzzResponse) : String
      if response.status == 500
        "500 Internal Server Error\n"
      elsif raise_at = @raise_at
        SlotFuzz.content(@secret, raise_at)
      else
        SlotFuzz.content(@secret, @length)
      end
    end
  end

  # A fuzz server: a real `DualProtocolServer` (HTTP/1.1 only) on a
  # loopback port, optionally under connection deadlines, with its own pool.
  private class SlotFuzzServer
    getter handler = SlotFuzzHandler.new
    getter pool : Amber::Server::RequestSlotPool?
    getter port : Int32
    getter label : String

    def initialize(@label : String, slot_count : UInt16?, deadlines : Bool, context : Fiber::ExecutionContext? = nil)
      settings = Amber::Configuration::HTTP2Config.new
      settings.enabled = false
      @pool = pool = slot_count ? Amber::Server::RequestSlotPool.new(slot_count, 4096, poison_on_release: SlotFuzz::POISONING) : nil
      buffer_bytesize = pool ? pool.buffer_bytesize : 4_096_u32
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

    def close : Nil
      @server.close
    end
  end

  # Runs pairs of requests against the fuzz servers and checks both
  # directions of every pair.
  private class SlotFuzzRun
    getter pairs_run = 0

    # With *several_writers*, every request's response is written by 2 to 4
    # fibers at once.
    def initialize(@list_of_servers : Array(SlotFuzzServer), @random : Random, @several_writers : Bool = false)
      @idle_connections = {} of SlotFuzzServer => Array(TCPSocket)
    end

    def run(pair_count : Int32) : Nil
      pair_count.times do |index|
        server = @list_of_servers.sample(@random)
        first_request = fuzz_request("a#{index}", true)
        second_request = fuzz_request("b#{index}", false)
        first_request, second_request = second_request, first_request if @random.rand(4) == 0
        if @random.next_bool
          same_connection(server, first_request, second_request)
        else
          separate_connections(server, first_request, second_request)
        end
        @pairs_run += 1
      end
      @idle_connections.each_value(&.each(&.close))
    end

    private def fuzz_request(token : String, long : Bool) : SlotFuzzRequest
      buffer = 16_384
      length = long ? 1 + @random.rand(3 * buffer) : 1 + @random.rand(buffer // 4)
      if @several_writers
        return SlotFuzzRequest.new(token, SlotFuzz.secret(@random), length, nil, 2 + @random.rand(3))
      end
      raise_at = @random.rand(5) == 0 ? @random.rand(length) + 1 : nil
      SlotFuzzRequest.new(token, SlotFuzz.secret(@random), length, raise_at)
    end

    # A kept-alive connection to *server*, or a new one. Reusing them keeps
    # the run from exhausting the loopback's ephemeral ports.
    private def check_out(server : SlotFuzzServer) : TCPSocket
      list_of_idle = @idle_connections[server] ||= [] of TCPSocket
      list_of_idle.pop? || open(server)
    end

    # Keeps *socket* for the next request when the server kept it open;
    # otherwise closes it with a reset, leaving no TIME_WAIT behind.
    private def check_in(server : SlotFuzzServer, socket : TCPSocket, response : SlotFuzzResponse?, request : SlotFuzzRequest) : Nil
      if response && response.keeps_connection? && request.raise_at.nil?
        (@idle_connections[server] ||= [] of TCPSocket) << socket
      else
        socket.close
      end
    end

    private def open(server : SlotFuzzServer) : TCPSocket
      socket = TCPSocket.new("127.0.0.1", server.port)
      socket.read_timeout = 20.seconds
      socket.linger = 0
      socket.sync = false
      socket
    end

    private def send(socket : TCPSocket, request : SlotFuzzRequest) : SlotFuzzResponse
      socket << request.to_wire
      socket.flush
      read_framed_response(socket)
    end

    # The first request, then the second on the same keep-alive connection
    # when the server keeps it (a handler that raised ends its connection).
    private def same_connection(server : SlotFuzzServer, first_request : SlotFuzzRequest, second_request : SlotFuzzRequest) : Nil
      list_of_results = [] of {SlotFuzzRequest, SlotFuzzResponse}
      socket = check_out(server)
      {first_request, second_request}.each do |request|
        response = send(socket, request)
        list_of_results << {request, response}
        unless response.keeps_connection? && request.raise_at.nil?
          socket.close
          socket = open(server)
        end
      end
      socket.close
      check(server, list_of_results)
    end

    # Both requests at once, each on its own connection.
    private def separate_connections(server : SlotFuzzServer, first_request : SlotFuzzRequest, second_request : SlotFuzzRequest) : Nil
      done = Channel({SlotFuzzRequest, SlotFuzzResponse} | Exception).new(2)
      {first_request, second_request}.each do |request|
        socket = check_out(server)
        spawn do
          response = nil
          begin
            response = send(socket, request)
            done.send({request, response})
          ensure
            check_in(server, socket, response, request)
          end
        rescue error
          done.send(error)
        end
      end
      list_of_results = Array.new(2) do
        result = done.receive
        raise result if result.is_a?(Exception)
        result
      end
      check(server, list_of_results)
    end

    private def check(server : SlotFuzzServer, list_of_results : Array({SlotFuzzRequest, SlotFuzzResponse})) : Nil
      list_of_results.each do |request, response|
        other_pair = list_of_results.find { |candidate, _| !candidate.same?(request) }
        fail(server, request, "the pair has no other request") unless other_pair
        other = other_pair[0]
        fail(server, request, "body differs from its own bytes (status #{response.status}, #{request.writers} writers)") unless request.own_body?(response)
        # The body matched its own bytes exactly above; the head is scanned.
        fail(server, request, "the other request's secret is in its response head") if SlotFuzz.leaks?(other.secret, response.head)
        fail(server, request, "a poison marker is in its response") if response.raw.includes?(Amber::Server::POISON_MARKER)

        seen = await_seen(server, request)
        fail(server, request, "its handler saw another target #{seen.target}") unless seen.target == "/pair/#{request.token}/#{request.secret}"
        fail(server, request, "its handler saw another query") unless seen.query == "q=#{request.secret}"
        fail(server, request, "its handler saw another header") unless seen.header == request.secret
        fail(server, request, "its handler saw another body") unless seen.body == request.secret
        fail(server, request, "its handler saw the other request's secret") if SlotFuzz.leaks?(other.secret, seen.target + seen.query + seen.header + seen.body)
        await_output_finished(server, request, seen.output)
      end
    end

    private def await_seen(server : SlotFuzzServer, request : SlotFuzzRequest) : SlotFuzzSeen
      deadline = Time.instant + 5.seconds
      loop do
        if seen = server.handler.take(request.token)
          return seen
        end
        fail(server, request, "its handler never ran") if Time.instant > deadline
        Fiber.yield
      end
    end

    # The output must retire with no write left in flight on its lease
    # (a slot or a fallback lease alike).
    private def await_output_finished(server : SlotFuzzServer, request : SlotFuzzRequest, output : Amber::Server::SlotOutput) : Nil
      deadline = Time.instant + 5.seconds
      until output.retired? && output.writer_count == 0
        fail(server, request, "its output never retired with no write in flight") if Time.instant > deadline
        Fiber.yield
      end
    end

    private def fail(server : SlotFuzzServer, request : SlotFuzzRequest, message : String) : NoReturn
      raise SlotFuzz::Failure.new("pair #{@pairs_run} on #{server.label}, request #{request.token} (length #{request.length}, raise at #{request.raise_at.inspect}): #{message}; seed #{SlotFuzz.seed}")
    end
  end

  private def await_all_slots_free(pool : Amber::Server::RequestSlotPool) : Nil
    deadline = Time.instant + 5.seconds
    until pool.all_slots_free?
      raise SlotFuzz::Failure.new("slots still out after the run: #{pool.free_count} of #{pool.count} free") if Time.instant > deadline
      Fiber.yield
    end
  end

  private def fuzz_servers(context : Fiber::ExecutionContext? = nil) : Array(SlotFuzzServer)
    [
      SlotFuzzServer.new("1 slot", 1, deadlines: false, context: context),
      SlotFuzzServer.new("2 slots", 2, deadlines: false, context: context),
      SlotFuzzServer.new("1 slot under connection deadlines", 1, deadlines: true, context: context),
      SlotFuzzServer.new("slots off", nil, deadlines: false, context: context),
    ]
  end

  private def run_fuzz(context : Fiber::ExecutionContext? = nil, seed_offset : UInt64 = 0_u64, several_writers : Bool = false) : Nil
    list_of_servers = fuzz_servers(context)
    run = SlotFuzzRun.new(list_of_servers, Random::PCG32.new(SlotFuzz.seed &+ seed_offset), several_writers)
    begin
      run.run(SlotFuzz.pair_count)
    ensure
      list_of_servers.each(&.close)
    end
    run.pairs_run.should eq SlotFuzz.pair_count
    list_of_servers.each do |server|
      server.handler.out_count_overflows.get.should eq 0
      if pool = server.pool
        await_all_slots_free(pool)
      end
    end
  end

  # An in-process connection whose writes of bytes containing "SUSPEND"
  # wait at a gate until the spec opens it; once closed, every write raises.
  private class GatedConnection < IO
    getter output = IO::Memory.new
    getter gate = Channel(Nil).new
    getter reached_gate = Channel(Nil).new(1)
    @closed = false
    @lock = Mutex.new

    def initialize(input : String)
      @input = IO::Memory.new(input)
    end

    def read(slice : Bytes) : Int32
      @input.read(slice)
    end

    def write(slice : Bytes) : Nil
      if String.new(slice).includes?("SUSPEND")
        reached_gate.send(nil)
        gate.receive
      end
      raise IO::Error.new("connection closed") if @closed
      @lock.synchronize { @output.write(slice) }
    end

    def close : Nil
      @closed = true
    end

    def closed? : Bool
      @closed
    end
  end

  # An output wrapper whose close raises before it closes what it wraps,
  # as a compression wrapper's can.
  private class RaisingCloseOutput < IO
    def initialize(@inner : IO)
    end

    def read(slice : Bytes) : NoReturn
      raise "write only"
    end

    def write(slice : Bytes) : Nil
      @inner.write(slice)
    end

    def close : Nil
      raise "compressor failed"
    end
  end

  # A `SlotOutput` that pauses between its lease's bind and its first copy.
  private class PausingSlotOutput < Amber::Server::SlotOutput
    private def out_buffer : UInt8*
      Fiber.yield
      super
    end
  end

  # An IO that drops what it is given, safe on any thread.
  private class DiscardingIO < IO
    def read(slice : Bytes) : Int32
      0
    end

    def write(slice : Bytes) : Nil
    end
  end

  private def poisoned_pool(count : UInt16) : Amber::Server::RequestSlotPool
    Amber::Server::RequestSlotPool.new(count, 4096, poison_on_release: SlotFuzz::POISONING)
  end

  describe "request slot leak fuzz (HTTP/1.1)", tags: "slot_pairs" do
    it "keeps every pair's bytes apart in both directions" do
      run_fuzz
    end

    it "keeps every pair's bytes apart with the servers on 4 threads" do
      run_fuzz(Fiber::ExecutionContext::Parallel.new("slot-fuzz", 4), 1_u64)
    end
  end

  describe "request slot leak fuzz (HTTP/1.1)", tags: "slot_writers" do
    it "keeps every response's bytes its own with several writers per response, with the servers on 4 threads" do
      run_fuzz(Fiber::ExecutionContext::Parallel.new("slot-fuzz-writers", 4), 3_u64, several_writers: true)
    end
  end

  describe "request slot leak fuzz (HTTP/1.1)", tags: "slot_pairs" do
    it "refuses every write and every connection write from a kept response, and leaves the next response's bytes as they were" do
      pool = poisoned_pool(1)
      kept_channel = Channel(HTTP::Server::Response).new(1)
      results = Channel(Array(String)).new(1)
      loop = Amber::Server::RequestLoop.new(pool) do |context|
        if context.request.path == "/a"
          kept_channel.send(context.response)
          context.response.print "a"
        else
          context.response.print "b-first;"
          context.response.flush
          kept = kept_channel.receive
          list_of_refusals = [] of String
          {
            -> { kept.print "LEAK"; kept.flush },
            -> { kept.upgrade { |_io| } },
            -> { kept.respond_with_status(:ok) },
            -> { kept.reset },
            -> { kept.upgrade_handler = ->(_io : IO) { }; nil },
          }.each do |attempt|
            attempt.call
            list_of_refusals << "accepted"
          rescue IO::Error
            list_of_refusals << "refused"
          end
          # Closing a retired response is a no-op that writes nothing.
          kept.headers["X-Leak"] = "1"
          kept.close
          results.send(list_of_refusals)
          context.response.print "b-second"
        end
      end
      output = IO::Memory.new
      loop.process(IO::Memory.new("GET /a HTTP/1.1\r\nHost: x\r\n\r\nGET /b HTTP/1.1\r\nHost: x\r\n\r\n"), output)

      results.receive.should eq ["refused", "refused", "refused", "refused", "refused"]
      wire = IO::Memory.new(output.to_s)
      read_framed_response(wire).body.should eq "a"
      second = read_framed_response(wire)
      second.body.should eq "b-first;b-second"
      second.raw.should_not contain("LEAK")
      second.raw.should_not contain("X-Leak")
      wire.gets_to_end.should eq ""
      pool.all_slots_free?.should be_true
    end

    it "refuses an upgrade from a fiber kept from the request while the loop is flushing its response, so nothing reaches the wire after it and the connection is not handed off" do
      pool = poisoned_pool(1)
      call_upgrade = Channel(Nil).new(1)
      upgrade_ending = Channel(String).new(1)
      handed_off = Atomic(Bool).new(false)
      loop = Amber::Server::RequestLoop.new(pool) do |context|
        response = context.response
        if context.request.path == "/a"
          spawn do
            call_upgrade.receive
            response.upgrade { |_io| handed_off.set(true) }
            upgrade_ending.send("upgraded")
          rescue IO::Error
            upgrade_ending.send("refused")
          end
          # Written at the close, where the connection holds it at its gate.
          response.print "SUSPEND-BODY-OF-A"
        else
          response.print "b"
        end
      end
      connection = GatedConnection.new("GET /a HTTP/1.1\r\nHost: x\r\n\r\nGET /b HTTP/1.1\r\nHost: x\r\n\r\n")
      process_done = Channel(Nil).new(1)
      spawn do
        loop.process(connection)
        process_done.send(nil)
      end
      connection.reached_gate.receive
      call_upgrade.send(nil)
      sleep 20.milliseconds
      connection.gate.send(nil)
      upgrade_ending.receive.should eq "refused"
      process_done.receive

      handed_off.get.should be_false
      wire = IO::Memory.new(connection.output.to_s)
      read_framed_response(wire).body.should eq "SUSPEND-BODY-OF-A"
      second = read_framed_response(wire)
      second.body.should eq "b"
      second.raw.should_not contain("SUSPEND")
      wire.gets_to_end.should eq ""
      await_all_slots_free(pool)
    end

    {false, true}.each do |exhausted|
      it "closes the connection after a response whose spawned writer is still suspended#{exhausted ? " (pool exhausted, fallback lease)" : ""}" do
        pool = poisoned_pool(1)
        held = exhausted ? pool.try_take : nil
        writer_result = Channel(Exception?).new(1)
        list_of_served_paths = [] of String
        loop = Amber::Server::RequestLoop.new(pool) do |context|
          list_of_served_paths << context.request.path
          response = context.response
          spawn do
            # Larger than the buffer, so it goes straight to the connection
            # and suspends there; this fiber binds the lease.
            response.print "SUSPEND" * 4_000
            writer_result.send(nil)
          rescue error
            writer_result.send(error)
          end
          Fiber.yield
        end
        connection = GatedConnection.new("GET /a HTTP/1.1\r\nHost: x\r\n\r\nGET /b HTTP/1.1\r\nHost: x\r\n\r\n")
        process_done = Channel(Nil).new(1)
        spawn do
          loop.process(connection)
          process_done.send(nil)
        end
        connection.reached_gate.receive
        select
        when process_done.receive
        when timeout(5.seconds)
          fail "the loop kept the connection while a write was in flight"
        end
        list_of_served_paths.should eq ["/a"]
        pool.all_slots_free?.should be_false

        connection.close
        connection.gate.send(nil)
        writer_result.receive.should be_a(Exception)
        if held
          pool.slot_miss_count.should eq 1
        else
          await_all_slots_free(pool)
        end

        fresh = IO::Memory.new
        Amber::Server::RequestLoop.new(pool) { |context| context.response.print "b" }
          .process(IO::Memory.new("GET /b HTTP/1.1\r\nHost: x\r\n\r\n"), fresh)
        fresh_response = read_framed_response(IO::Memory.new(fresh.to_s))
        fresh_response.body.should eq "b"
        fresh_response.raw.should_not contain("SUSPEND")
      end
    end

    it "refuses a kept request body's read after its request (Expect: 100-continue), so nothing reaches the next response" do
      pool = poisoned_pool(1)
      kept_body = Channel(IO).new(1)
      read_result = Channel(String).new(1)
      loop = Amber::Server::RequestLoop.new(pool) do |context|
        if context.request.path == "/c"
          if body = context.request.body
            kept_body.send(body)
          end
        else
          body = kept_body.receive
          begin
            body.gets_to_end
            read_result.send("read")
          rescue IO::Error
            read_result.send("refused")
          end
          context.response.print "d"
        end
      end
      output = IO::Memory.new
      loop.process(IO::Memory.new(
        "POST /c HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\nExpect: 100-continue\r\n\r\nGET /d HTTP/1.1\r\nHost: x\r\n\r\n"), output)

      read_result.receive.should eq "refused"
      output.to_s.should_not contain("100 Continue")
      wire = IO::Memory.new(output.to_s)
      read_framed_response(wire).body.should eq ""
      read_framed_response(wire).body.should eq "d"
      pool.all_slots_free?.should be_true
    end

    it "returns the slot and ends the connection when a wrapping output's close raises" do
      pool = poisoned_pool(1)
      list_of_served_paths = [] of String
      loop = Amber::Server::RequestLoop.new(pool) do |context|
        list_of_served_paths << context.request.path
        context.response.output = RaisingCloseOutput.new(context.response.output)
        context.response.print "zzz"
      end
      loop.process(IO::Memory.new("GET /a HTTP/1.1\r\nHost: x\r\n\r\nGET /b HTTP/1.1\r\nHost: x\r\n\r\n"), IO::Memory.new)
      list_of_served_paths.should eq ["/a"]
      pool.all_slots_free?.should be_true
    end

    it "returns each lease exactly once when a write races the release of an output with no lease, on 4 threads" do
      pool = poisoned_pool(1)
      context = Fiber::ExecutionContext::Parallel.new("slot-race", 4)
      random = Random::PCG32.new(SlotFuzz.seed &+ 2)
      list_of_unexpected = [] of Exception
      lock = Mutex.new
      2_000.times do |round|
        source = Amber::Server::RequestSlotSource.new(pool, 4096)
        response = Amber::Server::SlotResponse.new(DiscardingIO.new, source)
        output = round.even? ? PausingSlotOutput.new(DiscardingIO.new, source) : response.slot_output
        output.response = response
        size = random.rand(3) == 0 ? pool.buffer_bytesize * 2 : 1 + random.rand(pool.buffer_bytesize)
        done = Channel(Nil).new(2)
        context.spawn do
          output.write(Bytes.new(size, 1_u8))
          output.flush
        rescue IO::Error | HTTP::Server::ClientError
        rescue error
          lock.synchronize { list_of_unexpected << error }
        ensure
          done.send(nil)
        end
        context.spawn do
          output.retire
        rescue error
          lock.synchronize { list_of_unexpected << error }
        ensure
          done.send(nil)
        end
        2.times { done.receive }
        output.writer_count.should eq 0
        await_all_slots_free(pool)
        pool.free_count.should eq 1
      end
      list_of_unexpected.should be_empty
    end

    it "allocates, with request slots off, within 512 bytes per request of stdlib's processor" do
      requests = 2_000_u16
      calls = 0_u16
      input = "GET / HTTP/1.1\r\nHost: a\r\n\r\n" * requests
      handler = HTTP::Handler::HandlerProc.new do |context|
        calls += 1_u16
        context.response.print "ok"
      end
      # The least of five runs, so an allocation elsewhere in the process
      # (an idle server fiber, another thread) does not count.
      measure = ->(processor : HTTP::Server::RequestProcessor, wire : String) do
        calls = 0_u16
        processor.process(IO::Memory.new(wire), DiscardingIO.new)
        calls.should eq requests
        Array.new(5) do
          calls = 0_u16
          before = GC.stats.total_bytes
          processor.process(IO::Memory.new(wire), DiscardingIO.new)
          allocated = GC.stats.total_bytes - before
          calls.should eq requests
          allocated / requests
        end.min
      end
      stdlib_bytes = measure.call(HTTP::Server::RequestProcessor.new(handler), input)
      loop_bytes = measure.call(Amber::Server::RequestLoop.new(handler), input)
      STDOUT.puts "\nallocation per request: stdlib #{stdlib_bytes.round} B, RequestLoop (slots off) #{loop_bytes.round} B"
      (loop_bytes - stdlib_bytes).should be <= 512

      # Exercise the server-wide target with the same budget and dispatch count.
      options = "OPTIONS * HTTP/1.1\r\nHost: a\r\n\r\n" * requests
      options_stdlib = measure.call(HTTP::Server::RequestProcessor.new(handler), options)
      options_loop = measure.call(Amber::Server::RequestLoop.new(handler), options)
      (options_loop - options_stdlib).should be <= 512
    end

    it "keeps a padded field within the same 512-byte request overhead" do
      check_request_overhead("GET / HTTP/1.1\r\nHost: a \t\r\n\r\n")
    end

    it "stays within the same 512-byte budget with sixteen extra single-value fields" do
      fields = String.build do |io|
        16_u8.times { |index| io << "X-Field-" << index << ": x\r\n" }
      end
      check_request_overhead("GET / HTTP/1.1\r\nHost: a\r\n#{fields}\r\n")
    end
  end

  private def check_request_overhead(request : String) : Nil
    requests = 2_000_u16
    input = request * requests
    completed = 0_u16
    handler = HTTP::Handler::HandlerProc.new do |context|
      context.response.print "ok"
      completed += 1_u16
    end
    # The least of five runs, so an allocation elsewhere in the process
    # (an idle server fiber, another thread) does not count.
    measure = ->(processor : HTTP::Server::RequestProcessor) do
      processor.process(IO::Memory.new(input), DiscardingIO.new)
      Array.new(5_u8) do
        completed = 0_u16
        before = GC.stats.total_bytes
        processor.process(IO::Memory.new(input), DiscardingIO.new)
        allocated = GC.stats.total_bytes - before
        completed.should eq requests
        allocated / requests
      end.min
    end
    stdlib_bytes = measure.call(HTTP::Server::RequestProcessor.new(handler))
    loop_bytes = measure.call(Amber::Server::RequestLoop.new(handler))
    STDOUT.puts "\nallocation per request: stdlib #{stdlib_bytes.round} B, RequestLoop (slots off) #{loop_bytes.round} B"
    (loop_bytes - stdlib_bytes).should be <= 512
  end
{% end %}
