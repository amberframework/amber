require "../../spec_helper"

# Review 1 (M2): a response's upgrade writes as a counted call on its
# output, and a finished response cannot set an upgrade handler.
{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  private def spec_slot_response(connection : IO = IO::Memory.new) : Amber::Server::SlotResponse
    Amber::Server::SlotResponse.new(connection, Amber::Server::RequestSlotSource.new(Amber::Server::RequestSlotPool.new(1, 4096), 4096))
  end

  # The response buffer size the framing examples below ask for. A request
  # slot pool rounds it up to whole pages (`RequestSlotPool.round_to_pages`),
  # so each example reads the size the loop really buffers.
  private FRAMING_BUFFER_BYTESIZE = 4_096_u32

  # Serves *first* (a keep-alive request) and then a second request on one
  # connection, with response buffers from a request slot pool (*slots*) or
  # from the connection's own heap lease. The first request's handler prints
  # `x` bytes, one print for each size in *list_of_write_sizes*, in order.
  # The buffers are *buffer_bytesize* bytes (rounded up to whole pages with
  # slots on). Returns the wire bytes and how many requests the loop
  # dispatched: 2 means the connection was reused.
  private def serve_body_of(first : String, list_of_write_sizes : Array(Int32), *, slots : Bool,
                            buffer_bytesize : UInt32 = FRAMING_BUFFER_BYTESIZE) : {String, UInt8}
    output = IO::Memory.new
    calls = 0_u8
    pool = slots ? Amber::Server::RequestSlotPool.new(1, buffer_bytesize) : nil
    processor = Amber::Server::RequestLoop.new(pool, buffer_bytesize) do |context|
      calls += 1_u8
      if calls == 1_u8
        list_of_write_sizes.each { |size| context.response.print("x" * size) }
      end
    end
    processor.buffer_bytesize.should eq(slots ? Amber::Server::RequestSlotPool.round_to_pages(buffer_bytesize) : buffer_bytesize)
    processor.process(IO::Memory.new(first + "GET /next HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"), output)
    {output.to_s, calls}
  end

  # The buffer size a loop built by `serve_body_of` buffers responses in.
  private def framing_edge(slots : Bool) : Int32
    (slots ? Amber::Server::RequestSlotPool.round_to_pages(FRAMING_BUFFER_BYTESIZE) : FRAMING_BUFFER_BYTESIZE).to_i32
  end

  # The first response's head (up to and including its blank line) and the rest of the wire.
  private def split_first_head(wire : String) : {String, String}
    head_end = wire.index("\r\n\r\n") || fail "no response head in #{wire.inspect}"
    {wire[0, head_end + 4], wire[(head_end + 4)..]}
  end

  # The size of each write for *edge*: each `{edge_count, offset}` pair is
  # one write of `edge_count * edge + offset` bytes, so `{1, -1}` is
  # `buffer_bytesize - 1` bytes and `{0, 1}` is one byte.
  private def write_sizes(edge : Int32, list_of_terms : Array({Int32, Int32})) : Array(Int32)
    list_of_terms.map { |(edge_count, offset)| edge_count * edge + offset }
  end

  # Serves one keep-alive GET whose handler runs *handler* with the response
  # and the connection's wire so far, then a second request; slots off, so
  # the buffer is exactly FRAMING_BUFFER_BYTESIZE. Returns the wire bytes and
  # how many requests the loop dispatched.
  private def serve_watching_the_wire(&handler : HTTP::Server::Response, IO::Memory ->) : {String, UInt8}
    output = IO::Memory.new
    calls = 0_u8
    processor = Amber::Server::RequestLoop.new(nil, FRAMING_BUFFER_BYTESIZE) do |context|
      calls += 1_u8
      handler.call(context.response, output) if calls == 1_u8
    end
    processor.process(IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"), output)
    {output.to_s, calls}
  end

  describe Amber::Server::SlotResponse do
    describe "#upgrade" do
      it "writes the status line and headers to the connection and sets the handler, counted on the output" do
        connection = IO::Memory.new
        response = spec_slot_response(connection)
        response.status = HTTP::Status::SWITCHING_PROTOCOLS
        response.upgrade { |_io| }
        connection.to_s.should start_with("HTTP/1.1 101 Switching Protocols\r\n")
        response.upgrade_handler.should_not be_nil
        response.slot_output.writer_count.should eq 0
      end

      context "at the boundary: another fiber is running a call on the output" do
        it "waits for that call before it writes" do
          connection = IO::Memory.new
          response = spec_slot_response(connection)
          holding = Channel(Nil).new
          release = Channel(Nil).new
          spawn do
            response.slot_output.synchronize_calls do
              holding.send(nil)
              release.receive
            end
          end
          holding.receive
          upgraded = Channel(Nil).new(1)
          spawn do
            response.upgrade { |_io| }
            upgraded.send(nil)
          end
          sleep 10.milliseconds
          connection.to_s.should eq ""
          release.send(nil)
          upgraded.receive
          connection.to_s.should start_with("HTTP/1.1 200 OK")
        end
      end

      context "just past the boundary: the output closed (and retired) while the upgrade waited" do
        it "raises IO::Error, writes nothing and sets no handler" do
          connection = IO::Memory.new
          response = spec_slot_response(connection)
          response.headers["Content-Length"] = "0"
          holding = Channel(Nil).new
          release = Channel(Nil).new
          spawn do
            response.slot_output.synchronize_calls do
              holding.send(nil)
              release.receive
              response.slot_output.close
            end
          end
          holding.receive
          ending = Channel(String).new(1)
          spawn do
            response.upgrade { |_io| }
            ending.send("upgraded")
          rescue IO::Error
            ending.send("refused")
          end
          sleep 10.milliseconds
          release.send(nil)
          ending.receive.should eq "refused"
          response.upgrade_handler.should be_nil
          connection.to_s.scan("HTTP/1.1").size.should eq 1
        end
      end
    end

    describe "#upgrade_handler=" do
      it "sets the handler on an open response" do
        response = spec_slot_response
        handler = ->(_io : IO) { }
        response.upgrade_handler = handler
        response.upgrade_handler.should eq handler
      end

      context "at the boundary: the output is closed but the response not yet retired" do
        it "still sets it, as RequestLoop reads it only before it retires the response" do
          response = spec_slot_response
          response.slot_output.close
          response.upgrade_handler = ->(_io : IO) { }
          response.upgrade_handler.should_not be_nil
        end
      end

      context "just past the boundary: the response retired" do
        it "raises IO::Error" do
          response = spec_slot_response
          response.retire
          expect_raises(IO::Error, "Closed stream: this response's request has finished") { response.upgrade_handler = ->(_io : IO) { } }
        end
      end
    end
  end

  describe Amber::Server::SlotOutput do
    describe "#counted_call" do
      it "runs the block counted on a lease it binds" do
        response = spec_slot_response
        output = response.slot_output
        writers = 0
        output.counted_call { writers = output.writer_count }
        writers.should eq 1
        output.writer_count.should eq 0
      end

      context "at the boundary: inside another call of the same fiber" do
        it "runs at once, counted twice" do
          response = spec_slot_response
          output = response.slot_output
          writers = 0
          output.counted_call { output.counted_call { writers = output.writer_count } }
          writers.should eq 2
        end
      end

      context "just past the boundary: the output retired" do
        it "raises IO::Error without running the block" do
          response = spec_slot_response
          response.retire
          ran = false
          expect_raises(IO::Error, /\AClosed stream\z/) { response.slot_output.counted_call { ran = true } }
          ran.should be_false
        end
      end
    end

    describe "#free_its_heap_buffer" do
      it "frees the buffer of the fresh heap lease a retired output wrote on, and leaves the connection's lease alone" do
        source = Amber::Server::RequestSlotSource.new(nil, 4096)
        # An open response keeps the connection's own lease bound, so the
        # next response's output writes on a fresh heap lease.
        open_response = Amber::Server::SlotResponse.new(IO::Memory.new, source)
        open_response.print("a")
        connection_lease = source.connection_lease.should_not be_nil
        response = Amber::Server::SlotResponse.new(IO::Memory.new, source)
        response.print("b")
        response.retire.should be_true
        fresh_lease = response.slot_output.@lease.get.should be_a(Amber::Server::HeapRequestSlotLease)
        fresh_lease.should_not be(connection_lease)

        response.slot_output.free_its_heap_buffer.should be_true
        fresh_lease.buffer.null?.should be_true
        connection_lease.buffer.null?.should be_false
        response.slot_output.free_its_heap_buffer.should be_false
        open_response.retire.should be_true
      end

      it "leaves a pool slot, which is back in the pool, alone" do
        pool = Amber::Server::RequestSlotPool.new(1, 4096)
        response = Amber::Server::SlotResponse.new(IO::Memory.new, Amber::Server::RequestSlotSource.new(pool, 4096))
        response.print("a")
        response.retire.should be_true
        response.slot_output.free_its_heap_buffer.should be_false
        slot = pool.list_of_slots.first
        slot.free?.should be_true
        slot.buffer.null?.should be_false
      end

      context "at the boundary: the output retired just as its last write left" do
        it "frees the pool miss's fallback buffer" do
          pool = Amber::Server::RequestSlotPool.new(1, 4096)
          pool.try_take.should_not be_nil
          response = Amber::Server::SlotResponse.new(IO::Memory.new, Amber::Server::RequestSlotSource.new(pool, 4096))
          response.print("a")
          response.retire.should be_true
          pool.slot_miss_count.should eq 1
          fallback_lease = response.slot_output.@lease.get.should be_a(Amber::Server::HeapRequestSlotLease)
          response.slot_output.free_its_heap_buffer.should be_true
          fallback_lease.buffer.null?.should be_true
        end
      end

      context "just past the boundary: the output is still open, or retired with a write in flight (quarantined)" do
        it "keeps the buffer for the writer" do
          pool = Amber::Server::RequestSlotPool.new(1, 4096)
          pool.try_take.should_not be_nil
          response = Amber::Server::SlotResponse.new(IO::Memory.new, Amber::Server::RequestSlotSource.new(pool, 4096))
          response.print("a")
          fallback_lease = response.slot_output.@lease.get.should be_a(Amber::Server::HeapRequestSlotLease)
          response.slot_output.free_its_heap_buffer.should be_false

          writing = Channel(Nil).new
          release = Channel(Nil).new
          spawn do
            response.slot_output.counted_call do
              writing.send(nil)
              release.receive
            end
          rescue IO::Error
          end
          writing.receive
          response.retire.should be_false
          response.slot_output.free_its_heap_buffer.should be_false
          fallback_lease.buffer.null?.should be_false
          release.send(nil)
        end
      end
    end

    describe "#try_synchronize_calls" do
      it "runs the block and returns true when no call is running" do
        spec_slot_response.slot_output.try_synchronize_calls { }.should be_true
      end

      context "at the boundary: the current fiber runs a call" do
        it "runs the block and returns true" do
          output = spec_slot_response.slot_output
          output.synchronize_calls { output.try_synchronize_calls { }.should be_true }
        end
      end

      context "just past the boundary: another fiber runs a call" do
        it "returns false at once" do
          output = spec_slot_response.slot_output
          holding = Channel(Nil).new
          release = Channel(Nil).new
          spawn do
            output.synchronize_calls do
              holding.send(nil)
              release.receive
            end
          end
          holding.receive
          output.try_synchronize_calls { }.should be_false
          release.send(nil)
        end
      end
    end
  end

  # A buffered HTTP/1 response gets `Content-Length` while its body fits the
  # response buffer, and is framed by chunks (HTTP/1.1) or by the connection
  # closing (HTTP/1.0) once it outgrows it (RFC 9112 §§6.1 and 6.3). The edge
  # is the buffer's size (`buffer_bytesize`), however the handler splits its
  # writes.
  describe "body framing at the response buffer size (#1978)" do
    {true, false}.each do |slots|
      context "with request slots #{slots ? "on" : "off"}" do
        context "at the boundary: exactly buffer_bytesize bytes" do
          {"one write" => [{1, 0}], "buffer_bytesize - 1, then 1" => [{1, -1}, {0, 1}], "1, then buffer_bytesize - 1" => [{0, 1}, {1, -1}]}.each do |split, list_of_terms|
            it "sends Content-Length: buffer_bytesize and no Transfer-Encoding on HTTP/1.1, written as #{split}, and keeps the connection" do
              edge = framing_edge(slots)
              wire, calls = serve_body_of("GET / HTTP/1.1\r\nHost: x\r\n\r\n", write_sizes(edge, list_of_terms), slots: slots)
              head, rest = split_first_head(wire)
              head.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: #{edge}\r\n\r\n"
              rest.should start_with("x" * edge + "HTTP/1.1 200 OK\r\n")
              calls.should eq 2_u8
            end

            it "sends Content-Length: buffer_bytesize on HTTP/1.0 keep-alive, written as #{split}, and keeps the connection" do
              edge = framing_edge(slots)
              wire, calls = serve_body_of("GET / HTTP/1.0\r\nHost: x\r\nConnection: keep-alive\r\n\r\n", write_sizes(edge, list_of_terms), slots: slots)
              head, rest = split_first_head(wire)
              head.should eq "HTTP/1.0 200 OK\r\nConnection: keep-alive\r\nContent-Length: #{edge}\r\n\r\n"
              rest.should start_with("x" * edge + "HTTP/1.1 200 OK\r\n")
              calls.should eq 2_u8
            end
          end
        end

        context "just past the boundary: buffer_bytesize + 1 bytes" do
          {"one write" => [{1, 1}], "buffer_bytesize, then 1" => [{1, 0}, {0, 1}], "buffer_bytesize - 1, then 2" => [{1, -1}, {0, 2}],
           "1, then buffer_bytesize" => [{0, 1}, {1, 0}]}.each do |split, list_of_terms|
            it "sends Transfer-Encoding: chunked, every byte and the last chunk on HTTP/1.1, written as #{split}, and keeps the connection" do
              edge = framing_edge(slots)
              wire, calls = serve_body_of("GET / HTTP/1.1\r\nHost: x\r\n\r\n", write_sizes(edge, list_of_terms), slots: slots)
              head, rest = split_first_head(wire)
              head.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nTransfer-Encoding: chunked\r\n\r\n"
              HTTP::ChunkedContent.new(IO::Memory.new(rest)).gets_to_end.should eq "x" * (edge + 1)
              rest.should contain("\r\n0\r\n\r\nHTTP/1.1 200 OK\r\n")
              calls.should eq 2_u8
            end

            it "sends no length and Connection: close on HTTP/1.0 keep-alive, written as #{split}, and ends the connection after the body" do
              edge = framing_edge(slots)
              wire, calls = serve_body_of("GET / HTTP/1.0\r\nHost: x\r\nConnection: keep-alive\r\n\r\n", write_sizes(edge, list_of_terms), slots: slots)
              head, rest = split_first_head(wire)
              head.should eq "HTTP/1.0 200 OK\r\nConnection: close\r\n\r\n"
              rest.should eq "x" * (edge + 1)
              calls.should eq 1_u8
            end
          end
        end
      end
    end

    # The largest buffer `server.request_slots.buffer_bytesize` accepts frames
    # a body the same way: a full buffer gets `Content-Length` (#2143).
    describe "body framing at the largest response buffer, 1,048,576 bytes" do
      {true, false}.each do |slots|
        context "with request slots #{slots ? "on" : "off"}" do
          context "at the boundary: exactly 1,048,576 bytes in one write" do
            it "sends Content-Length: 1048576 and keeps the connection" do
              wire, calls = serve_body_of("GET / HTTP/1.1\r\nHost: x\r\n\r\n", [1_048_576], slots: slots,
                buffer_bytesize: Amber::Configuration::RequestSlotsConfig::MAX_BUFFER_BYTESIZE)
              head, rest = split_first_head(wire)
              head.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 1048576\r\n\r\n"
              rest.should start_with("x" * 1_048_576 + "HTTP/1.1 200 OK\r\n")
              calls.should eq 2_u8
            end
          end

          context "just past the boundary: 1,048,577 bytes in one write" do
            it "sends Transfer-Encoding: chunked and every byte" do
              wire, calls = serve_body_of("GET / HTTP/1.1\r\nHost: x\r\n\r\n", [1_048_577], slots: slots,
                buffer_bytesize: Amber::Configuration::RequestSlotsConfig::MAX_BUFFER_BYTESIZE)
              head, rest = split_first_head(wire)
              head.should_not contain "Content-Length"
              head.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nTransfer-Encoding: chunked\r\n\r\n"
              HTTP::ChunkedContent.new(IO::Memory.new(rest)).gets_to_end.should eq "x" * 1_048_577
              calls.should eq 2_u8
            end
          end
        end
      end
    end

    # A write of exactly buffer_bytesize is held in the buffer only when the
    # buffer is empty, the headers are not committed and the output buffers
    # at all; in every other state it goes out as `IO::Buffered` sends it.
    context "just past the boundary: a buffer_bytesize write in a state where it is not held" do
      it "sends it as a chunk at the write once the headers are committed by a flush" do
        on_the_wire_at_write = ""
        wire, calls = serve_watching_the_wire do |response, connection|
          response.print "a"
          response.flush
          response.print("x" * FRAMING_BUFFER_BYTESIZE)
          on_the_wire_at_write = connection.to_s
        end
        on_the_wire_at_write.should end_with("1\r\na\r\n#{FRAMING_BUFFER_BYTESIZE.to_s(16)}\r\n#{"x" * FRAMING_BUFFER_BYTESIZE}\r\n")
        head, rest = split_first_head(wire)
        head.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nTransfer-Encoding: chunked\r\n\r\n"
        HTTP::ChunkedContent.new(IO::Memory.new(rest)).gets_to_end.should eq "a" + "x" * FRAMING_BUFFER_BYTESIZE
        calls.should eq 2_u8
      end

      {"sync" => "sync = true", "flush_on_newline" => "flush_on_newline = true"}.each do |setting, words|
        it "sends it at the write when the output has #{words}" do
          on_the_wire_at_write = ""
          wire, calls = serve_watching_the_wire do |response, connection|
            output = response.output
            fail "the response output is not buffered" unless output.is_a?(IO::Buffered)
            if setting == "sync"
              output.sync = true
            else
              output.flush_on_newline = true
            end
            response.print("x" * FRAMING_BUFFER_BYTESIZE)
            on_the_wire_at_write = connection.to_s
          end
          on_the_wire_at_write.should end_with("#{FRAMING_BUFFER_BYTESIZE.to_s(16)}\r\n#{"x" * FRAMING_BUFFER_BYTESIZE}\r\n")
          head, rest = split_first_head(wire)
          head.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nTransfer-Encoding: chunked\r\n\r\n"
          HTTP::ChunkedContent.new(IO::Memory.new(rest)).gets_to_end.should eq "x" * FRAMING_BUFFER_BYTESIZE
          calls.should eq 2_u8
        end
      end
    end
  end
{% end %}
