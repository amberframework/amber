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

private class IOWithoutPeek < IO
  def initialize(text : String)
    @text = IO::Memory.new(text)
  end

  def read(slice : Bytes) : Int32
    @text.read(slice)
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

describe BoundedIO do
  describe "#holds_invalid_utf8?" do
    {
      "read"       => ->(io : BoundedIO) { io.read(Bytes.new(2)); nil },
      "read_byte"  => ->(io : BoundedIO) { 2.times { io.read_byte }; nil },
      "read_fully" => ->(io : BoundedIO) { io.read_fully(Bytes.new(2)); nil },
      "skip"       => ->(io : BoundedIO) { io.skip(2); nil },
      "gets"       => ->(io : BoundedIO) { io.gets(2); nil },
      "no read"    => ->(_io : BoundedIO) { nil },
    }.each do |name, read|
      it "judges the bytes that ##{name} took and the ones after them" do
        {"\xE9abc" => true, "abc\xE9" => true, "abc\xC3" => true, "\u00E9bc" => false, "abc\u{1F600}" => false}.each do |text, is_invalid|
          io = BoundedIO.new(IO::Memory.new(text), 100_i64, "max_bytes", checks_utf8: true)
          read.call(io)
          io.holds_invalid_utf8?.should eq is_invalid
          io.holds_invalid_utf8?.should eq is_invalid
          BoundedIO.new(IO::Memory.new(text), 100_i64, "max_bytes").tap { |unchecked| read.call(unchecked) }.holds_invalid_utf8?.should be_false
        end
      end
    end

    it "leaves the question open when the rest passes the limit, one byte past it" do
      BoundedIO.new(IO::Memory.new("abc\xE9"), 4_i64, "max_bytes", checks_utf8: true).holds_invalid_utf8?.should be_true
      BoundedIO.new(IO::Memory.new("abcd\xE9"), 4_i64, "max_bytes", checks_utf8: true).holds_invalid_utf8?.should be_false
      BoundedIO.new(IOThatFailsAfter.new("ab", KeyError.new), 4_i64, "max_bytes", checks_utf8: true).holds_invalid_utf8?.should be_false
    end
  end

  it "counts what a checked stream skips, and remembers its early end and its limit" do
    io = BoundedIO.new(IO::Memory.new("abcde"), 4_i64, "max_bytes", checks_utf8: true)
    io.skip(4)
    io.bytes_read.should eq 4
    error = caught { io.skip(1) }
    error.should be_a(Amber::Exceptions::ParameterLimitExceeded)
    io.failure_behind(error).should be error

    io = BoundedIO.new(IO::Memory.new("ab"), 4_i64, "max_bytes", checks_utf8: true)
    error = caught { io.skip(3) }
    error.should be_a(IO::EOFError)
    io.failure_behind(error).should be error
  end

  it "takes a line that is not UTF-8 for no failure of a read" do
    io = BoundedIO.new(IOWithoutPeek.new("a\xE9b\n"), 10_i64, "max_bytes")
    error = caught { io.read_line }
    error.should be_a(InvalidByteSequenceError)
    io.failure_behind(error).should be_nil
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
