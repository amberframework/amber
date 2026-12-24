require "../../../spec_helper"

private alias BoundedIO = Amber::Router::Parsers::BoundedIO
private alias RefusedBody = Amber::Support::RefusedBody

private class IOThatFailsAfter < IO
  def initialize(text : String, @failure : Exception)
    @text = IO::Memory.new(text)
  end

  def read(slice : Bytes) : Int32
    count = @text.read(slice)
    raise @failure if count == 0
    count
  end

  def peek : Bytes
    peeked = @text.peek
    raise @failure if peeked.empty?
    peeked
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("read-only")
  end
end

private def caught(& : ->) : Exception
  yield
  fail "nothing was raised"
rescue error
  error
end

describe BoundedIO do
  describe "#failure_behind" do
    it "knows no failure before a read fails, and that one after it" do
      failure = IO::Error.new("lost")
      io = BoundedIO.new(IOThatFailsAfter.new("ab", failure), 10_i64, "max_bytes")
      io.failure_behind(failure).should be_nil
      io.read_fully(Bytes.new(2))
      io.failure_behind(failure).should be_nil
      caught { io.read(Bytes.new(1)) }.should be failure
      io.failure_behind(failure).should be failure
    end

    it "finds it behind an error a library put around it, at any depth, and behind no other" do
      failure = IO::Error.new("lost")
      io = BoundedIO.new(IOThatFailsAfter.new("", failure), 10_i64, "max_bytes")
      caught { io.gets_to_end }
      io.failure_behind(Exception.new("a", cause: Exception.new("b", cause: failure))).should be failure
      io.failure_behind(Exception.new("a", cause: IO::Error.new("lost"))).should be_nil
      io.failure_behind(IO::Error.new("lost")).should be_nil
    end

    {
      "read"       => ->(io : BoundedIO) { io.read(Bytes.new(8)); nil },
      "read_byte"  => ->(io : BoundedIO) { io.read_byte; nil },
      "peek"       => ->(io : BoundedIO) { io.peek; nil },
      "skip"       => ->(io : BoundedIO) { io.skip(1); nil },
      "gets"       => ->(io : BoundedIO) { io.gets; nil },
      "read_line"  => ->(io : BoundedIO) { io.read_line; nil },
      "read_fully" => ->(io : BoundedIO) { io.read_fully(Bytes.new(1)); nil },
    }.each do |name, read|
      it "remembers what ##{name} raises, whatever its class" do
        failure = KeyError.new("lost")
        io = BoundedIO.new(IOThatFailsAfter.new("", failure), 10_i64, "max_bytes")
        error = caught { read.call(io) }
        io.failure_behind(error).should_not be_nil
      end
    end

    context "at the boundary: as many bytes as the reader asks for" do
      it "raises nothing" do
        BoundedIO.new(IO::Memory.new("abcd"), 10_i64, "max_bytes").read_string(4).should eq "abcd"
        BoundedIO.new(IO::Memory.new("abcd"), 10_i64, "max_bytes").read_line.should eq "abcd"
      end
    end

    context "just past the boundary: one byte more" do
      it "remembers the IO::EOFError the reader raises itself" do
        {
          ->(io : BoundedIO) { io.read_string(5); nil },
          ->(io : BoundedIO) { io.read_fully(Bytes.new(5)); nil },
          ->(io : BoundedIO) { io.read_bytes(Int64); nil },
          ->(io : BoundedIO) { io.gets_to_end; io.read_line; nil },
        }.each do |read|
          io = BoundedIO.new(IO::Memory.new("abcd"), 10_i64, "max_bytes")
          error = caught { read.call(io) }
          error.should be_a(IO::EOFError)
          io.failure_behind(error).should be error
        end
      end
    end

    it "remembers its own limit, one byte past it" do
      io = BoundedIO.new(IO::Memory.new("abcde"), 4_i64, "max_bytes")
      io.read_string(4).should eq "abcd"
      error = caught { io.read_byte }
      error.should be_a(Amber::Exceptions::ParameterLimitExceeded)
      io.failure_behind(error).should be error
    end
  end
end

describe RefusedBody do
  describe ".read_failure?" do
    it "takes an I/O error of a connection for the client's and one of a file for the server's" do
      file = ::File.tempfile("amber-refused-body")
      failure = IO::Error.new("lost")
      begin
        RefusedBody.read_failure?(failure, IO::Memory.new).should be_true
        RefusedBody.read_failure?(failure, nil).should be_true
        RefusedBody.read_failure?(failure, file).should be_false
        RefusedBody.read_failure?(failure, BoundedIO.new(file, 1_i64, "max_bytes")).should be_false
        # A copy of the body's start and the rest of it: the file until it ends.
        file.print("ab")
        file.rewind
        chained = Amber::Router::Parsers::ChainedReader.new([file, IO::Memory.new("c")] of IO)
        RefusedBody.read_failure?(failure, BoundedIO.new(chained, 1_i64, "max_bytes")).should be_false
        chained.read_string(3).should eq "abc"
        RefusedBody.read_failure?(failure, BoundedIO.new(chained, 1_i64, "max_bytes")).should be_true
      ensure
        file.delete
      end
    end

    it "takes no other error for one" do
      {KeyError.new, Exception.new("a", cause: IO::Error.new("lost")), JSON::ParseException.new("a", 1, 1)}.each do |exception|
        RefusedBody.read_failure?(exception, IO::Memory.new).should be_false
      end
    end
  end
end
