require "../../spec_helper"

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  require "../../support/observed_request_socket"

  private def observed_registry(processor : HTTP::Server::RequestProcessor) : Amber::Server::HTTP1RequestReaders
    case processor
    when Amber::Server::RequestLoop
      processor.@readers
    when Amber::Server::RequestProcessorWithDeadlines
      processor.@readers
    else
      raise "Expected an Amber HTTP/1 processor"
    end
  end

  # Inspect the live registry under its own lock, independently of the reaper.
  private def registered_readers(readers : Amber::Server::HTTP1RequestReaders) : UInt32
    readers.@lock.synchronize { readers.@reader_by_id.size.to_u32 }
  end

  private def await_shutdown_signal(event : Channel(Nil), failure : String) : Nil
    select
    when event.receive?
    when timeout(2.seconds)
      fail failure
    end
  end

  private def await_detection_count(server : Amber::HTTP2::DualProtocolServer, count : UInt32) : Nil
    200_u8.times do
      return if server.@pending_protocol_reads.size == count
      sleep 10.milliseconds
    end
    server.@pending_protocol_reads.size.should eq count
  end

  describe "listener read ownership" do
    it "refuses another detection before reading a byte once closed" do
      server = Amber::HTTP2::DualProtocolServer.new(HTTP::LogHandler.new, Amber::Configuration::HTTP2Config.new)
      pending = server.@pending_protocol_reads
      pending.size.should eq 0_u32
      server.close
      # GET can be recognized by peeking. A lone P would require a read
      # and makes an attempted selection visible in the stream position.
      {"GET / HTTP/1.1\r\nHost: localhost\r\n\r\n", "P"}.each do |raw|
        input = IO::Memory.new(raw)
        error = expect_raises(IO::Error, "HTTP protocol selection has stopped") do
          pending.detect(input, true, 1.second)
        end
        error.message.should eq "HTTP protocol selection has stopped"
        input.pos.should eq 0
        pending.size.should eq 0_u32
      end
    end

    it "keeps a pending read registered across close and refuses its buffered result" do
      server = Amber::HTTP2::DualProtocolServer.new(HTTP::LogHandler.new, Amber::Configuration::HTTP2Config.new)
      pending = server.@pending_protocol_reads
      listener = TCPServer.new("127.0.0.1", 0)
      input = ObservedRequestSocket.new("127.0.0.1", listener.local_address.port)
      peer = listener.accept? || raise "Expected a loopback connection"
      input.observe_next_head(true)
      done = Channel(Nil).new
      error_message = nil
      pending.size.should eq 0_u32
      spawn(name: "buffered protocol selection") do
        pending.detect(input, true, 1.second)
      rescue error : IO::Error
        error_message = error.message
      ensure
        done.close
      end
      begin
        peer << "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
        peer.flush
        await_shutdown_signal(input.reached, "Protocol selection did not peek at the request")
        pending.size.should eq 1_u32
        callbacks = 0_u8
        pending.close do |endpoint|
          callbacks += 1_u8
          endpoint.same?(input).should be_true
          # A callback may inspect the registry without taking a nested lock.
          pending.size.should eq 1_u32
        end
        pending.close { callbacks += 1_u8 }
        callbacks.should eq 1_u8
        pending.size.should eq 1_u32
        input.resume.close
        await_shutdown_signal(done, "The released protocol reader did not finish")
        error_message.should eq "HTTP protocol selection has stopped"
        pending.size.should eq 0_u32
      ensure
        input.resume.close
        peer.close
        input.close
        listener.close
        server.close
        await_shutdown_signal(done, "Protocol selection did not exit after cleanup")
      end
    end

    it "releases EOF and transfers a selected request from detection to the HTTP/1 registry" do
      entered = Channel(Nil).new
      finish = Channel(Nil).new
      handler = HTTP::LogHandler.new
      handler.next = ->(context : HTTP::Server::Context) : Nil do
        entered.close
        finish.receive?
        context.response.print "ok"
      end
      server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new,
        timeouts: Amber::Server::ConnectionTimeouts.new)
      registry = observed_registry(server.@processor)
      address = server.bind_tcp("127.0.0.1", 0)
      await_detection_count(server, 0_u32)
      registry.empty?.should be_true
      spawn(name: "listener ownership transitions") { server.listen }
      first = TCPSocket.new("127.0.0.1", address.port)
      first.read_timeout = 5.seconds
      begin
        await_detection_count(server, 1_u32)
        second = TCPSocket.new("127.0.0.1", address.port)
        await_detection_count(server, 2_u32)
        second.close
        await_detection_count(server, 1_u32)
        registry.empty?.should be_true
        first << "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n"
        first.flush
        await_shutdown_signal(entered, "The HTTP/1 handler never received the connection")
        await_detection_count(server, 0_u32)
        registered_readers(registry).should eq 1_u32
        server.close
        registered_readers(registry).should eq 1_u32
        finish.close
        reply = HTTP::Client::Response.from_io(first)
        reply.body.should eq "ok"
        reply.headers["Connection"].should eq "close"
        first.read_byte.should be_nil
        registry.empty?.should be_true
        await_detection_count(server, 0_u32)
      ensure
        finish.close
        second.try(&.close)
        first.close
        server.close unless server.closed?
      end
    end

    it "releases all initial waits without a connection limit or a reaper" do
      handler = HTTP::LogHandler.new
      calls = 0_u8
      handler.next = ->(_context : HTTP::Server::Context) : Nil { calls += 1_u8 }
      server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new,
        timeouts: Amber::Server::ConnectionTimeouts.new)
      address = server.bind_tcp("127.0.0.1", 0)
      await_detection_count(server, 0_u32)
      server.reaper.should be_nil
      spawn(name: "unlimited protocol reader") { server.listen }
      first = TCPSocket.new("127.0.0.1", address.port)
      second = TCPSocket.new("127.0.0.1", address.port)
      first.read_timeout = 3.seconds
      second.read_timeout = 3.seconds
      begin
        await_detection_count(server, 2_u32)
        server.close
        await_detection_count(server, 0_u32)
        first.read_byte.should be_nil
        second.read_byte.should be_nil
        calls.should eq 0_u8
      ensure
        first.close
        second.close
        server.close unless server.closed?
      end
    end
  end

  describe "HTTP/1 shutdown during the next request read" do
    {false, true}.each do |deadlines|
      it "keeps the active handler's input open until it finishes (deadlines: #{deadlines})" do
        first = "POST /one HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\n\r\nx"
        input = IO::Memory.new(first + "GET /two HTTP/1.1\r\nHost: x\r\n\r\n")
        output = IO::Memory.new
        reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
        handler = HTTP::LogHandler.new
        processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper) : Amber::Server::RequestLoop.new(handler)
        calls = 0_u8
        handler.next = ->(context : HTTP::Server::Context) : Nil do
          calls += 1_u8
          processor.close
          context.response.print context.request.body.should_not(be_nil).gets_to_end
        end
        processor.process(input, output)
        calls.should eq 1
        input.pos.should eq first.bytesize
        output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 1\r\n\r\nx"
        reaper.connection_count.should eq 0
      end

      {:direct, :stapled, :replayed}.each do |transport|
        {false, true}.each do |buffered|
          it "finishes an idle read without a second dispatch (deadlines: #{deadlines}, buffered: #{buffered}, transport: #{transport})" do
            first = "GET /one HTTP/1.1\r\nHost: x\r\n\r\n"
            second = "GET /two HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
            listener = TCPServer.new("127.0.0.1", 0)
            socket = ObservedRequestSocket.new("127.0.0.1", listener.local_address.port)
            peer = listener.accept? || raise "Expected a loopback connection"
            peer.read_timeout = 3.seconds
            reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
            handler = HTTP::LogHandler.new
            processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper) : Amber::Server::RequestLoop.new(handler)
            calls = 0_u8
            handler.next = ->(context : HTTP::Server::Context) : Nil do
              calls += 1_u8
              context.response.print context.request.path
              socket.observe_next_head(buffered) if calls == 1
            end
            io = case transport
                 when :stapled
                   IO::Stapled.new(socket, socket)
                 when :replayed
                   pair = IO::Stapled.new(socket, socket, sync_close: true)
                   Amber::HTTP2::ReplayedIO.new(Bytes.empty, pair)
                 else
                   socket
                 end
            readers = observed_registry(processor)
            registered_readers(readers).should eq 0_u32
            done = Channel(Nil).new
            reaper.connection_count.should eq 0
            spawn(name: "idle HTTP/1 reader") do
              processor.process(io)
            ensure
              done.close
            end
            begin
              peer << first
              peer << second if buffered
              peer.flush
              HTTP::Client::Response.from_io(peer).body.should eq "/one"
              select
              when socket.reached.receive
              when timeout(3.seconds)
                fail "The processor did not reach the second head read"
              end
              calls.should eq 1
              registered_readers(readers).should eq 1_u32
              reaper.connection_count.should eq(deadlines ? 1 : 0)
              processor.close
              socket.resume.close
              await_shutdown_signal(done, "Shutdown left an idle request reader blocked")
              calls.should eq 1
              registered_readers(readers).should eq 0_u32
              reaper.connection_count.should eq 0
              # Only the pending read belongs to the processor. The caller
              # still owns the socket and can write until it closes the pair.
              socket.closed?.should be_false
              peer.closed?.should be_false
              socket << "x"
              socket.flush
              peer.read_byte.should eq 120_u8
            ensure
              socket.resume.close
              peer.close
              socket.close
              listener.close
              await_shutdown_signal(done, "The idle reader did not exit after cleanup")
            end
          end
        end
      end

      {false, true}.each do |served_first|
        {false, true}.each do |stapled|
          it "wakes only the input when the writer is distinct (deadlines: #{deadlines}, stapled: #{stapled}, after response: #{served_first})" do
            listener = TCPServer.new("127.0.0.1", 0)
            input = ObservedRequestSocket.new("127.0.0.1", listener.local_address.port)
            peer = listener.accept? || raise "Expected a loopback connection"
            output = IO::Memory.new
            handler = HTTP::LogHandler.new
            calls = 0_u8
            handler.next = ->(context : HTTP::Server::Context) : Nil do
              calls += 1_u8
              context.response.print "one"
              input.observe_next_head(false)
            end
            reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
            processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper) : Amber::Server::RequestLoop.new(handler)
            readers = observed_registry(processor)
            readers.empty?.should be_true
            output.size.should eq 0
            reaper.connection_count.should eq 0
            input.observe_next_head(false) unless served_first
            expected = served_first ? "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 3\r\n\r\none" : ""
            expected_calls = served_first ? 1_u8 : 0_u8
            done = Channel(Nil).new
            spawn(name: "split HTTP/1 reader") do
              if stapled
                processor.process(IO::Stapled.new(input, output))
              else
                processor.process(input, output)
              end
            ensure
              done.close
            end
            begin
              if served_first
                peer << "GET / HTTP/1.1\r\nHost: x\r\n\r\n"
                peer.flush
              end
              await_shutdown_signal(input.reached, "The split input never reached the selected read")
              calls.should eq expected_calls
              registered_readers(readers).should eq 1_u32
              reaper.connection_count.should eq(deadlines ? 1 : 0)
              output.closed?.should be_false
              output.to_s.should eq expected
              processor.close
              await_shutdown_signal(done, "Shutdown did not wake the separate input")
              readers.empty?.should be_true
              reaper.connection_count.should eq 0
              peer.closed?.should be_false
              calls.should eq expected_calls
              output.closed?.should be_false
              output.to_s.should eq expected
              output << "still open"
              output.to_s.should eq(expected + "still open")
            ensure
              peer.close
              input.close
              listener.close
              await_shutdown_signal(done, "The split input did not exit after cleanup")
            end
          end
        end
      end

      it "drains two blocked readers while one handler finishes (deadlines: #{deadlines})" do
        listener = TCPServer.new("127.0.0.1", 0)
        first = ObservedRequestSocket.new("127.0.0.1", listener.local_address.port)
        first_peer = listener.accept? || raise "Expected the first loopback connection"
        second = ObservedRequestSocket.new("127.0.0.1", listener.local_address.port)
        second_peer = listener.accept? || raise "Expected the second loopback connection"
        first.observe_next_head(false)
        second.observe_next_head(false)
        replay = Amber::HTTP2::ReplayedIO.new(Bytes.empty, second)
        wrapped = IO::Stapled.new(replay, second)
        raw = "POST /active HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\n\r\nx"
        input = IO::Memory.new(raw + "GET /next HTTP/1.1\r\nHost: x\r\n\r\n")
        output = IO::Memory.new
        reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
        handler = HTTP::LogHandler.new
        processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper) : Amber::Server::RequestLoop.new(handler)
        readers = observed_registry(processor)
        first_done = Channel(Nil).new
        second_done = Channel(Nil).new
        start_active = Channel(Nil).new
        handling = Channel(Nil).new
        finish = Channel(Nil).new
        active_done = Channel(Nil).new
        calls = 0_u8
        handler.next = ->(context : HTTP::Server::Context) : Nil do
          calls += 1_u8
          handling.close
          finish.receive?
          context.response.print context.request.body.should_not(be_nil).gets_to_end
        end
        readers.empty?.should be_true
        registered_readers(readers).should eq 0_u32
        spawn(name: "first HTTP/1 reader") do
          processor.process(first)
        ensure
          first_done.close
        end
        spawn(name: "second HTTP/1 reader") do
          processor.process(wrapped)
        ensure
          second_done.close
        end
        spawn(name: "active HTTP/1 handler") do
          start_active.receive?
          processor.process(input, output)
        ensure
          active_done.close
        end
        begin
          await_shutdown_signal(first.reached, "First head read never started")
          await_shutdown_signal(second.reached, "Second head read never started")
          registered_readers(readers).should eq 2_u32
          start_active.close
          await_shutdown_signal(handling, "The active handler never started")
          registered_readers(readers).should eq 3_u32
          input.pos.should eq(raw.bytesize - 1)
          output.size.should eq 0
          processor.close
          processor.close
          await_shutdown_signal(first_done, "First reader remained blocked")
          await_shutdown_signal(second_done, "Second reader remained blocked")
          first_peer.closed?.should be_false
          second_peer.closed?.should be_false
          registered_readers(readers).should eq 1_u32
          reaper.connection_count.should eq(deadlines ? 1 : 0)
          input.closed?.should be_false
          input.pos.should eq(raw.bytesize - 1)
          output.size.should eq 0
          finish.close
          await_shutdown_signal(active_done, "The handler did not finish its response")
          calls.should eq 1
          input.pos.should eq raw.bytesize
          output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 1\r\n\r\nx"
          registered_readers(readers).should eq 0_u32
          readers.empty?.should be_true
          reaper.connection_count.should eq 0
        ensure
          start_active.close
          finish.close
          first_peer.close
          second_peer.close
          first.close
          second.close
          listener.close
          await_shutdown_signal(first_done, "First reader did not exit after cleanup")
          await_shutdown_signal(second_done, "Second reader did not exit after cleanup")
          await_shutdown_signal(active_done, "Active handler did not exit after cleanup")
        end
      end
    end
  end

  describe Amber::Server::HTTP1RequestReaders do
    describe "#empty?" do
      it "registers through dispatch and releases on EOF" do
        readers = Amber::Server::HTTP1RequestReaders.new
        handler = HTTP::LogHandler.new
        registered = false
        handler.next = ->(_context : HTTP::Server::Context) : Nil { registered = !readers.empty? }
        processor = Amber::Server::RequestLoop.new(handler, readers: readers)
        readers.empty?.should be_true
        processor.process(IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n"), IO::Memory.new)
        registered.should be_true
        readers.empty?.should be_true
      end

      context "at the boundary: the connection changes protocols" do
        it "releases the reader before the upgrade callback takes ownership" do
          readers = Amber::Server::HTTP1RequestReaders.new
          handler = HTTP::LogHandler.new
          registered = false
          detached = false
          handler.next = ->(context : HTTP::Server::Context) : Nil do
            registered = !readers.empty?
            context.response.status = HTTP::Status::SWITCHING_PROTOCOLS
            context.response.upgrade do |_io|
              detached = readers.empty?
            end
          end
          processor = Amber::Server::RequestLoop.new(handler, readers: readers)
          readers.empty?.should be_true
          processor.process(IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n"), IO::Memory.new)
          registered.should be_true
          detached.should be_true
          readers.empty?.should be_true
        end
      end

      context "just past the boundary: the processor has closed" do
        it "releases a refused head and declines a later registration" do
          readers = Amber::Server::HTTP1RequestReaders.new
          handler = HTTP::LogHandler.new
          processor = Amber::Server::RequestLoop.new(handler, readers: readers)
          refused = IO::Memory.new
          processor.process(IO::Memory.new("GET / HTTP/1.1\r\n\r\n"), refused)
          refused.to_s.should start_with "HTTP/1.1 400 Bad Request\r\n"
          readers.empty?.should be_true
          processor.close
          input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n")
          processor.process(input, IO::Memory.new)
          input.pos.should eq 0
          readers.empty?.should be_true
        end
      end
    end
  end
{% end %}

describe Amber::Server::RequestSlotSource do
  describe "#http1_closing?" do
    it "keeps shutdown requested across a repeated close" do
      shutdown = Amber::Server::HTTP1Shutdown.new
      source = Amber::Server::RequestSlotSource.new(nil, 4096, http1_shutdown: shutdown)
      shutdown.requested?.should be_false
      source.http1_closing?.should be_false
      shutdown.request
      shutdown.requested?.should be_true
      source.http1_closing?.should be_true
      shutdown.request
      shutdown.requested?.should be_true
      source.http1_closing?.should be_true
    end

    context "at the boundary: the processor requests shutdown" do
      it "reaches both active sources and a source created after shutdown" do
        shutdown = Amber::Server::HTTP1Shutdown.new
        first = Amber::Server::RequestSlotSource.new(nil, 4096, http1_shutdown: shutdown)
        second = Amber::Server::RequestSlotSource.new(nil, 4096, http1_shutdown: shutdown)
        first.http1_closing?.should be_false
        second.http1_closing?.should be_false
        shutdown.request
        first.http1_closing?.should be_true
        second.http1_closing?.should be_true
        later = Amber::Server::RequestSlotSource.new(nil, 4096, http1_shutdown: shutdown)
        later.http1_closing?.should be_true
      end
    end

    context "just past the boundary: a different processor or no HTTP/1 owner" do
      it "keeps another processor and a detached buffer source independent" do
        shutdown = Amber::Server::HTTP1Shutdown.new
        other = Amber::Server::HTTP1Shutdown.new
        independent = Amber::Server::RequestSlotSource.new(nil, 4096, http1_shutdown: other)
        detached = Amber::Server::RequestSlotSource.new(nil, 4096)
        independent.http1_closing?.should be_false
        detached.http1_closing?.should be_false
        shutdown.request
        independent.http1_closing?.should be_false
        detached.http1_closing?.should be_false
        other.request
        independent.http1_closing?.should be_true
        detached.http1_closing?.should be_false
      end
    end
  end
end

describe Amber::Server::ConnectionTimeouts do
  describe "#needs_reaper?" do
    it "enables a reaper for each independent connection timeout" do
      span = 1.second
      Amber::Server::ConnectionTimeouts.new(keep_alive: span).needs_reaper?.should be_true
      Amber::Server::ConnectionTimeouts.new(request_head: span).needs_reaper?.should be_true
      Amber::Server::ConnectionTimeouts.new(request_body: span).needs_reaper?.should be_true
      Amber::Server::ConnectionTimeouts.new(write: span).needs_reaper?.should be_true
      Amber::Server::ConnectionTimeouts.new(keep_alive_under_pressure: span).needs_reaper?.should be_true
    end

    context "at the boundary: the first configured second" do
      it "starts with one second for the head" do
        Amber::Server::ConnectionTimeouts.from_seconds(0, 1).needs_reaper?.should be_true
      end
    end

    context "just past the boundary: zero or absent settings" do
      it "leaves the reaper off when all timeouts are disabled or absent" do
        Amber::Server::ConnectionTimeouts.from_seconds(0, 0).needs_reaper?.should be_false
        Amber::Server::ConnectionTimeouts.new.needs_reaper?.should be_false
      end
    end
  end
end
