require "./utf8_check"

module Amber::Router::Parsers
  # Wraps an IO and raises `Amber::Exceptions::ParameterLimitExceeded` once
  # more than *limit* bytes have been consumed through it.
  #
  # A segment limit can be opened on top of the total, for example around a
  # multipart part's headers, so one long header line is rejected as soon as
  # it passes the segment allowance.
  #
  # It remembers the exception that ended a read, its own limit error
  # included. The code around it can then tell a body that cannot be read from
  # a failure elsewhere, such as a full disk, even when a library wrapped it.
  #
  # With *checks_utf8* it also checks that the bytes are UTF-8, for
  # `#holds_invalid_utf8?`. The bytes themselves are handed out unchanged.
  class BoundedIO < IO
    getter bytes_read : Int64 = 0_i64

    # :nodoc:
    getter wrapped_io : IO

    @read_failure : Exception? = nil
    @segment_limit : Int64? = nil
    @segment_name : String = ""
    @segment_bytes : Int64 = 0_i64

    @utf8_check : UTF8Check?

    # Allows *limit* bytes of *wrapped_io*, and names *limit_name* in the error
    # past them. With *checks_utf8* it can answer `#holds_invalid_utf8?`.
    def initialize(@wrapped_io : IO, @limit : Int64, @limit_name : String, checks_utf8 : Bool = false)
      @utf8_check = checks_utf8 ? UTF8Check.new : nil
    end

    # Starts counting a segment that may consume at most *limit* bytes.
    def begin_segment(limit : Int, limit_name : String) : Nil
      @segment_limit = limit.to_i64
      @segment_name = limit_name
      @segment_bytes = 0_i64
    end

    def end_segment : Nil
      @segment_limit = nil
    end

    # Returns the exception that ended a read of this stream when *exception*
    # is that one or was caused by it, and nil otherwise.
    def failure_behind(exception : Exception) : Exception?
      failure = @read_failure
      return unless failure

      error = exception.as(Exception?)
      while error
        return failure if error.same?(failure)
        error = error.cause
      end
    end

    # Whether the whole stream, whose rest is read for the answer, is something
    # else than UTF-8. False when the stream was opened without *checks_utf8*.
    # Also false when the rest cannot be read or passes the limit, since the
    # bytes prove nothing then.
    def holds_invalid_utf8? : Bool
      utf8_check = @utf8_check
      return false unless utf8_check

      begin
        skip_to_end unless utf8_check.broken?
      rescue
        # The caller holds the exception to answer and log; this one only
        # leaves its question open.
        return false
      end
      !utf8_check.valid?
    end

    def read(slice : Bytes) : Int32
      remember_failure do
        count = @wrapped_io.read(slice)
        charge(count)
        @utf8_check.try(&.feed(slice[0, count]))
        count
      end
    end

    # The three readers below raise `IO::EOFError` themselves when the stream
    # ends too early for them. What else they raise is about the bytes, such
    # as `InvalidByteSequenceError`, or comes from `#read`, which remembers it.
    def read_fully(slice : Bytes) : Int32
      remember_early_end { super }
    end

    # Reads a line and remembers an end that comes too early.
    def read_line(*args, **options) : String
      remember_early_end { super }
    end

    # Reads *bytesize* bytes and remembers an end that comes too early.
    def read_string(bytesize : Int) : String
      remember_early_end { super }
    end

    # Peeking does not consume, so it is not charged; `skip` is. The peeked
    # bytes are trimmed to one byte past the remaining allowance, so a reader
    # that scans the peek buffer (such as `gets`) cannot copy more than that
    # before its `skip` trips the limit.
    def peek : Bytes?
      peeked = remember_failure { @wrapped_io.peek }
      return peeked unless peeked

      allowance = @limit - @bytes_read
      if segment_limit = @segment_limit
        allowance = Math.min(allowance, segment_limit - @segment_bytes)
      end
      visible = Math.min(peeked.size.to_i64, Math.max(allowance, 0_i64) + 1)
      peeked[0, visible.to_i32]
    end

    # Reads the bytes when they have to be checked, and skips them otherwise.
    def skip(bytes_count : Int) : Nil
      return remember_early_end { super } if @utf8_check

      remember_failure do
        charge(bytes_count)
        @wrapped_io.skip(bytes_count)
      end
    end

    def write(slice : Bytes) : Nil
      raise IO::Error.new("BoundedIO is read-only")
    end

    private def remember_failure(& : -> T) : T forall T
      yield
    rescue ex
      @read_failure = ex
      raise ex
    end

    private def remember_early_end(& : -> T) : T forall T
      yield
    rescue ex : IO::EOFError
      @read_failure = ex
      raise ex
    end

    private def charge(count : Int) : Nil
      @bytes_read += count
      if @bytes_read > @limit
        raise Amber::Exceptions::ParameterLimitExceeded.new(@limit_name, @limit)
      end

      if segment_limit = @segment_limit
        @segment_bytes += count
        if @segment_bytes > segment_limit
          raise Amber::Exceptions::ParameterLimitExceeded.new(@segment_name, segment_limit)
        end
      end
    end
  end
end
