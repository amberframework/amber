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
  class StreamResponse < ::HTTP::Server::Response
    # Stands in for the connection the HTTP/1.1 response writes to; nothing
    # reads or writes it.
    UNUSED_IO = IO::Memory.new(Bytes.empty, false)

    @stream_output : StreamOutput
    # The stream this response belongs to; nil while it waits in a
    # `ResponsePool`, so an idle response keeps no connection alive.
    @stream : Stream?

    def initialize(stream : Stream)
      super(UNUSED_IO, "HTTP/2")
      @stream = stream
      output = @stream_output = StreamOutput.new(stream)
      output.response = self
      @output = @original_output = output
    end

    # Binds this response, cleared by `#detach`, to *stream*, keeping its
    # output buffer (see `ResponsePool`).
    def attach(stream : Stream) : Nil
      @stream = stream
      @stream_output.attach(stream)
    end

    # Clears this finished response (status, headers, cookies, output state)
    # and lets go of its stream, before it waits in a `ResponsePool`.
    def detach : Nil
      reset
      @stream = nil
      @stream_output.detach
    end

    # Returns the stream this response belongs to, or raises
    # `StreamClosedError` for a response that was detached.
    def stream : Stream
      @stream || raise StreamClosedError.new("This HTTP/2 response belongs to no stream")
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

      def initialize(stream : Stream)
        super(UNUSED_IO)
        @stream = stream
      end

      # :nodoc:
      def attach(stream : Stream) : Nil
        @stream = stream
      end

      # :nodoc:
      def detach : Nil
        @stream = nil
      end

      private def stream : Stream
        @stream || raise StreamClosedError.new("This HTTP/2 response belongs to no stream")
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
  end
end
