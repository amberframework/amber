# The cases of Crystal's own `HTTP::Server::RequestProcessor` spec, run
# against `Amber::Server::RequestLoop` with request slots off and on, to
# show the two loops agree (design AC12, section 4).
#
# Copied from spec/std/http/server/request_processor_spec.cr (and
# `RaiseIOError` from spec/support/io.cr) at crystal-lang/crystal tag
# 1.22.3, commit 3462c0774d5353a76c5f95cf51cea597ba7b8f29. The fixtures include
# Host on HTTP/1.1 and expect close on refusals and buffered responses to
# unread bodies. A seven-byte final "hello" body includes its trailing CRLF.
#
# Copyright 2012-2026 Manas Technology Solutions.
#
# Licensed under the Apache License, Version 2.0 (the "License"); you may
# not use this file except in compliance with the License. You may obtain a
# copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
# WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
# License for the specific language governing permissions and limitations
# under the License.

require "../../spec_helper"
require "log/spec"

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  private def requestize(string)
    string.gsub('\n', "\r\n")
  end

  private class RaiseIOError < IO
    getter writes = 0

    def initialize(@raise_on_write = false)
    end

    def read(slice : Bytes)
      raise IO::Error.new("...")
    end

    def write(slice : Bytes) : Nil
      @writes += 1
      raise IO::Error.new("...") if @raise_on_write
    end

    def flush
      raise IO::Error.new("...")
    end
  end

  # Expose retries after a failed header. All writes after the first succeed.
  private class PartialHeaderOutput < IO::Memory
    @has_failed = false

    # Writes one byte of the status line and raises once.
    def write(slice : Bytes) : Nil
      return super if @has_failed || slice.empty?
      @has_failed = true
      super(slice[0, 1])
      raise IO::Error.new("Partial response header")
    end
  end

  # Succeeds after the first failure so a retry or reuse is visible.
  private class PartialPayloadOutput < IO::Memory
    @failed = false

    def initialize(@fail_flush : Bool)
      super()
    end

    # Accepts the first payload byte and fails before its neighbor.
    def write(slice : Bytes) : Nil
      if !@failed && !@fail_flush && slice == "xy".to_slice
        super(slice[0, 1])
        @failed = true
        raise IO::Error.new("Partial body")
      end
      super
    end

    # Fails once after the payload has reached the transport.
    def flush : Nil
      if !@failed && @fail_flush && to_s.ends_with?("xy")
        @failed = true
        raise IO::Error.new("Payload flush")
      end
      super
    end
  end

  # Keeps the pending bytes intact after a transport accepts the first byte.
  private class RetainingFlushOutput < IO::Memory
    getter flushes = 0_u8
    getter accepted = ""

    # A second flush would replay the pending bytes.
    def flush : Nil
      @flushes += 1_u8
      if @flushes == 1_u8
        @accepted = to_s.byte_slice(0, 1)
        raise IO::Error.new("Partial transport flush")
      end
      @accepted += to_s
    end
  end

  # Fails after the kernel accepts one byte. A later write can succeed
  # unless the HTTP processor has shut down this socket's write half.
  private class FirstWriteFailsSocket < TCPSocket
    getter? failed = false
    getter attempts = 0_u8

    private def unbuffered_write(slice : Bytes) : Nil
      return if slice.empty?
      @attempts += 1_u8
      return super if @failed
      @failed = true
      super(slice[0, 1])
      raise IO::Error.new("Buffered transport failed after H")
    end
  end

  # Exercises Crystal's normal handle_client ensure and transport close.
  private class ClosingHTTPServer < HTTP::Server
    def initialize(handler : HTTP::LogHandler, processor : HTTP::Server::RequestProcessor)
      super(handler)
      @processor = processor
    end

    # Serves the already connected transport synchronously.
    def serve_transport(io : IO) : Nil
      handle_client(io)
    end
  end

  # Yields inside the first write, while headers_written? is still false.
  private class FirstHeaderByteOutput < IO::Memory
    @started = false
    @on_first_byte : Proc(Nil) = -> { nil }

    # Installs the observation before dispatch.
    def observe(&@on_first_byte : ->) : Nil
    end

    # Records the first byte separately from the rest of the status line.
    def write(slice : Bytes) : Nil
      return super if @started || slice.empty?
      @started = true
      super(slice[0, 1])
      @on_first_byte.call
      super(slice + 1)
    end
  end

  # Fails only at the terminator, including for an empty body.
  private class TerminalChunkOutput < IO::Memory
    enum Failure : UInt8
      None
      Write
      Flush
    end

    getter? failed = false

    def initialize(@failure : Failure)
      super()
    end

    # Accepts the zero digit and fails once before its trailing CRLF.
    def write(slice : Bytes) : Nil
      if !@failed && @failure == Failure::Write && slice == "0\r\n\r\n".to_slice
        super(slice[0, 1])
        @failed = true
        raise IO::Error.new("Terminal chunk write")
      end
      super
    end

    # Fails only after the complete terminal block has been written.
    def flush : Nil
      if !@failed && @failure == Failure::Flush && to_s.ends_with?("0\r\n\r\n")
        @failed = true
        raise IO::Error.new("Terminal chunk flush")
      end
      super
    end
  end

  # Pauses exactly after the status-line CRLF and before the first field.
  private class StatusLineOutput < IO::Memory
    getter reached = Channel(Nil).new
    getter resume = Channel(Nil).new
    @paused = false

    def write(slice : Bytes) : Nil
      super
      return if @paused || !to_s.ends_with?("\r\n")
      @paused = true
      @reached.close
      @resume.receive?
    end
  end

  private class IOWithAddresses < IO
    property local_address : Socket::Address?
    property remote_address : Socket::Address?

    def initialize(@io : IO)
    end

    def read(slice : Bytes) : Int32
      @io.read(slice)
    end

    def write(slice : Bytes) : Nil
      @io.write(slice)
    end

    def close : Nil
      @io.close
    end

    def closed? : Bool
      @io.closed?
    end

    def flush : Nil
      @io.flush
    end
  end

  # Records dispatch separately from body reads so a second call is visible.
  private class RequestFramingTrace
    include HTTP::Handler

    # Lists handler entry, decoded bytes when present, and return in order.
    getter list_of_events : Array(String) = [] of String

    # Reads the body through the same interface as an application handler.
    def call(context : HTTP::Server::Context) : Nil
      @list_of_events << "enter"
      if body = context.request.body
        @list_of_events << body.gets_to_end
      end
      @list_of_events << "return"
    end
  end

  private def process_framing_example(input : IO::Memory, trace : RequestFramingTrace, deadlines : Bool) : String
    output = IO::Memory.new
    trace.list_of_events.should be_empty
    if deadlines
      reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
      Amber::Server::RequestProcessorWithDeadlines.new(trace, reaper).process(input, output)
    else
      Amber::Server::RequestLoop.new(trace).process(input, output)
    end
    output.to_s
  end

  {false, true}.each do |deadlines|
    describe deadlines ? Amber::Server::RequestProcessorWithDeadlines : Amber::Server::RequestLoop do
      describe "#process" do
        context "at the boundary: one RFC 9112 §6.1 framing field, or neither" do
          {
            {"Content-Length: 3", "abc"},
            {"Transfer-Encoding: chunked", "3\r\nabc\r\n0\r\n\r\n"},
          }.each do |field, payload|
            it "decodes exactly three bytes with #{field} alone" do
              input = IO::Memory.new("POST / HTTP/1.1\r\nHost: x\r\n#{field}\r\n\r\n#{payload}")
              trace = RequestFramingTrace.new
              wire = process_framing_example(input, trace, deadlines)

              trace.list_of_events.should eq ["enter", "abc", "return"]
              input.gets_to_end.should eq ""
              wire.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
              wire.bytesize.should eq 62_u8
            end
          end

          it "dispatches once with no body when both fields are absent" do
            input = IO::Memory.new("POST / HTTP/1.1\r\nHost: x\r\n\r\n")
            trace = RequestFramingTrace.new
            wire = process_framing_example(input, trace, deadlines)

            trace.list_of_events.should eq ["enter", "return"]
            wire.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
          end
        end

        context "just past the boundary: chunked beside a Content-Length (RFC 9112 §6.1)" do
          {
            {"decimal", "Content-Length: 3\r\nTransfer-Encoding: chunked"},
            {"invalid", "Transfer-Encoding: chunked\r\nContent-Length: x"},
          }.each do |kind, fields|
            it "returns one 400 and ends processing for chunked with a #{kind} length" do
              following = "GET /next HTTP/1.1\r\nHost: x\r\n\r\n"
              input = IO::Memory.new("POST / HTTP/1.1\r\nHost: x\r\n#{fields}\r\n\r\n#{following}")
              trace = RequestFramingTrace.new
              wire = process_framing_example(input, trace, deadlines)

              trace.list_of_events.should be_empty
              input.gets_to_end.should end_with following
              # Returning ends the connection. The writer may also announce close.
              head = "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\n"
              error = "\r\n400 Bad Request\n"
              {head + error, head + "Connection: close\r\n" + error}.should contain wire
              wire.bytesize.should be <= 109_u8
            end
          end
        end
      end
    end
  end

  # The pools built by `request_loop`, checked after each case.
  private module RequestLoopSpecPools
    class_property list_of_pools = [] of Amber::Server::RequestSlotPool
  end

  # A `RequestLoop` with request slots off, or on with a pool of two
  # poisoned slots.
  private def request_loop(slots : Bool, &handler : HTTP::Handler::HandlerProc) : Amber::Server::RequestLoop
    return Amber::Server::RequestLoop.new(nil, &handler) unless slots

    pool = Amber::Server::RequestSlotPool.new(2, 4096, poison_on_release: true)
    RequestLoopSpecPools.list_of_pools << pool
    Amber::Server::RequestLoop.new(pool, &handler)
  end

  {false, true}.each do |slots|
    describe "Amber::Server::RequestLoop with request slots #{slots ? "on" : "off"}" do
      after_each do
        RequestLoopSpecPools.list_of_pools.each(&.all_slots_free?.should(be_true))
        RequestLoopSpecPools.list_of_pools.clear
      end

      it "works" do
        processor = request_loop(slots) do |context|
          context.response.content_type = "text/plain"
          context.response.print "Hello world"
        end

        input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n")
        output = IO::Memory.new
        processor.process(input, output)
        output.rewind
        output.gets_to_end.should eq(requestize(<<-HTTP
          HTTP/1.1 200 OK
          Connection: keep-alive
          Content-Type: text/plain
          Content-Length: 11

          Hello world
          HTTP
        ))
      end

      describe "reads consecutive requests" do
        it "when body is consumed" do
          processor = request_loop(slots) do |context|
            context.response.content_type = "text/plain"
            context.response << context.request.body.should_not(be_nil).gets(chomp: true)
            context.response << "\r\n"
          end

          input = IO::Memory.new(requestize(<<-HTTP
            POST / HTTP/1.1
            Host: x
            Content-Length: 7

            hello
            POST / HTTP/1.1
            Host: x
            Content-Length: 7

            hello

            HTTP
          ))
          output = IO::Memory.new
          processor.process(input, output)
          output.rewind
          output.gets_to_end.should eq(requestize(<<-HTTP
            HTTP/1.1 200 OK
            Connection: keep-alive
            Content-Type: text/plain
            Content-Length: 7

            hello
            HTTP/1.1 200 OK
            Connection: keep-alive
            Content-Type: text/plain
            Content-Length: 7

            hello

            HTTP
          ))
        end

        it "with empty body" do
          processor = request_loop(slots) do |context|
            context.response.content_type = "text/plain"
            context.response.puts "Hello world\r"
          end

          input = IO::Memory.new(requestize(<<-HTTP
            POST / HTTP/1.1
            Host: x

            POST / HTTP/1.1
            Host: x
            Content-Length: 7

            hello
            HTTP
          ))
          output = IO::Memory.new
          processor.process(input, output)
          output.rewind
          output.gets_to_end.should eq(requestize(<<-HTTP
            HTTP/1.1 200 OK
            Connection: keep-alive
            Content-Type: text/plain
            Content-Length: 13

            Hello world
            HTTP/1.1 200 OK
            Connection: close
            Content-Type: text/plain
            Content-Length: 13

            Hello world

            HTTP
          ))
        end

        it "fail if body is not consumed" do
          processor = request_loop(slots) do |context|
            context.response.content_type = "text/plain"
            context.response.puts "Hello world\r"
          end

          input = IO::Memory.new(requestize(<<-HTTP
            POST / HTTP/1.1
            Host: x

            hello
            POST / HTTP/1.1
            Host: x
            Content-Length: 7

            hello
            HTTP
          ))
          output = IO::Memory.new
          processor.process(input, output)
          output.rewind
          output.gets_to_end.should eq(requestize(<<-HTTP
            HTTP/1.1 200 OK
            Connection: keep-alive
            Content-Type: text/plain
            Content-Length: 13

            Hello world
            HTTP/1.1 400 Bad Request
            Content-Type: text/plain
            Content-Length: 16
            Connection: close

            400 Bad Request\\n
            HTTP
          ).gsub("\\n", "\n"))
        end

        it "does not process another request after a close token" do
          requests = 0
          processor = request_loop(slots) do |context|
            requests += 1
          end
          input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\nConnection: close, keep-alive\r\n\r\nGET / HTTP/1.1\r\nHost: x\r\n\r\n")
          processor.process(input, IO::Memory.new)
          requests.should eq 1
        end

        it "closes connection when Connection: close" do
          processor = request_loop(slots) do |context|
            context.response.headers["Connection"] = "close"
          end

          input = IO::Memory.new(requestize(<<-HTTP
            POST / HTTP/1.1
            Host: x
            Content-Length: 7

            hello
            POST / HTTP/1.1
            Host: x
            Content-Length: 7

            hello
            HTTP
          ))
          output = IO::Memory.new
          processor.process(input, output)
          output.rewind
          output.gets_to_end.should eq(requestize(<<-HTTP
            HTTP/1.1 200 OK
            Connection: close
            Content-Length: 0


            HTTP
          ))
        end

        it "closes connection when request body is not entirely consumed" do
          processor = request_loop(slots) do |context|
          end

          input = IO::Memory.new(requestize(<<-HTTP
            POST / HTTP/1.1
            Host: x
            Content-Length: 4

            1
            POST / HTTP/1.1
            Host: x
            Content-Length: 7

            hello
            HTTP
          ))
          output = IO::Memory.new
          processor.process(input, output)
          output.rewind
          output.gets_to_end.should eq(requestize(<<-HTTP
            HTTP/1.1 200 OK
            Connection: close
            Content-Length: 0


            HTTP
          ))
        end

        it "continues when request body is entirely consumed" do
          processor = request_loop(slots) do |context|
            io = context.request.body.should_not(be_nil)
            io.gets_to_end
          end

          input = IO::Memory.new(requestize(<<-HTTP
            POST / HTTP/1.1
            Host: x
            Content-Length: 16387

            #{"0" * 16_384}1
            POST / HTTP/1.1
            Host: x
            Content-Length: 7

            hello

            HTTP
          ))
          output = IO::Memory.new
          processor.process(input, output)
          output.rewind
          output.gets_to_end.should eq(requestize(<<-HTTP
            HTTP/1.1 200 OK
            Connection: keep-alive
            Content-Length: 0

            HTTP/1.1 200 OK
            Connection: keep-alive
            Content-Length: 0


            HTTP
          ))
        end

        it "continues when `request.body` is replaced as long as original is consumed" do
          processor = request_loop(slots) do |context|
            context.request.body.should_not(be_nil).gets_to_end
            context.request.body = IO::Memory.new
          end

          input = IO::Memory.new(requestize(<<-HTTP
            POST / HTTP/1.1
            Host: x
            Content-Length: 16387

            #{"0" * 16_384}1
            POST / HTTP/1.1
            Host: x
            Content-Length: 7

            hello

            HTTP
          ))
          output = IO::Memory.new
          processor.process(input, output)
          output.rewind
          output.gets_to_end.should eq(requestize(<<-HTTP
            HTTP/1.1 200 OK
            Connection: keep-alive
            Content-Length: 0

            HTTP/1.1 200 OK
            Connection: keep-alive
            Content-Length: 0


            HTTP
          ))
        end

        it "closes connection when `request.body` is replaced" do
          processor = request_loop(slots) do |context|
            context.request.body = IO::Memory.new
          end

          input = IO::Memory.new(requestize(<<-HTTP
            POST / HTTP/1.1
            Host: x
            Content-Length: 16387

            #{"0" * 16_384}1
            POST / HTTP/1.1
            Host: x
            Content-Length: 7

            hello
            HTTP
          ))
          output = IO::Memory.new
          processor.process(input, output)
          output.rewind
          output.gets_to_end.should eq(requestize(<<-HTTP
            HTTP/1.1 200 OK
            Connection: close
            Content-Length: 0


            HTTP
          ))
        end

        it "continues when request has no body" do
          processor = request_loop(slots) do |context|
          end

          input = IO::Memory.new(<<-HTTP
            POST / HTTP/1.1
            Host: x

            POST / HTTP/1.1
            Host: x
            Content-Length: 7

            hello
            HTTP
          )
          output = IO::Memory.new
          processor.process(input, output)
          output.rewind
          output.gets_to_end.should eq(requestize(<<-HTTP
            HTTP/1.1 200 OK
            Connection: keep-alive
            Content-Length: 0

            HTTP/1.1 200 OK
            Connection: close
            Content-Length: 0


            HTTP
          ))
        end

        it "errors when request unexpectedly has a body" do
          processor = request_loop(slots) { }

          input = IO::Memory.new(<<-HTTP
            POST / HTTP/1.1
            Host: x

            hello
            HTTP
          )
          output = IO::Memory.new
          processor.process(input, output)
          output.rewind
          output.gets_to_end.should eq(<<-HTTP
            HTTP/1.1 200 OK\r
            Connection: keep-alive\r
            Content-Length: 0\r
            \r
            HTTP/1.1 400 Bad Request\r
            Content-Type: text/plain\r
            Content-Length: 16\r
            Connection: close\r
            \r
            400 Bad Request

            HTTP
          )
        end
      end

      it "handles IO::Error while reading" do
        processor = request_loop(slots) { }
        input = RaiseIOError.new
        output = IO::Memory.new
        processor.process(input, output)
        output.rewind.gets_to_end.should be_empty
      end

      it "handles IO::Error while writing" do
        processor = request_loop(slots) do |context|
          context.response.content_type = "text/plain"
          context.response.print "Hello world"
          context.response.flush
        end
        input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n")
        output = RaiseIOError.new(true)
        logs = Log.capture("http.server") do
          processor.process(input, output)
        end
        logs.check(:debug, "Error while writing data to the client")
        logs.entry.exception.should be_a(IO::Error)
      end

      {HTTP::Status::NO_CONTENT, HTTP::Status::NOT_MODIFIED}.each do |status|
        {true, false}.each do |flush_first|
          it "ends the connection on a partial #{status} header with flush #{flush_first}" do
            calls = 0_u8
            output = PartialHeaderOutput.new
            before_commit = ""
            processor = request_loop(slots) do |context|
              calls += 1_u8
              context.response.status = status
              context.response.print "x"
              before_commit = output.to_s
              if flush_first
                context.response.flush
              else
                context.response.close
              end
            end
            input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n")
            output.to_s.should eq ""
            logs = Log.capture("http.server") do
              processor.process(input, output)
            end
            before_commit.should eq ""
            output.to_s.should eq "H"
            calls.should eq 1_u8
            logs.check(:debug, "Error while writing data to the client")
            logs.entry.exception.should be_a(IO::Error)
          end
        end
      end

      {true, false}.each do |direct|
        {true, false}.each do |deadlines|
          it "cancels CONNECT after one header byte with direct upgrade #{direct} and deadlines #{deadlines}" do
            calls = 0_u8
            handoffs = 0_u8
            failed_closed = false
            handler = HTTP::LogHandler.new
            reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
            pool = slots ? Amber::Server::RequestSlotPool.new(1, 4096) : nil
            processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper, pool) : Amber::Server::RequestLoop.new(handler, pool)
            owner = ->(_io : IO) do
              handoffs += 1_u8
              nil
            end
            handler.next = ->(context : HTTP::Server::Context) : Nil do
              calls += 1_u8
              begin
                if direct
                  context.response.upgrade(&owner)
                else
                  context.response.upgrade_handler = owner
                  context.response.print "x"
                  context.response.flush
                end
              rescue error : HTTP::Server::ClientError
                failed_closed = context.response.closed? && context.response.upgrade_handler.nil?
                raise error
              end
            end
            input = IO::Memory.new("CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n")
            output = PartialHeaderOutput.new
            output.to_s.should eq ""
            pool.all_slots_free?.should be_true if pool
            reaper.connection_count.should eq 0
            logs = Log.capture("http.server") do
              processor.process(input, output)
            end
            output.to_s.should eq "H"
            calls.should eq 1_u8
            handoffs.should eq 0_u8
            failed_closed.should be_true
            pool.all_slots_free?.should be_true if pool
            reaper.connection_count.should eq 0
            logs.check(:debug, "Error while writing data to the client")
            logs.entry.exception.should be_a(IO::Error)
          end
        end
      end

      {true, false}.each do |deadlines|
        it "keeps a partial header terminal after the handler catches the error with deadlines #{deadlines}" do
          handler = HTTP::LogHandler.new
          reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
          pool = slots ? Amber::Server::RequestSlotPool.new(1, 4096) : nil
          processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper, pool) : Amber::Server::RequestLoop.new(handler, pool)
          output = PartialHeaderOutput.new
          input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n")
          calls = 0_u8
          header_error = ""
          cause_message = ""
          closed_at_failure = false
          reset_error = ""
          output_reset_error = ""
          write_error = ""
          handler.next = ->(context : HTTP::Server::Context) : Nil do
            calls += 1_u8
            response = context.response
            if response.is_a?(Amber::Server::SlotResponse)
              slot = response.slot_output
              response.print "first"
              begin
                response.flush
              rescue error : HTTP::Server::ClientError
                header_error = error.message || ""
                if cause = error.cause
                  cause_message = cause.message || ""
                end
                closed_at_failure = response.closed? && slot.closed?
                begin
                  response.reset
                rescue reset : IO::Error
                  reset_error = reset.message || ""
                end
                begin
                  slot.reset
                rescue reset : IO::Error
                  output_reset_error = reset.message || ""
                end
                begin
                  response.print "another"
                  response.flush
                rescue write : IO::Error
                  write_error = write.message || ""
                end
              end
            end
          end
          output.to_s.should eq ""
          pool.all_slots_free?.should be_true if pool
          processor.process(input, output)
          header_error.should eq "Error while writing data to the client"
          cause_message.should eq "Partial response header"
          closed_at_failure.should be_true
          reset_error.should eq "Closed stream: this response's request has finished"
          output_reset_error.should eq "Closed stream"
          write_error.should eq "Closed stream"
          calls.should eq 1_u8
          output.to_s.should eq "H"
          reaper.connection_count.should eq 0
          pool.all_slots_free?.should be_true if pool
        end

        { {"400 Bad Request", "GET / HTTP/1.1\r\n\r\n"},
         {"414 URI Too Long", "GET /#{"a" * 8178} HTTP/1.1\r\nHost: x\r\n\r\n"},
         {"431 Request Header Fields Too Large", "GET / HTTP/1.1\r\nHost: x\r\nX: #{"a" * 16371}\r\n\r\n"},
         {"501 Not Implemented", "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\nTransfer-Encoding: gzip, chunked\r\n\r\n"} }.each do |status, first|
          it "handles one accepted byte of a generated #{status} with deadlines #{deadlines}" do
            calls = 0_u8
            handler = HTTP::LogHandler.new
            handler.next = ->(_context : HTTP::Server::Context) : Nil { calls += 1_u8 }
            reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
            pool = slots ? Amber::Server::RequestSlotPool.new(1, 4096) : nil
            processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper, pool) : Amber::Server::RequestLoop.new(handler, pool)
            raw = first + "GET /next HTTP/1.1\r\nHost: x\r\n\r\n"
            control = IO::Memory.new
            processor.process(IO::Memory.new(raw), control)
            control.to_s.should start_with "HTTP/1.1 #{status}\r\n"
            control.to_s.should contain "\r\nConnection: close\r\n"
            control.to_s.should end_with "\r\n\r\n#{status}\n"
            calls.should eq 0_u8
            reaper.connection_count.should eq 0
            output = PartialHeaderOutput.new
            output.to_s.should eq ""
            pool.all_slots_free?.should be_true if pool
            logs = Log.capture("http.server") do
              processor.process(IO::Memory.new(raw), output)
            end
            calls.should eq 0_u8
            output.to_s.should eq "H"
            logs.check(:debug, "Error while writing data to the client")
            logs.entry.exception.should be_a(IO::Error)
            reaper.connection_count.should eq 0
            pool.all_slots_free?.should be_true if pool
          end
        end
      end

      {true, false}.each do |deadlines|
        {true, false}.each do |fail_flush|
          {true, false}.each do |caught|
            it "retires after payload IO failure with flush #{fail_flush}, caught #{caught}, deadlines #{deadlines}" do
              handler = HTTP::LogHandler.new
              reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
              pool = slots ? Amber::Server::RequestSlotPool.new(1, 4096) : nil
              processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper, pool) : Amber::Server::RequestLoop.new(handler, pool)
              output = PartialPayloadOutput.new(fail_flush)
              input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n")
              calls = 0_u8
              retired = false
              error_message = ""
              cause_message = ""
              reset_error = ""
              handler.next = ->(context : HTTP::Server::Context) : Nil do
                calls += 1_u8
                response = context.response
                if response.is_a?(Amber::Server::SlotResponse)
                  response.content_length = 2
                  response.print "xy"
                  begin
                    response.flush
                  rescue error : HTTP::Server::ClientError
                    retired = response.retired? && response.slot_output.retired?
                    error_message = error.message || ""
                    if cause = error.cause
                      cause_message = cause.message || ""
                    end
                    raise error unless caught
                    begin
                      response.reset
                    rescue reset : IO::Error
                      reset_error = reset.message || ""
                    end
                  end
                end
              end
              pool.all_slots_free?.should be_true if pool
              output.to_s.should eq ""
              processor.process(input, output)
              calls.should eq 1_u8
              body = fail_flush ? "xy" : "x"
              output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 2\r\n\r\n#{body}"
              error_message.should eq(fail_flush ? "Error while flushing data to the client" : "Error while writing data to the client")
              cause_message.should eq(fail_flush ? "Payload flush" : "Partial body")
              retired.should be_true
              reset_error.should eq "Closed stream: this response's request has finished" if caught
              reaper.connection_count.should eq 0
              pool.all_slots_free?.should be_true if pool
            end
          end
        end
      end

      {true, false}.each do |deadlines|
        {true, false}.each do |caught|
          it "leaves pending bytes unflushed after a partial flush with deadlines #{deadlines} and caught #{caught}" do
            pool = slots ? Amber::Server::RequestSlotPool.new(1, 4096) : nil
            handler = HTTP::LogHandler.new
            reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
            processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper, pool) : Amber::Server::RequestLoop.new(handler, pool)
            calls = 0_u8
            observed = ""
            handler.next = ->(context : HTTP::Server::Context) : Nil do
              calls += 1_u8
              context.response.content_length = 2
              context.response.print "xy"
              begin
                context.response.flush
              rescue error : HTTP::Server::ClientError
                if cause = error.cause
                  observed = cause.message || ""
                end
                raise error unless caught
              end
            end
            input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n")
            output = RetainingFlushOutput.new
            output.flushes.should eq 0_u8
            output.accepted.should eq ""
            processor.process(input, output)
            output.flushes.should eq 1_u8
            output.accepted.should eq "H"
            output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 2\r\n\r\nxy"
            calls.should eq 1_u8
            observed.should eq "Partial transport flush"
            reaper.connection_count.should eq 0
            pool.all_slots_free?.should be_true if pool
          end
        end
      end

      {true, false}.each do |deadlines|
        {true, false}.each do |caught|
          it "keeps the accepted prefix through server close with deadlines #{deadlines} and rescue #{caught}" do
            listener = TCPServer.new("127.0.0.1", 0)
            transport = FirstWriteFailsSocket.new("127.0.0.1", listener.local_address.port)
            peer = listener.accept? || raise "Expected a loopback connection"
            peer.read_timeout = 3.seconds
            handler = HTTP::LogHandler.new
            reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
            pool = slots ? Amber::Server::RequestSlotPool.new(1, 4096) : nil
            processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper, pool) : Amber::Server::RequestLoop.new(handler, pool)
            server = ClosingHTTPServer.new(handler, processor)
            calls = 0_u8
            failure = ""
            handler.next = ->(context : HTTP::Server::Context) : Nil do
              calls += 1_u8
              context.response.print "body"
              begin
                context.response.flush
              rescue error : HTTP::Server::ClientError
                if cause = error.cause
                  failure = cause.message || ""
                end
                raise error unless caught
              end
            end
            begin
              transport.failed?.should be_false
              transport.attempts.should eq 0_u8
              reaper.connection_count.should eq 0
              peer << "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
              peer.flush
              server.serve_transport(transport)
              calls.should eq 1_u8
              failure.should eq "Buffered transport failed after H"
              transport.failed?.should be_true
              transport.closed?.should be_true
              peer.gets_to_end.should eq "H"
              transport.attempts.should eq 1_u8
              reaper.connection_count.should eq 0
              pool.all_slots_free?.should be_true if pool
            ensure
              peer.close
              transport.close unless transport.closed?
              listener.close
            end
          end
        end
      end

      {true, false}.each do |direct|
        it "locks the 101 owner at the first status byte with direct upgrade #{direct}" do
          first = "GET / HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n"
          input = IO::Memory.new(first + "next")
          output = FirstHeaderByteOutput.new
          handoffs = 0_u8
          replacements = 0_u8
          prefix = ""
          received = ""
          reset_error = ""
          direct_error = ""
          setter_error = ""
          owner = ->(io : IO) do
            handoffs += 1_u8
            received = io.gets_to_end
            nil
          end
          replacement = ->(_io : IO) do
            replacements += 1_u8
            nil
          end
          processor = request_loop(slots) do |context|
            response = context.response
            response.status = :switching_protocols
            response.headers["Connection"] = "Upgrade"
            response.headers["Upgrade"] = "sample"
            output.observe do
              prefix = output.to_s
              begin
                response.reset
              rescue error : IO::Error
                reset_error = error.message || ""
              end
              begin
                response.upgrade(&replacement)
              rescue error : IO::Error
                direct_error = error.message || ""
              end
              begin
                response.upgrade_handler = replacement
              rescue error : IO::Error
                setter_error = error.message || ""
              end
            end
            if direct
              response.upgrade(&owner)
            else
              response.upgrade_handler = owner
              response.print "x"
              response.flush
            end
          end
          output.to_s.should eq ""
          processor.process(input, output)
          prefix.should eq "H"
          reset_error.should eq "Headers already sent"
          direct_error.should eq "Headers already sent"
          setter_error.should eq "Headers already sent"
          handoffs.should eq 1_u8
          replacements.should eq 0_u8
          received.should eq "next"
          output.to_s.should eq "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n"
        end
      end

      {true, false}.each do |direct|
        it "rejects changing the 101 owner from a second fiber during the write with direct upgrade #{direct}" do
          input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\nnext")
          output = FirstHeaderByteOutput.new
          started = Channel(HTTP::Server::Response).new(1)
          resume = Channel(Nil).new
          done = Channel(Nil).new
          handoffs = 0_u8
          replacements = 0_u8
          received = ""
          owner = ->(io : IO) do
            handoffs += 1_u8
            received = io.gets_to_end
            nil
          end
          replacement = ->(_io : IO) do
            replacements += 1_u8
            nil
          end
          processor = request_loop(slots) do |context|
            response = context.response
            response.status = :switching_protocols
            response.headers["Connection"] = "Upgrade"
            response.headers["Upgrade"] = "sample"
            output.observe do
              started.send(response)
              resume.receive?
            end
            if direct
              response.upgrade(&owner)
            else
              response.upgrade_handler = owner
              response.print "x"
              response.flush
            end
          end
          output.to_s.should eq ""
          spawn(name: "HTTP/1 101 header writer") do
            processor.process(input, output)
          ensure
            done.close
          end
          begin
            select
            when response = started.receive
              output.to_s.should eq "H"
              handoffs.should eq 0_u8
              status_change = expect_raises(IO::Error, "Headers already sent") { response.status = :forbidden }
              status_change.message.should eq "Headers already sent"
              removal = expect_raises(IO::Error, "Headers already sent") { response.upgrade_handler = nil }
              removal.message.should eq "Headers already sent"
              change = expect_raises(IO::Error, "Headers already sent") { response.upgrade_handler = replacement }
              change.message.should eq "Headers already sent"
            when timeout(3.seconds)
              fail "The 101 writer never accepted its first byte"
            end
          ensure
            resume.close
            select
            when done.receive?
            when timeout(3.seconds)
              fail "The 101 writer never released the response"
            end
          end
          replacements.should eq 0_u8
          handoffs.should eq 1_u8
          received.should eq "next"
          output.to_s.should eq "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n"
        end
      end

      {true, false}.each do |deadlines|
        it "delivers one complete response through normal server close with deadlines #{deadlines}" do
          listener = TCPServer.new("127.0.0.1", 0)
          transport = TCPSocket.new("127.0.0.1", listener.local_address.port)
          peer = listener.accept? || raise "Expected a loopback connection"
          peer.read_timeout = 3.seconds
          handler = HTTP::LogHandler.new
          reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
          pool = slots ? Amber::Server::RequestSlotPool.new(1, 4096) : nil
          processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper, pool) : Amber::Server::RequestLoop.new(handler, pool)
          server = ClosingHTTPServer.new(handler, processor)
          calls = 0_u8
          handler.next = ->(context : HTTP::Server::Context) : Nil do
            calls += 1_u8
            context.response.print "body"
            context.response.flush
          end
          begin
            transport.closed?.should be_false
            reaper.connection_count.should eq 0
            peer << "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
            peer.flush
            server.serve_transport(transport)
            transport.closed?.should be_true
            calls.should eq 1_u8
            peer.gets_to_end.should eq "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n4\r\nbody\r\n0\r\n\r\n"
            reaper.connection_count.should eq 0
            pool.all_slots_free?.should be_true if pool
          ensure
            peer.close
            transport.close unless transport.closed?
            listener.close
          end
        end
      end

      {true, false}.each do |direct|
        {true, false}.each do |connect|
          it "freezes the status line before its first byte on CONNECT #{connect} and direct upgrade #{direct}" do
            first = if connect
                      "CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\n"
                    else
                      "GET / HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n"
                    end
            input = IO::Memory.new(first + "next")
            output = FirstHeaderByteOutput.new
            calls = 0_u8
            handoffs = 0_u8
            prefix = ""
            received = ""
            status_error = ""
            code_error = ""
            reason_error = ""
            version_error = ""
            owner = ->(io : IO) do
              handoffs += 1_u8
              received = io.gets_to_end
              nil
            end
            processor = request_loop(slots) do |context|
              calls += 1_u8
              response = context.response
              if connect
                response.status = :ok
              else
                response.status = :switching_protocols
                response.headers["Connection"] = "Upgrade"
                response.headers["Upgrade"] = "sample"
              end
              output.observe do
                prefix = output.to_s
                begin
                  response.status = :forbidden
                rescue error : IO::Error
                  status_error = error.message || ""
                end
                begin
                  response.status_code = 403
                rescue error : IO::Error
                  code_error = error.message || ""
                end
                begin
                  response.status_message = "Changed"
                rescue error : IO::Error
                  reason_error = error.message || ""
                end
                begin
                  response.version = "HTTP/1.0"
                rescue error : IO::Error
                  version_error = error.message || ""
                end
              end
              if direct
                response.upgrade(&owner)
              else
                response.upgrade_handler = owner
                response.print "x"
                response.flush
              end
            end
            output.to_s.should eq ""
            processor.process(input, output)
            prefix.should eq "H"
            status_error.should eq "Headers already sent"
            code_error.should eq "Headers already sent"
            reason_error.should eq "Headers already sent"
            version_error.should eq "Headers already sent"
            calls.should eq 1_u8
            handoffs.should eq 1_u8
            received.should eq "next"
            output.to_s.should eq(connect ? "HTTP/1.1 200 OK\r\n\r\n" : "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: sample\r\n\r\n")
          end
        end
      end

      {true, false}.each do |direct|
        {true, false}.each do |deadlines|
          it "holds CONNECT status across a suspended line with direct upgrade #{direct} and deadlines #{deadlines}" do
            input = IO::Memory.new("CONNECT x:443 HTTP/1.1\r\nHost: x:443\r\n\r\nnext")
            output = StatusLineOutput.new
            handler = HTTP::LogHandler.new
            pool = slots ? Amber::Server::RequestSlotPool.new(1, 4096) : nil
            reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
            processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper, pool) : Amber::Server::RequestLoop.new(handler, pool)
            done = Channel(Nil).new
            ready = Channel(HTTP::Server::Response).new(1)
            handoffs = 0_u8
            received = ""
            was_handed_off = false
            owner = ->(io : IO) do
              handoffs += 1_u8
              if io.is_a?(Amber::Server::ConnectionWithDeadlines)
                was_handed_off = io.deadline.state == Amber::Server::ConnectionDeadline::State::HandedOff
              end
              received = io.gets_to_end
              nil
            end
            handler.next = ->(context : HTTP::Server::Context) : Nil do
              response = context.response
              response.status = :ok
              ready.send(response)
              if direct
                response.upgrade(&owner)
              else
                response.upgrade_handler = owner
                response.print "x"
                response.flush
              end
            end
            output.to_s.should eq ""
            spawn(name: "CONNECT header commitment") do
              processor.process(input, output)
            ensure
              done.close
            end
            begin
              select
              when output.reached.receive?
                response = ready.receive
                output.to_s.should eq "HTTP/1.1 200 OK\r\n"
                handoffs.should eq 0_u8
                error = expect_raises(IO::Error, "Headers already sent") { response.status = :forbidden }
                error.message.should eq "Headers already sent"
                response.status.should eq HTTP::Status::OK
              when timeout(3.seconds)
                fail "The CONNECT writer never finished its status line"
              end
            ensure
              output.resume.close
              select
              when done.receive?
              when timeout(3.seconds)
                fail "The CONNECT writer never returned"
              end
            end
            handoffs.should eq 1_u8
            was_handed_off.should eq deadlines
            received.should eq "next"
            output.to_s.should eq "HTTP/1.1 200 OK\r\n\r\n"
            pool.all_slots_free?.should be_true if pool
            reaper.connection_count.should eq 0
          end
        end
      end

      {
        {true, "chunked"},
        {true, "Chunked"},
        {false, "chunked"},
      }.each do |empty_body, coding|
        {TerminalChunkOutput::Failure::None, TerminalChunkOutput::Failure::Write, TerminalChunkOutput::Failure::Flush}.each do |failure|
          {true, false}.each do |deadlines|
            it "finishes a #{coding} response with empty body #{empty_body}, terminal failure #{failure} and deadlines #{deadlines}" do
              input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n")
              output = TerminalChunkOutput.new(failure)
              handler = HTTP::LogHandler.new
              pool = slots ? Amber::Server::RequestSlotPool.new(1, 4096) : nil
              reaper = Amber::Server::ConnectionReaper.new(Amber::Server::ConnectionTimeouts.new(keep_alive: 1.hour))
              processor = deadlines ? Amber::Server::RequestProcessorWithDeadlines.new(handler, reaper, pool) : Amber::Server::RequestLoop.new(handler, pool)
              calls = 0_u8
              before_close = ""
              after_close = ""
              cause_message = ""
              error_message = ""
              retired = false
              handler.next = ->(context : HTTP::Server::Context) : Nil do
                calls += 1_u8
                response = context.response
                if calls == 1_u8 && response.is_a?(Amber::Server::SlotResponse)
                  if empty_body
                    response.headers["Transfer-Encoding"] = coding
                  else
                    response.print "xy"
                    response.flush
                  end
                  before_close = output.to_s
                  begin
                    response.close
                  rescue error : HTTP::Server::ClientError
                    error_message = error.message || ""
                    if cause = error.cause
                      cause_message = cause.message || ""
                    end
                    retired = response.retired? && response.slot_output.retired?
                  end
                  after_close = output.to_s
                end
              end
              pool.all_slots_free?.should be_true if pool
              output.failed?.should be_false
              processor.process(input, output)
              prefix = "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nTransfer-Encoding: #{coding}\r\n\r\n"
              prefix += "2\r\nxy\r\n" unless empty_body
              before_close.should eq(empty_body ? "" : prefix)
              if failure == TerminalChunkOutput::Failure::None
                output.failed?.should be_false
                after_close.should eq prefix + "0\r\n\r\n"
                output.to_s.should eq after_close + "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
                output.size.should be <= (empty_body ? 138_u8 : 145_u8)
                calls.should eq 2_u8
              else
                failed_write = failure == TerminalChunkOutput::Failure::Write
                output.failed?.should be_true
                after_close.should eq prefix + (failed_write ? "0" : "0\r\n\r\n")
                output.to_s.should eq after_close
                error_message.should eq "Error while writing data to the client"
                cause_message.should eq(failed_write ? "Terminal chunk write" : "Terminal chunk flush")
                retired.should be_true
                calls.should eq 1_u8
              end
              pool.all_slots_free?.should be_true if pool
              reaper.connection_count.should eq 0
            end
          end
        end
      end

      {false, true}.each do |closed|
        it "refuses an upgrade after ordinary headers with output closed #{closed}" do
          input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n")
          output = IO::Memory.new
          calls = 0_u8
          handoffs = 0_u8
          message = ""
          before_upgrade = ""
          processor = request_loop(slots) do |context|
            calls += 1_u8
            if calls == 1_u8
              response = context.response
              response.upgrade_handler.should be_nil
              response.print "xy"
              response.flush
              response.close if closed
              before_upgrade = output.to_s
              begin
                response.upgrade { |_io| handoffs += 1_u8 }
              rescue error : IO::Error
                message = error.message || ""
              end
              response.upgrade_handler.should be_nil
              output.to_s.should eq before_upgrade
            end
          end
          output.size.should eq 0_u8
          processor.process(input, output)
          prefix = "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nxy\r\n"
          before_upgrade.should eq(closed ? prefix + "0\r\n\r\n" : prefix)
          message.should eq "Headers already sent"
          calls.should eq 2_u8
          handoffs.should eq 0_u8
          output.to_s.should eq prefix + "0\r\n\r\nHTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        end
      end

      it "preserves the first ordinary upgrade owner and writes one status" do
        input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\nnext")
        output = IO::Memory.new
        first_calls = 0_u8
        second_calls = 0_u8
        received = ""
        message = ""
        processor = request_loop(slots) do |context|
          response = context.response
          response.upgrade_handler.should be_nil
          response.upgrade do |io|
            first_calls += 1_u8
            received = io.gets_to_end
          end
          first_owner = response.upgrade_handler
          first_owner.should_not be_nil
          first_calls.should eq 0_u8
          begin
            response.upgrade { |_io| second_calls += 1_u8 }
          rescue error : IO::Error
            message = error.message || ""
          end
          response.upgrade_handler.should eq first_owner
        end
        processor.process(input, output)
        message.should eq "Headers already sent"
        first_calls.should eq 1_u8
        second_calls.should eq 0_u8
        received.should eq "next"
        output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\n\r\n"
      end

      {"HEAD", "304", "fixed"}.each do |kind|
        it "keeps #{kind} framing when the headers contain chunked at close" do
          method = kind == "HEAD" ? "HEAD" : "GET"
          input = IO::Memory.new("#{method} / HTTP/1.1\r\nHost: x\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n")
          output = IO::Memory.new
          calls = 0_u8
          after_close = ""
          processor = request_loop(slots) do |context|
            calls += 1_u8
            if calls == 1_u8
              response = context.response
              if kind == "fixed"
                response.content_length = 2_u8
                response.print "xy"
                response.flush
              elsif kind == "304"
                response.status = :not_modified
              end
              response.headers["Transfer-Encoding"] = "chunked"
              response.close
              after_close = output.to_s
            end
          end
          output.size.should eq 0_u8
          processor.process(input, output)
          status = kind == "304" ? "304 Not Modified" : "200 OK"
          framing = kind == "fixed" ? "Content-Length: 2\r\n\r\nxy" : "Transfer-Encoding: chunked\r\n\r\n"
          after_close.should eq "HTTP/1.1 #{status}\r\nConnection: keep-alive\r\n#{framing}"
          calls.should eq 2_u8
          output.to_s.should eq after_close + "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
        end
      end

      it "rechecks an ordinary upgrade when another writer commits under the call lock" do
        input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\nGET /next HTTP/1.1\r\nHost: x\r\n\r\n")
        output = IO::Memory.new
        calls = 0_u8
        handoffs = 0_u8
        message = ""
        processor = request_loop(slots) do |context|
          calls += 1_u8
          response = context.response
          if calls == 1_u8 && response.is_a?(Amber::Server::SlotResponse)
            holding = Channel(Nil).new
            commit = Channel(Nil).new(1)
            finished = Channel(Nil).new(1)
            response.content_length = 2_u8
            response.print "xy"
            spawn(name: "ordinary response writer") do
              response.slot_output.synchronize_calls do
                holding.send(nil)
                commit.receive
                response.flush
              end
            ensure
              finished.close
            end
            holding.receive
            # A buffered signal lets upgrade enter the lock while the
            # writer is waiting to flush the pending two bytes.
            commit.send(nil)
            begin
              response.upgrade { |_io| handoffs += 1_u8 }
            rescue error : IO::Error
              message = error.message || ""
            end
            select
            when finished.receive?
            when timeout(3.seconds)
              fail "The ordinary response writer never returned"
            end
            response.headers_written?.should be_true
            response.upgrade_handler.should be_nil
          end
        end
        output.size.should eq 0_u8
        processor.process(input, output)
        message.should eq "Headers already sent"
        calls.should eq 2_u8
        handoffs.should eq 0_u8
        output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 2\r\n\r\nxyHTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      end

      it "handles IO::Error while flushing" do
        processor = request_loop(slots) do |context|
          context.response.flush
        end
        input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n")
        output = RaiseIOError.new(false)
        logs = Log.capture("http.server") do
          processor.process(input, output)
        end
        logs.check(:debug, "Error while flushing data to the client")
        logs.entry.exception.should be_a(IO::Error)
      end

      it "catches raised error on handler and retains context from handler" do
        exception = Exception.new "OH NO"
        processor = request_loop(slots) { Log.context.set foo: "bar"; raise exception }
        input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n")
        output = IO::Memory.new
        logs = Log.capture("http.server") do
          processor.process(input, output)
        end

        client_response = HTTP::Client::Response.from_io(output.rewind)
        client_response.status_code.should eq(500)
        client_response.headers["Connection"].should eq "close"
        client_response.status_message.should eq("Internal Server Error")
        client_response.headers["content-type"].should eq("text/plain")
        client_response.headers.has_key?("content-length").should be_true
        client_response.body.should eq("500 Internal Server Error\n")

        logs.check(:error, "Unhandled exception on HTTP::Handler")
        logs.entry.exception.should eq(exception)
        logs.entry.context[:foo].should eq "bar"
      end

      it "logs a line break in the message of a handler's exception as an escape" do
        processor = request_loop(slots) { raise "OH\nNO" }
        logs = Log.capture("http.server") do
          processor.process(IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n"), IO::Memory.new)
        end

        logs.check(:error, "Unhandled exception on HTTP::Handler")
        logs.entry.exception.try(&.message).should eq "OH\\nNO"
      end

      it "doesn't respond with error when headers were already sent" do
        processor = request_loop(slots) do |context|
          context.response.content_type = "text/plain"
          context.response.print "Hello world"
          context.response.flush
          raise "OH NO"
        end
        input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n")
        output = IO::Memory.new
        processor.process(input, output)

        client_response = HTTP::Client::Response.from_io(output.rewind)
        client_response.status_code.should eq(200)
        client_response.body.should eq("Hello world")
      end

      it "flushes output buffer when an error happens and some content was already sent" do
        processor = request_loop(slots) do |context|
          context.response.content_type = "text/plain"
          context.response.print "Hello "
          context.response.flush
          context.response.print "world"
          raise "OH NO"
        end
        input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n")
        output = IO::Memory.new
        processor.process(input, output)

        client_response = HTTP::Client::Response.from_io(output.rewind)
        client_response.status_code.should eq(200)
        client_response.body.should eq("Hello world")
      end

      it "does not bleed Log::Context between requests" do
        processor = request_loop(slots) do |context|
          Log.info { "before" }
          Log.context.set foo: "bar"
          Log.info { "after" }

          context.response.content_type = "text/plain"
          context.response.print "Hello world"
        end

        logs = Log.capture do
          processor.process(
            IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\nGET / HTTP/1.1\r\nHost: x\r\n\r\n"),
            IO::Memory.new,
          )
        end

        logs.check :info, "before"
        logs.entry.context.should be_empty
        logs.check :info, "after"
        logs.entry.context[:foo].should eq "bar"

        logs.check :info, "before"
        logs.entry.context.should be_empty
        logs.check :info, "after"
        logs.entry.context[:foo].should eq "bar"
      end

      it "sets local_address and remote_address" do
        copied_endpoints = false
        processor = request_loop(slots) do |context|
          copied_endpoints = context.request.local_address == context.local_address &&
                             context.request.remote_address == context.remote_address
          context.response.print context.local_address
          context.response.print "\r\n"
          context.response.print context.remote_address
        end

        output = IO::Memory.new
        io = IOWithAddresses.new(
          IO::Stapled.new(
            IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n"),
            output,
          )
        )
        io.local_address = Socket::IPAddress.new("0.0.0.0", 12345)
        io.remote_address = Socket::IPAddress.new("1.2.3.4", 5678)
        processor.process(io)
        copied_endpoints.should be_true
        output.rewind
        output.gets_to_end.should eq(requestize(<<-HTTP
          HTTP/1.1 200 OK
          Connection: keep-alive
          Content-Length: 27

          0.0.0.0:12345
          1.2.3.4:5678
          HTTP
        ))
      end

      it "uses upgrade handler" do
        upgrade_handler = Proc(IO, Nil).new do |io|
          message = io.gets.try(&.upcase) || "(nil)"
          io.puts message
        end

        processor = request_loop(slots) do |context|
          context.response.upgrade_handler = upgrade_handler
        end

        input = IO::Memory.new("GET / HTTP/1.1\r\nHost: x\r\n\r\nfoobar")
        output = IO::Memory.new
        processor.process(input, output)
        output.to_s.should eq <<-HTTP
          HTTP/1.1 200 OK\r
          Connection: keep-alive\r
          Content-Length: 0\r
          \r
          FOOBAR

          HTTP
      end

      describe "upgrade" do
        it "consumes request body before upgrade" do
          upgrade_handler = Proc(IO, Nil).new do |io|
            message = io.gets.try(&.upcase) || "(nil)"
            io << message
          end

          processor = request_loop(slots) do |context|
            context.response.upgrade_handler = upgrade_handler
          end

          String.build do |io|
            stapled = IO::Stapled.new(IO::Memory.new(<<-HTTP), io)
              GET / HTTP/1.1\r
              Host: x\r
              Content-Length: 13\r
              \r
              message body
              upgraded content
              HTTP
            processor.process(stapled, stapled)
          end.should eq <<-HTTP
            HTTP/1.1 200 OK\r
            Connection: keep-alive\r
            Content-Length: 0\r
            \r
            UPGRADED CONTENT
            HTTP
        end

        it "consumes chunked request body before upgrade" do
          upgrade_handler = Proc(IO, Nil).new do |io|
            message = io.gets.try(&.upcase) || "(nil)"
            io << message
          end

          processor = request_loop(slots) do |context|
            context.response.upgrade_handler = upgrade_handler
          end
          String.build do |io|
            stapled = IO::Stapled.new(IO::Memory.new(<<-HTTP), io)
              GET / HTTP/1.1\r
              Host: x\r
              Transfer-Encoding: chunked\r
              \r
              c\r\nmessage body\r
              0\r\n\r
              upgraded content
              HTTP
            processor.process(stapled, stapled)
          end.should eq <<-HTTP
            HTTP/1.1 200 OK\r
            Connection: keep-alive\r
            Content-Length: 0\r
            \r
            UPGRADED CONTENT
            HTTP
        end
      end
    end
  end

  # Splits the visible buffer after GET and its space.
  private class MethodPrefixIO < IOWithAddresses
    # Records the cursor before each post-prefix peek, its result and the cursor afterward.
    getter list_of_peeks = [] of {UInt16, Bytes?, UInt16}

    # Shares the same cursor for peeks and reads.
    def initialize(@input : IO::Memory, @keeps_peeking : Bool = false)
      super(@input)
    end

    # Exposes the remaining prefix, then the next buffer or nil.
    def peek : Bytes?
      position = @input.pos.to_u16
      if position >= 4_u8
        bytes = @keeps_peeking ? @input.peek : nil
        @list_of_peeks << {position, bytes, @input.pos.to_u16}
        return bytes
      end
      available = @input.peek
      remaining = 4_u8 - position.to_u8
      available.size > remaining ? available[0_u8, remaining] : available
    end
  end

  describe MethodPrefixIO do
    describe "#peek" do
      it "switches to the remaining bytes when the connection still supports peek" do
        input = IO::Memory.new("GET /")
        reader = MethodPrefixIO.new(input, keeps_peeking: true)
        reader.peek.should eq "GET ".to_slice
        reader.skip(4_u8)
        reader.peek.should eq "/".to_slice
        input.pos.should eq 4_u8
        reader.read_byte.should eq 47_u8
        reader.peek.should eq "".to_slice
      end

      it "leaves a short input untouched" do
        MethodPrefixIO.new(IO::Memory.new("G")).peek.should eq "G".to_slice
      end

      context "at the boundary: the last visible byte" do
        it "shows the space before the request target" do
          input = IO::Memory.new("GET /")
          reader = MethodPrefixIO.new(input)
          reader.peek.should eq "GET ".to_slice
          reader.skip(3_u8)
          reader.peek.should eq " ".to_slice
          input.pos.should eq 3_u8
          reader.read_byte.should eq 32_u8
          input.pos.should eq 4_u8
          reader.peek.should be_nil
          reader.read_byte.should eq 47_u8
          input.pos.should eq 5_u8
        end
      end

      context "just past the boundary: the prefix is exhausted" do
        it "keeps an empty input distinct from a reader without peek" do
          MethodPrefixIO.new(IO::Memory.new).peek.should eq "".to_slice
          reader = MethodPrefixIO.new(IO::Memory.new("GET "))
          reader.skip(4_u8)
          reader.peek.should be_nil
          reader.read_byte.should be_nil
        end
      end
    end
  end

  # Replays the same bytes the connection has already yielded. The
  # IOWithAddresses fixture delegates reads without exposing a peek buffer.
  private def build_request_line_reader(path : Symbol, before_lf : String, input : IO::Memory) : IO
    input.pos.should eq 0_u8
    return input if path == :direct
    return MethodPrefixIO.new(input) if path == :peek_then_read
    return MethodPrefixIO.new(input, keeps_peeking: true) if path == :two_buffers

    split = path == :before_lf ? before_lf.bytesize.to_u16 : 4_u16
    prefix = input.to_s.to_slice[0_u8, split]
    input.skip(split)
    input.pos.should eq split
    connection = path == :replay_over_non_peekable_io ? IOWithAddresses.new(input) : input
    Amber::HTTP2::ReplayedIO.new(prefix, connection)
  end

  describe Amber::Server::RequestLoop do
    describe "#process" do
      it "ends quietly on an empty connection without peek" do
        input = IO::Memory.new
        output = IO::Memory.new
        list_of_targets = [] of String
        processor = Amber::Server::RequestLoop.new do |context|
          list_of_targets << context.request.resource
        end
        processor.process(IOWithAddresses.new(input), output)
        list_of_targets.should be_empty
        input.pos.should eq 0_u8
        output.size.should eq 0_u8
      end

      context "at the boundary: the first byte beyond the configured line limit" do
        # Each reader reaches the byte count: the peekable ones show only GET and its space.
        {:non_peekable, :peek_then_read, :two_buffers}.each do |path|
          it "refuses a multibyte target before reading its continuation byte with #{path} input" do
            # Fifteen ASCII bytes put the first byte of é in the LF slot.
            input = IO::Memory.new("GET /0123456789é HTTP/1.1\r\nHost: x\r\n\r\n")
            output = IO::Memory.new
            list_of_targets = [] of String
            processor = Amber::Server::RequestLoop.new do |context|
              list_of_targets << context.request.resource
            end
            processor.max_request_line_size = 15_u8.to_i32

            input.pos.should eq 0_u8
            reader = path == :non_peekable ? IOWithAddresses.new(input) : build_request_line_reader(path, "", input)
            processor.process(reader, output)
            input.pos.should eq 16_u8
            input.read_byte.should eq 0xa9_u8
            input.pos.should eq 17_u8
            list_of_targets.should be_empty
            head = "HTTP/1.1 414 URI Too Long\r\nContent-Type: text/plain\r\nContent-Length: 17\r\n"
            body = "\r\n414 URI Too Long\n"
            {head + body, head + "Connection: close\r\n" + body}.should contain output.to_s
            output.size.should be <= 111_u8
          end
        end
      end

      # RFC 9112 §3 leaves the numeric limit to the recipient. Crystal
      # counts CR against the limit, with the next byte reserved for LF.
      {
        {"CRLF", "\r", 8191_u16, 14_u16},
        {"LF", "", 8192_u16, 15_u16},
      }.each do |ending, cr, largest, small_limit_edge|
        {:direct, :through_get_space, :before_lf, :replay_over_non_peekable_io, :peek_then_read, :two_buffers}.each do |path|
          context "with #{ending} and #{path} input" do
            {
              {8192_u16, "/", 14_u16},
              {8192_u16, "/" + "x" * (largest - 14_u16), largest},
              {15_u16, "/" + "x" * (small_limit_edge - 14_u16), small_limit_edge},
            }.each do |limit, target, length|
              it "dispatches once for #{length} bytes at limit #{limit}" do
                line = "GET #{target} HTTP/1.1"
                line.bytesize.should eq length
                wire = "#{line}#{cr}\nHost: x\r\n\r\n"
                input = IO::Memory.new(wire)
                output = IO::Memory.new
                list_of_targets = [] of String
                processor = Amber::Server::RequestLoop.new do |context|
                  input.pos.should eq wire.bytesize
                  list_of_targets << context.request.resource
                end
                if limit == 8192_u16
                  processor.max_request_line_size.should eq 8192_u16
                else
                  processor.max_request_line_size = limit.to_i32
                end
                reader = build_request_line_reader(path, line + cr, input)
                list_of_targets.should be_empty
                reader.list_of_peeks.should be_empty if reader.is_a?(MethodPrefixIO)
                processor.process(reader, output)

                if reader.is_a?(MethodPrefixIO)
                  # Earlier peeks may inspect the method. The first peek after
                  # LF must reach the connection without consuming a field byte.
                  offset = line.bytesize.to_u16 + cr.bytesize.to_u16 + 1_u16
                  handoff = reader.list_of_peeks.find { |before, _, _| before >= offset }
                  fields = path == :two_buffers ? "Host: x\r\n\r\n".to_slice : nil
                  handoff.should eq({offset, fields, offset})
                end
                list_of_targets.should eq [target]
                input.pos.should eq wire.bytesize
                output.to_s.should eq "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
                output.size.should eq 62_u8
              end
            end

            {
              {8192_u16, "GET /", "400 Bad Request"},
              {8192_u16, "GET /" + "x" * (largest - 13_u16) + " HTTP/1.1", "414 URI Too Long"},
              {15_u16, "GET /" + "x" * (small_limit_edge - 13_u16) + " HTTP/1.1", "414 URI Too Long"},
            }.each do |limit, line, status|
              it "ends processing with #{status} for #{line.bytesize} bytes at limit #{limit}" do
                following = "GET /next HTTP/1.1\r\nHost: x\r\n\r\n"
                input = IO::Memory.new("#{line}#{cr}\nHost: x\r\n\r\n#{following}")
                output = IO::Memory.new
                list_of_targets = [] of String
                processor = Amber::Server::RequestLoop.new do |context|
                  list_of_targets << context.request.resource
                end
                if limit == 8192_u16
                  processor.max_request_line_size.should eq 8192_u16
                else
                  processor.max_request_line_size = limit.to_i32
                end
                reader = build_request_line_reader(path, line + cr, input)
                list_of_targets.should be_empty
                processor.process(reader, output)

                list_of_targets.should be_empty
                if status == "414 URI Too Long"
                  # A complete peek consumes nothing. A split read stops at the LF slot.
                  input.pos.should eq(path == :direct ? 0_u16 : limit + 1_u16)
                end
                input.gets_to_end.should end_with following
                body = "#{status}\n"
                head = "HTTP/1.1 #{status}\r\nContent-Type: text/plain\r\nContent-Length: #{body.bytesize}\r\n"
                {head + "\r\n" + body, head + "Connection: close\r\n\r\n" + body}.should contain output.to_s
                output.size.should be <= 111_u8
              end
            end

            {
              {8192_u16, "HEAD /" + "x" * (largest - 14_u16) + " HTTP/1.1"},
              {15_u16, "HEAD /" + "x" * (small_limit_edge - 14_u16) + " HTTP/1.1"},
            }.each do |limit, line|
              it "answers a HEAD line of #{line.bytesize} bytes at limit #{limit} with 414 headers and no body" do
                following = "GET /next HTTP/1.1\r\nHost: x\r\n\r\n"
                input = IO::Memory.new("#{line}#{cr}\nHost: x\r\n\r\n#{following}")
                output = IO::Memory.new
                list_of_targets = [] of String
                processor = Amber::Server::RequestLoop.new do |context|
                  list_of_targets << context.request.resource
                end
                processor.max_request_line_size = limit.to_i32 unless limit == 8192_u16
                reader = build_request_line_reader(path, line + cr, input)
                processor.process(reader, output)

                list_of_targets.should be_empty
                input.pos.should eq(path == :direct ? 0_u16 : limit + 1_u16)
                input.gets_to_end.should end_with following
                output.to_s.should eq "HTTP/1.1 414 URI Too Long\r\nContent-Type: text/plain\r\nContent-Length: 17\r\nConnection: close\r\n\r\n"
              end
            end

            # RFC 9112 §3: a request line has no field whitespace to strip.
            # Crystal before 1.22.3 parses a private copy with NUL in place
            # of VT, FF and CR (RequestHeadIO#refused_line); every compiler
            # refuses the line, split or not.
            {"G\vET / HTTP/1.1", "GET /\f HTTP/1.1", "GET /a\rb HTTP/1.1", "GET / HTTP/1.1\v"}.each do |line|
              it "ends processing with 400 Bad Request for the request line #{line.inspect}" do
                following = "GET /next HTTP/1.1\r\nHost: x\r\n\r\n"
                input = IO::Memory.new("#{line}#{cr}\nHost: x\r\n\r\n#{following}")
                output = IO::Memory.new
                list_of_targets = [] of String
                processor = Amber::Server::RequestLoop.new do |context|
                  list_of_targets << context.request.resource
                end
                reader = build_request_line_reader(path, line + cr, input)
                processor.process(reader, output)

                list_of_targets.should be_empty
                input.gets_to_end.should end_with following
                head = "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\nContent-Length: 16\r\n"
                body = "400 Bad Request\n"
                {head + "\r\n" + body, head + "Connection: close\r\n\r\n" + body}.should contain output.to_s
              end
            end
          end
        end
      end
    end
  end

  # Serves a request in two reads split at *split*: peek shows only the
  # bytes of the current read, so a field line split there reaches
  # Crystal's gets path. With *peeks* false the reader has no peek at all.
  private class TwoReadRequest < IO
    def initialize(raw : String, split : UInt16, @peeks : Bool = true)
      bytes = raw.to_slice
      @first = IO::Memory.new(bytes[0, split], writable: false)
      @rest = IO::Memory.new(bytes[split..], writable: false)
    end

    def read(slice : Bytes) : Int32
      count = @first.read(slice)
      count > 0 ? count : @rest.read(slice)
    end

    def peek : Bytes?
      return unless @peeks
      bytes = @first.peek
      bytes.empty? ? @rest.peek : bytes
    end

    def write(slice : Bytes) : Nil
      raise IO::Error.new("Read-only request")
    end
  end

  # RFC 9112 §5 and RFC 9110 §5.4: the 16,384-byte header section limit
  # (`max_headers_size`) counts each field line with its CRLF, whatever
  # path Crystal's parser reads the line on (#1975, first filed as #1639).
  describe Amber::Server::RequestLoop do
    describe "#process header section limit off the peek path" do
      # The request line is not charged. "Host: x\r\n" is 9 bytes, so an X
      # field of 16,375 bytes with its CRLF makes the section 16,384.
      at_limit = "GET / HTTP/1.1\r\nHost: x\r\nX: #{"a" * 16_370}\r\n\r\n"
      past_limit = "GET / HTTP/1.1\r\nHost: x\r\nX: #{"a" * 16_371}\r\n\r\n"
      follow_up = "GET /next HTTP/1.1\r\nHost: x\r\n\r\n"
      success = "HTTP/1.1 200 OK\r\nConnection: keep-alive\r\nContent-Length: 0\r\n\r\n"
      refusal = "HTTP/1.1 431 Request Header Fields Too Large\r\nContent-Type: text/plain\r\n" \
                "Content-Length: 36\r\nConnection: close\r\n\r\n431 Request Header Fields Too Large\n"

      # Each read path: no peek at all; the X line split in two reads; and
      # the section complete in the first read with its blank line split
      # after the CR.
      {
        {"a reader without peek", 0_u16, false},
        {"the X field line split across two reads", 1_000_u16, true},
        {"the blank line split after its CR", 1_u16, true},
      }.each do |(path, split, peeks)|
        it "at the boundary: accepts a 16,384-byte section on #{path} and dispatches once" do
          cut = split == 1_u16 ? (at_limit.bytesize - 1).to_u16 : split
          calls = 0_u8
          output = IO::Memory.new
          Amber::Server::RequestLoop.new { calls += 1_u8 }.process(TwoReadRequest.new(at_limit + follow_up, cut, peeks), output)
          calls.should eq 2
          output.to_s.should eq success * 2
        end

        it "just past the boundary: answers a 16,385-byte section on #{path} with 431, close and zero calls" do
          cut = split == 1_u16 ? (past_limit.bytesize - 1).to_u16 : split
          calls = 0_u8
          output = IO::Memory.new
          Amber::Server::RequestLoop.new { calls += 1_u8 }.process(TwoReadRequest.new(past_limit + follow_up, cut, peeks), output)
          calls.should eq 0
          output.to_s.should eq refusal
        end
      end

      # "Host: x\n" is 8 bytes; a bare LF ends a field line in one byte.
      it "at the boundary: charges a bare LF ending one byte and accepts 16,384 on a reader without peek" do
        lf_at_limit = "GET / HTTP/1.1\r\nHost: x\nX: #{"a" * 16_372}\n\r\n"
        calls = 0_u8
        output = IO::Memory.new
        Amber::Server::RequestLoop.new { calls += 1_u8 }.process(TwoReadRequest.new(lf_at_limit, 0_u16, peeks: false), output)
        calls.should eq 1
        output.to_s.should eq success
      end

      it "just past the boundary: answers 16,385 bytes with bare LF endings with 431 on a reader without peek" do
        lf_past_limit = "GET / HTTP/1.1\r\nHost: x\nX: #{"a" * 16_373}\n\r\n"
        calls = 0_u8
        output = IO::Memory.new
        Amber::Server::RequestLoop.new { calls += 1_u8 }.process(TwoReadRequest.new(lf_past_limit, 0_u16, peeks: false), output)
        calls.should eq 0
        output.to_s.should eq refusal
      end

      # Crystal's gets-path and peek-path counts never meet: an early field
      # line split across reads goes through gets, the last line through
      # peek. "Host: x\r\n" is 9 bytes and the Y line 1,000, so an X line
      # of 15,375 makes the section 16,384. The split lands inside Y.
      early_split = ("GET / HTTP/1.1\r\nHost: x\r\nY: ".bytesize + 500).to_u16
      y_line = "Y: #{"b" * 995}\r\n"

      it "at the boundary: accepts a 16,384-byte section with an early field line split across reads and the last peeked" do
        raw = "GET / HTTP/1.1\r\nHost: x\r\n#{y_line}X: #{"a" * 15_370}\r\n\r\n"
        calls = 0_u8
        output = IO::Memory.new
        Amber::Server::RequestLoop.new { calls += 1_u8 }.process(TwoReadRequest.new(raw + follow_up, early_split), output)
        calls.should eq 2
        output.to_s.should eq success * 2
      end

      {15_371, 15_372}.each do |size|
        it "just past the boundary: answers a section of #{9 + 1_000 + size + 5} bytes with an early field line split and the last peeked with 431" do
          raw = "GET / HTTP/1.1\r\nHost: x\r\n#{y_line}X: #{"a" * size}\r\n\r\n"
          calls = 0_u8
          output = IO::Memory.new
          Amber::Server::RequestLoop.new { calls += 1_u8 }.process(TwoReadRequest.new(raw + follow_up, early_split), output)
          calls.should eq 0
          output.to_s.should eq refusal
        end
      end

      # A line two or more bytes past the limit has no LF inside the bytes
      # #gets reads for it; it is refused, never handed on as a shorter
      # line whose rest would parse as another field.
      {
        {"a reader without peek", 0_u16, false},
        {"the X field line split across two reads", 1_000_u16, true},
      }.each do |(path, split, peeks)|
        {16_372, 40_000}.each do |size|
          it "just past the boundary: answers an X line of #{size + 5} bytes on #{path} with 431, close and zero calls" do
            raw = "GET / HTTP/1.1\r\nHost: x\r\nX: #{"a" * size}\r\nTransfer-Encoding: chunked\r\n\r\n"
            calls = 0_u8
            output = IO::Memory.new
            Amber::Server::RequestLoop.new { calls += 1_u8 }.process(TwoReadRequest.new(raw + follow_up, split, peeks), output)
            calls.should eq 0
            output.to_s.should eq refusal
          end
        end
      end

      # The count starts again for each request on a keep-alive connection.
      # A reader with peek keeps one RequestHeadIO for the connection; the
      # first request's Y line is split across the reads (gets path), and
      # the second request arrives whole in the second read (peek path).
      first_request = "GET / HTTP/1.1\r\nHost: x\r\nY: #{"b" * 95}\r\n\r\n"
      first_split = ("GET / HTTP/1.1\r\nHost: x\r\nY: ".bytesize + 40).to_u16

      it "at the boundary: serves a 16,384-byte second request after a first one on the same connection" do
        calls = 0_u8
        output = IO::Memory.new
        Amber::Server::RequestLoop.new { calls += 1_u8 }.process(TwoReadRequest.new(first_request + at_limit, first_split), output)
        calls.should eq 2
        output.to_s.should eq success * 2
      end

      it "just past the boundary: answers a 16,385-byte second request after a first one with 431" do
        calls = 0_u8
        output = IO::Memory.new
        Amber::Server::RequestLoop.new { calls += 1_u8 }.process(TwoReadRequest.new(first_request + past_limit, first_split), output)
        calls.should eq 1
        output.to_s.should eq success + refusal
      end
    end
  end
{% end %}
