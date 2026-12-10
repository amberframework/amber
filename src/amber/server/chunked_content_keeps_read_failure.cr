require "http/content"

# On Crystal before 1.22 with connection deadlines off, the app reads the
# request body as stdlib built it, an `HTTP::ChunkedContent` with no Amber
# wrapper around it. This gives that body the rule `RetirableRequestBody` and
# `RequestBodyWithDeadline` follow: once a read raises, every later read, peek
# or skip raises the same error again instead of carrying on from wherever the
# failed read stopped. The body then never reaches its end, so the server's
# loop, which keeps a connection only after a chunked body it read to the end,
# closes the connection after the response.
{% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
  class HTTP::ChunkedContent
    # The error the first failed read raised; every later read raises it.
    @read_failure : Exception? = nil

    # :nodoc:
    # Whether a read, peek or skip of this body has raised.
    def read_failed? : Bool
      !@read_failure.nil?
    end

    # :nodoc:
    def read(slice : Bytes) : Int32
      if read_failure = @read_failure
        raise read_failure
      end
      previous_def
    rescue error
      @read_failure ||= error
      raise error
    end

    # :nodoc:
    def read_byte : UInt8?
      if read_failure = @read_failure
        raise read_failure
      end
      previous_def
    rescue error
      @read_failure ||= error
      raise error
    end

    # :nodoc:
    def peek : Bytes?
      if read_failure = @read_failure
        raise read_failure
      end
      previous_def
    rescue error
      @read_failure ||= error
      raise error
    end

    # :nodoc:
    def skip(bytes_count : Int) : Nil
      if read_failure = @read_failure
        raise read_failure
      end
      previous_def
    rescue error
      @read_failure ||= error
      raise error
    end
  end
{% end %}
