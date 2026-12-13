require "../../spec_helper"

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  require "../../support/observed_request_socket"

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

      {false, true}.each do |buffered|
        it "finishes an idle read without a second dispatch (deadlines: #{deadlines}, buffered: #{buffered})" do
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
          done = Channel(Nil).new(1)
          reaper.connection_count.should eq 0
          spawn(name: "idle HTTP/1 reader") do
            processor.process(socket)
          ensure
            done.send(nil)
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
            reaper.connection_count.should eq(deadlines ? 1 : 0)
            processor.close
            socket.resume.close
            select
            when done.receive
            when timeout(2.seconds)
              fail "Shutdown left an idle request reader blocked"
            end
            calls.should eq 1
            reaper.connection_count.should eq 0
          ensure
            socket.resume.close
            peer.close
            socket.close
            listener.close
          end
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
