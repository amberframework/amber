require "../../spec_helper"

{% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
  private READ_FAILURE = "Transport read failed"

  # Serves its bytes, then either ends or raises the ArgumentError a faulty
  # transport or wrapper could raise. With peek, Crystal reads whole lines
  # from the peek buffer. Without it, Amber replays the request line.
  # With *reads* off, only peek serves bytes, so the parser's first skip fails.
  private class HeadReadFailure < IO
    @bytes : Bytes

    def initialize(raw : String, @peeks : Bool, @fails : Bool, @reads : Bool = true)
      @bytes = raw.to_slice
    end

    def read(slice : Bytes) : Int32
      return 0 if slice.empty?
      raise ArgumentError.new(READ_FAILURE) unless @reads
      if @bytes.empty?
        raise ArgumentError.new(READ_FAILURE) if @fails
        return 0
      end
      count = Math.min(slice.size, @bytes.size)
      slice.copy_from(@bytes[0, count])
      @bytes += count
      count
    end

    def peek : Bytes?
      return unless @peeks
      raise ArgumentError.new(READ_FAILURE) if @bytes.empty? && @fails
      @bytes
    end

    def write(slice : Bytes) : Nil
      raise IO::Error.new("Read-only transport")
    end
  end

  # Shows only the request line through peek, so Crystal reads the field
  # lines with gets, which decodes through the encoding set on this IO.
  private class EncodedFieldLines < IO
    def initialize(raw : String, @request_line_end : UInt8)
      @bytes = IO::Memory.new(raw)
    end

    def read(slice : Bytes) : Int32
      @bytes.read(slice)
    end

    def peek : Bytes?
      position = @bytes.pos
      position < @request_line_end ? @bytes.peek[0, @request_line_end - position] : nil
    end

    def write(slice : Bytes) : Nil
      raise IO::Error.new("Read-only transport")
    end
  end

  private def serve_head(raw : String, *, peeks : Bool, fails : Bool = false, &handler : HTTP::Handler::HandlerProc) : String
    output = IO::Memory.new
    Amber::Server::RequestLoop.new(handler).process(HeadReadFailure.new(raw, peeks, fails), output)
    output.to_s
  end

  # Runs a transport that raises inside the head, asserts the exact error
  # propagates, and returns the bytes written and the handler calls.
  private def fail_head(transport : HeadReadFailure) : {String, UInt8}
    calls = 0_u8
    output = IO::Memory.new
    expect_raises(ArgumentError, READ_FAILURE) do
      Amber::Server::RequestLoop.new(HTTP::Handler::HandlerProc.new { calls += 1_u8 }).process(transport, output)
    end
    {output.to_s, calls}
  end

  describe Amber::Server::RequestLoop do
    {true, false}.each do |peeks|
      context "head conversion errors with peek #{peeks ? "on" : "off"} (#1957)" do
        it "accepts Content-Length 1 with outer padding and delivers the byte" do
          calls = 0_u8
          raw = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 1 \t\r\n\r\nz"
          bytes = serve_head(raw, peeks: peeks) do |context|
            calls += 1_u8
            if body = context.request.body
              context.response.print body.gets_to_end
            end
          end
          calls.should eq 1
          bytes.should start_with "HTTP/1.1 200 OK\r\n"
          bytes.should contain "\r\nContent-Length: 1\r\n"
          bytes.should end_with "\r\n\r\nz"
        end

        {"1x", "1\r\nContent-Length: 2"}.each do |length|
          it "refuses Content-Length #{length.inspect} with 400 and close before dispatch" do
            calls = 0_u8
            raw = "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: #{length}\r\n\r\nz"
            bytes = serve_head(raw, peeks: peeks) { calls += 1_u8 }
            calls.should eq 0
            bytes.should start_with "HTTP/1.1 400 Bad Request\r\n"
            bytes.should contain "\r\nConnection: close\r\n"
            bytes.should end_with "\r\n\r\n400 Bad Request\n"
          end
        end

        it "refuses an invalid method token with 400 and close before dispatch" do
          calls = 0_u8
          bytes = serve_head("G(T / HTTP/1.1\r\nHost: x\r\n\r\n", peeks: peeks) { calls += 1_u8 }
          calls.should eq 0
          bytes.should start_with "HTTP/1.1 400 Bad Request\r\n"
          bytes.should contain "\r\nConnection: close\r\n"
          bytes.should end_with "\r\n\r\n400 Bad Request\n"
        end

        it "raises an ArgumentError from a read inside the head and writes nothing" do
          output, calls = fail_head(HeadReadFailure.new("GET / HTTP/1.1\r\n", peeks, true))
          calls.should eq 0
          output.should be_empty
        end

        it "raises an ArgumentError from a read after a complete field line" do
          output, calls = fail_head(HeadReadFailure.new("GET / HTTP/1.1\r\nHost: x\r\n", peeks, true))
          calls.should eq 0
          output.should be_empty
        end
      end
    end

    # A connection IO with an encoding set decodes field lines in gets. The
    # decoder's ArgumentError is a read failure, so it propagates rather
    # than answering 400 (#1991 review follow-up).
    it "raises the decoder's ArgumentError for an undecodable field line and writes nothing" do
      request_line = "GET / HTTP/1.1\r\n"
      transport = EncodedFieldLines.new(request_line + "Host: x\r\nX: \xFF\r\n\r\n", request_line.bytesize.to_u8)
      transport.set_encoding("ASCII")
      output = IO::Memory.new
      calls = 0_u8
      expect_raises(ArgumentError, "Invalid multibyte sequence") do
        Amber::Server::RequestLoop.new(HTTP::Handler::HandlerProc.new { calls += 1_u8 }).process(transport, output)
      end
      calls.should eq 0_u8
      output.to_s.should be_empty
    end

    it "raises an ArgumentError from the skip past a peeked request line" do
      output, calls = fail_head(HeadReadFailure.new("GET / HTTP/1.1\r\nHost: x\r\n\r\n", true, false, reads: false))
      calls.should eq 0
      output.should be_empty
    end
  end
{% end %}
