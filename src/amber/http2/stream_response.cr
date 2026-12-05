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
  # A connection reuses its response for the next request once the last
  # one finished cleanly, as the HTTP/1.1 server reuses one response per
  # connection: `#reopen` clears it as stdlib's `#reset` clears a reused
  # HTTP/1.1 response, so nothing of one request (status, headers,
  # cookies, body, upgrade handler) shows in the next. While it waits for
  # that request it belongs to no stream, and writing to it raises.
  #
  # Otherwise its output, which holds the output buffer, comes from a
  # `ResponsePool`, and the handler never sees it: `#output` is an
  # `OutputHandle`, which forwards to the pooled output. When the output
  # goes back to the pool the handle is closed for good
  # (`#release_output`), so a handler that holds on to that response or to
  # its output writes nowhere.
  class StreamResponse < ::HTTP::Server::Response
    # Stands in for the connection the HTTP/1.1 response writes to; nothing
    # reads or writes it.
    UNUSED_IO = IO::Memory.new(Bytes.empty, false)

    # The stream this response belongs to; nil once its output went back
    # to the pool, so a finished response keeps no connection alive.
    @stream : Stream?
    # What `#output` returns until a pipe wraps it. Nilable only because
    # stdlib's own constructor, which this class never calls, leaves it out.
    @output_handle : OutputHandle?

    # The response header fields as HPACK fields, refilled for each
    # request (see `Stream#stage_response_headers`).
    getter list_of_header_fields = [] of ::Mica::HPACK::Header

    # Sets every field stdlib's constructor sets, without calling it: that
    # constructor makes an `HTTP::Server::Response::Output` this class
    # would replace at once.
    def initialize(stream : Stream, output : StreamOutput)
      @io = UNUSED_IO
      @version = "HTTP/2"
      @headers = ::HTTP::Headers.new
      @status = ::HTTP::Status::OK
      @wrote_headers = false
      @stream = stream
      @original_output = output
      @output = @output_handle = OutputHandle.new(output)
      output.response = self
    end

    # Binds this response, which finished its last request cleanly and was
    # kept by its connection (`#detach_stream`), to *stream*, cleared as
    # stdlib's `#reset` clears a reused HTTP/1.1 response.
    def reopen(stream : Stream) : Nil
      @stream = stream
      if output = @original_output.as?(StreamOutput)
        output.attach(stream)
      end
      reset
      @upgrade_handler = nil
      @list_of_header_fields.clear
    end

    # Lets go of the stream of this finished response, which its
    # connection keeps for the next request (`#reopen`); until then a
    # write raises `IO::Error`.
    def detach_stream : Nil
      @stream = nil
      if output = @original_output.as?(StreamOutput)
        output.detach
      end
    end

    # Takes this finished response's output, for the pool, and closes its
    # handle for good, leaving the response with no stream: a later write,
    # through the response or through an output kept from it, raises
    # `IO::Error`, and its headers and cookies belong to no other request.
    # Returns nil when the output was already taken.
    def release_output : StreamOutput?
      output = @original_output
      return nil unless output.is_a?(StreamOutput) && !output.is_a?(ReleasedOutput)
      released = ReleasedOutput::INSTANCE
      @original_output = released
      if handle = @output_handle
        handle.release
        @output = handle
      else
        @output = released
      end
      @stream = nil
      output.detach
      output
    end

    # Returns the stream this response belongs to, or raises
    # `StreamClosedError` for a finished response.
    def stream : Stream
      @stream || raise StreamClosedError.new("This HTTP/2 response is finished")
    end

    # Clears the status, headers, cookies and body as stdlib does (as
    # `#respond_with_status` does), then puts back the request's
    # `OutputHandle`: stdlib would set `#output` to the pooled output
    # itself, which a handler could keep past the request.
    def reset : Nil
      super
      if handle = @output_handle
        @output = handle
      end
    end

    # Ends this response's stream at once with RST_STREAM INTERNAL_ERROR,
    # for a handler that cannot finish a response it has begun (a proxy
    # whose upstream failed after the head went out): the client sees the
    # response fail instead of a body that looks complete. Only this
    # stream is reset; the connection and its other streams carry on.
    # Body bytes still buffered, and any written later, are dropped; a
    # later flush, or a write past the buffer, raises
    # `HTTP::Server::ClientError`. Does nothing when the stream is already
    # closed (reset, or its response sent in full) or the connection is
    # over; raises `StreamClosedError` once the request is done.
    #
    # ```
    # response.print "partial"
    # response.flush
    # response.reset_stream_with_internal_error if upstream_failed
    # ```
    def reset_stream_with_internal_error : Nil
      stream.reset_with_internal_error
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
      stream.stage_response_headers(status, headers, @list_of_header_fields)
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

    # The `IO` a handler writes the body to (`response.output`): it
    # forwards to the request's pooled `StreamOutput` until the request is
    # done, then is closed for good, whatever the pooled output does next.
    class OutputHandle < IO
      @is_released = false

      def initialize(@output : StreamOutput)
      end

      def read(slice : Bytes) : NoReturn
        raise IO::Error.new("Can't read from HTTP::Server::Response")
      end

      def write(slice : Bytes) : Nil
        open_output.write(slice)
      end

      def flush : Nil
        open_output.flush
      end

      # Ends the response; does nothing once the request is done.
      def close : Nil
        return if @is_released
        @output.close
      end

      def closed? : Bool
        @is_released || @output.closed?
      end

      # :nodoc:
      #
      # Closes this handle for good: the pooled output now belongs to
      # another request, or to none.
      def release : Nil
        @is_released = true
      end

      private def open_output : StreamOutput
        raise IO::Error.new("Closed stream") if @is_released
        @output
      end
    end

    # The output a finished response keeps: closed from the start, with no
    # stream and no buffer, so every write raises `IO::Error`.
    #
    # It holds no state of any request, so every finished response shares
    # `INSTANCE`.
    class ReleasedOutput < StreamOutput
      INSTANCE = new

      def initialize
        super(nil)
        unbuffered_close
      end

      # Stays closed: `StreamResponse#reset` on a finished response must not
      # open the output every finished response shares.
      def reset : Nil
      end
    end
  end
end
