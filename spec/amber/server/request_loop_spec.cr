# The cases of Crystal's own `HTTP::Server::RequestProcessor` spec, run
# against `Amber::Server::RequestLoop` with request slots off and on, to
# show the two loops agree (design AC12, section 4).
#
# Copied from spec/std/http/server/request_processor_spec.cr (and
# `RaiseIOError` from spec/support/io.cr) at crystal-lang/crystal tag
# 1.22.3, commit 3462c0774d5353a76c5f95cf51cea597ba7b8f29. The only change
# to the cases is the processor they build.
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
    describe "RFC 9112 §6.1 request framing with deadlines #{deadlines}" do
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

        input = IO::Memory.new("GET / HTTP/1.1\r\n\r\n")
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
            Content-Length: 7

            hello
            POST / HTTP/1.1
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

            POST / HTTP/1.1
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
            Connection: keep-alive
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

            hello
            POST / HTTP/1.1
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

            400 Bad Request\\n
            HTTP
          ).gsub("\\n", "\n"))
        end

        it "does not process another request after a close token" do
          requests = 0
          processor = request_loop(slots) do |context|
            requests += 1
          end
          input = IO::Memory.new("GET / HTTP/1.1\r\nConnection: close, keep-alive\r\n\r\nGET / HTTP/1.1\r\n\r\n")
          processor.process(input, IO::Memory.new)
          requests.should eq 1
        end

        it "closes connection when Connection: close" do
          processor = request_loop(slots) do |context|
            context.response.headers["Connection"] = "close"
          end

          input = IO::Memory.new(requestize(<<-HTTP
            POST / HTTP/1.1
            Content-Length: 7

            hello
            POST / HTTP/1.1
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
            Content-Length: 4

            1
            POST / HTTP/1.1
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
            Content-Length: 16387

            #{"0" * 16_384}1
            POST / HTTP/1.1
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
            Content-Length: 16387

            #{"0" * 16_384}1
            POST / HTTP/1.1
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
            Content-Length: 16387

            #{"0" * 16_384}1
            POST / HTTP/1.1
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


            HTTP
          ))
        end

        it "continues when request has no body" do
          processor = request_loop(slots) do |context|
          end

          input = IO::Memory.new(<<-HTTP
            POST / HTTP/1.1

            POST / HTTP/1.1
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
            Connection: keep-alive
            Content-Length: 0


            HTTP
          ))
        end

        it "errors when request unexpectedly has a body" do
          processor = request_loop(slots) { }

          input = IO::Memory.new(<<-HTTP
            POST / HTTP/1.1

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
        input = IO::Memory.new("GET / HTTP/1.1\r\n\r\n")
        output = RaiseIOError.new(true)
        logs = Log.capture("http.server") do
          processor.process(input, output)
        end
        logs.check(:debug, "Error while writing data to the client")
        logs.entry.exception.should be_a(IO::Error)
      end

      it "handles IO::Error while flushing" do
        processor = request_loop(slots) do |context|
          context.response.flush
        end
        input = IO::Memory.new("GET / HTTP/1.1\r\n\r\n")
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
        input = IO::Memory.new("GET / HTTP/1.1\r\n\r\n")
        output = IO::Memory.new
        logs = Log.capture("http.server") do
          processor.process(input, output)
        end

        client_response = HTTP::Client::Response.from_io(output.rewind)
        client_response.status_code.should eq(500)
        client_response.status_message.should eq("Internal Server Error")
        client_response.headers["content-type"].should eq("text/plain")
        client_response.headers.has_key?("content-length").should be_true
        client_response.body.should eq("500 Internal Server Error\n")

        logs.check(:error, "Unhandled exception on HTTP::Handler")
        logs.entry.exception.should eq(exception)
        logs.entry.context[:foo].should eq "bar"
      end

      it "doesn't respond with error when headers were already sent" do
        processor = request_loop(slots) do |context|
          context.response.content_type = "text/plain"
          context.response.print "Hello world"
          context.response.flush
          raise "OH NO"
        end
        input = IO::Memory.new("GET / HTTP/1.1\r\n\r\n")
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
        input = IO::Memory.new("GET / HTTP/1.1\r\n\r\n")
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
            IO::Memory.new("GET / HTTP/1.1\r\n\r\nGET / HTTP/1.1\r\n\r\n"),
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
        processor = request_loop(slots) do |context|
          context.response.print context.local_address
          context.response.print "\r\n"
          context.response.print context.remote_address
        end

        output = IO::Memory.new
        io = IOWithAddresses.new(
          IO::Stapled.new(
            IO::Memory.new("GET / HTTP/1.1\r\n\r\n"),
            output,
          )
        )
        io.local_address = Socket::IPAddress.new("0.0.0.0", 12345)
        io.remote_address = Socket::IPAddress.new("1.2.3.4", 5678)
        processor.process(io)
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

        input = IO::Memory.new("GET / HTTP/1.1\r\n\r\nfoobar")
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
{% end %}
