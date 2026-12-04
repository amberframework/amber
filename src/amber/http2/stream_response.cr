module Amber::HTTP2
  # The `HTTP::Server::Response` of one HTTP/2 request. Handlers use it as
  # they use the HTTP/1.1 response (status, headers, cookies, `print`,
  # `flush`, `close`); what differs is where its bytes go. The status and
  # headers become one HEADERS frame and the body DATA frames on the
  # request's stream, with no chunked encoding.
  #
  # The headers are not sent when the response decides them, but with its
  # first body bytes or at `close`, so a response that fits the output
  # buffer leaves as HEADERS and DATA with END_STREAM in one write, and a
  # response with no body as a single HEADERS frame with END_STREAM.
  #
  # Each request gets its own response. Only its output, which holds the
  # output buffer, comes from a `ResponsePool`; when the request is done
  # the output goes back to the pool and the response keeps a closed one
  # (`#release_output`), so a handler that holds on to a finished response
  # writes nowhere and reaches no later request.
  class StreamResponse < ::HTTP::Server::Response
    # Stands in for the connection the HTTP/1.1 response writes to; nothing
    # reads or writes it.
    UNUSED_IO = IO::Memory.new(Bytes.empty, false)

    # The stream this response belongs to; nil once its output went back
    # to the pool, so a finished response keeps no connection alive.
    @stream : Stream?

    def initialize(stream : Stream, output : StreamOutput)
      super(UNUSED_IO, "HTTP/2")
      @stream = stream
      output.response = self
      @output = @original_output = output
    end

    # Takes this finished response's output, for the pool, and leaves the
    # response with a closed output and no stream: a later write raises
    # `IO::Error`, and its headers and cookies belong to no other request.
    # Returns nil when the output was already taken.
    def release_output : StreamOutput?
      output = @original_output
      return nil unless output.is_a?(StreamOutput) && !output.is_a?(ReleasedOutput)
      released = ReleasedOutput.new
      @output = @original_output = released
      @stream = nil
      output.detach
      output
    end

    # Returns the stream this response belongs to, or raises
    # `StreamClosedError` for a finished response.
    def stream : Stream
      @stream || raise StreamClosedError.new("This HTTP/2 response is finished")
    end

    # Returns `true` once the status and headers are decided (they leave
    # with the first body bytes or at `close`).
    def headers_sent? : Bool
      wrote_headers?
    end

    # :nodoc:
    #
    # Public, unlike the method it overrides, because stdlib's output calls
    # it from outside this class's namespace.
    def write_headers
      stream.stage_response_headers(status, headers)
      @wrote_headers = true
    end

    # The body of a `StreamResponse`: buffered as the HTTP/1.1 output is,
    # and written to the stream as DATA frames.
    class StreamOutput < ::HTTP::Server::Response::Output
      @is_closing = false
      @stream : Stream?

      def initialize(@stream : Stream?)
        super(UNUSED_IO)
      end

      # :nodoc:
      #
      # Binds this output, given back to the pool, to *stream* and opens it
      # again with an empty buffer.
      def attach(stream : Stream) : Nil
        @stream = stream
        reset
      end

      # :nodoc:
      #
      # Lets go of the stream, leaving the output as it is (closed, for a
      # finished request).
      def detach : Nil
        @stream = nil
      end

      private def stream : Stream
        @stream || raise StreamClosedError.new("This HTTP/2 response is finished")
      end

      def reset : Nil
        super
        @is_closing = false
      end

      # Ends the stream: what is buffered goes out as the last DATA frame,
      # with END_STREAM.
      def close : Nil
        return if closed?
        @is_closing = true
        super
        stream.end_response
      rescue error : IO::Error
        raise ::HTTP::Server::ClientError.new("Error while writing data to the client", error)
      end

      private def unbuffered_write(slice : Bytes) : Nil
        return if slice.empty?
        ensure_headers_written
        stream.send_response_body(slice, @is_closing)
      rescue error : IO::Error
        unbuffered_close
        raise ::HTTP::Server::ClientError.new("Error while writing data to the client", error)
      end

      # The connection's writer fiber sends what the stream queued as soon
      # as it runs, so there is nothing to flush here.
      private def unbuffered_flush : Nil
      end
    end

    # The output a finished response keeps: closed from the start, with no
    # stream and no buffer, so every write raises `IO::Error`.
    class ReleasedOutput < StreamOutput
      def initialize
        super(nil)
        unbuffered_close
      end
    end
  end
end
