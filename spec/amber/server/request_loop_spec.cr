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
        it "refuses a multibyte target before reading its continuation byte" do
          # Fifteen ASCII bytes put the first byte of é in the LF slot.
          input = IO::Memory.new("GET /0123456789é HTTP/1.1\r\nHost: x\r\n\r\n")
          output = IO::Memory.new
          list_of_targets = [] of String
          processor = Amber::Server::RequestLoop.new do |context|
            list_of_targets << context.request.resource
          end
          processor.max_request_line_size = 15_u8.to_i32

          input.pos.should eq 0_u8
          processor.process(IOWithAddresses.new(input), output)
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
          end
        end
      end
    end
  end
{% end %}
