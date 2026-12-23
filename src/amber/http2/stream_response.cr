require "../server/request_slot_counted_output"
require "../server/output_call_lock"
require "../server/slot_output"
require "../server/response_length_exceeded"
require "../server/response_length_short"
require "../server/invalid_content_length"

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
  # Each request gets its own response, and the handler never sees its
  # output: `#output` is an `OutputHandle` of this request alone, which
  # forwards to the output. With request slots on the output is fresh for
  # the request (`SlotStreamOutput`) and takes a slot only while bytes are
  # being written (design AC12, section 3.5). With request slots off it is
  # reused (`PooledStreamOutput`, the connection's spare or one from a
  # `ResponsePool`), with its buffer and its HPACK field list, and the
  # handle enters the output's lease under the generation this request
  # bound, so a write of a finished request can never reach the request
  # that holds the output next.
  #
  # When the request is done the response is retired (`#retire`): its
  # handle is closed for good, its lease released, and the response and its
  # output point at `Amber::Server::RetiredIO`, so a handler that holds on
  # to a finished response or to its output writes nowhere and reaches no
  # later request (design S4 and S4a).
  class StreamResponse < ::HTTP::Server::Response
    # Stands in for the connection the HTTP/1.1 response writes to; nothing
    # reads or writes it.
    UNUSED_IO = IO::Memory.new(Bytes.empty, false)

    # The stream this response belongs to; nil once the response retired,
    # so a finished response keeps no connection alive.
    @stream : Stream?
    # What `#output` returns until a pipe wraps it. Nilable only because
    # stdlib's own constructor, which this class never calls, leaves it out.
    @output_handle : OutputHandle?
    # Claimed by the one `#retire` call that retires the response.
    @retirement_claimed = Atomic(Bool).new(false)

    # Builds the response of *stream* around *output*. A pooled output
    # passes the *lease* and *generation* this request bound, which every
    # call through the handle enters. Sets every field stdlib's constructor
    # sets, without calling it: that constructor makes an
    # `HTTP::Server::Response::Output` this class would replace at once.
    def initialize(stream : Stream, output : StreamOutput,
                   lease : Amber::Server::RequestSlotLease? = nil, generation : UInt64 = 0_u64)
      @io = UNUSED_IO
      @version = "HTTP/2"
      @headers = ::HTTP::Headers.new
      @status = ::HTTP::Status::OK
      @wrote_headers = false
      @stream = stream
      @original_output = output
      @output = @output_handle = OutputHandle.new(output, lease, generation)
      output.response = self
      check_stdlib_reset_fields
    end

    # The instance variables of stdlib's `HTTP::Server::Response`, which
    # `#reset` resets by hand instead of calling `super` (it must keep the
    # handle as the output). The build fails, naming the change, when this
    # Crystal's response has a different set, so a field stdlib adds is
    # never left unreset (code review 2, N5).
    LIST_OF_STDLIB_RESPONSE_FIELDS = %w[cookies decoder encoder encoding headers io original_output output status status_message upgrade_handler version wrote_headers]

    # collar: none, a compile-time check with no runtime behavior; changing a name in LIST_OF_STDLIB_RESPONSE_FIELDS fails the build of spec/amber/http2/stream_response_spec.cr
    private def check_stdlib_reset_fields : Nil
      {% begin %}
        {% list_of_names = ::HTTP::Server::Response.instance_vars.map(&.name.stringify).sort %}
        {% unless list_of_names == LIST_OF_STDLIB_RESPONSE_FIELDS.sort %}
          {% raise "Amber::HTTP2::StreamResponse#reset resets the fields of HTTP::Server::Response by hand, and Crystal #{Crystal::VERSION} changed them: #{list_of_names} against #{LIST_OF_STDLIB_RESPONSE_FIELDS}" %}
        {% end %}
      {% end %}
    end

    # Retires this finished response for good, once: closes its handle,
    # releases its lease and leaves the response with no stream, so a later
    # write, through the response or through an output kept from it, raises
    # `IO::Error`, and its headers and cookies belong to no other request.
    # Returns the output and whether its lease was released with no write
    # in flight; `nil` when the response was already retired.
    def retire : {StreamOutput, Bool}?
      return nil if @retirement_claimed.swap(true)
      output = @original_output
      unless output.is_a?(StreamOutput)
        raise Amber::Server::RequestSlotLease::StateError.new("A StreamResponse was made with another output")
      end
      request_stream = @stream
      released = ReleasedOutput::INSTANCE
      @original_output = released
      # The output lets go of the stream before its lease goes back: a
      # pooled output can belong to another stream the moment it does.
      output.detach
      handle = @output_handle
      released_cleanly = handle ? handle.release : true
      # Only now can no call of this request stage headers again.
      output.let_go_of_field_list_staged_on(request_stream) if released_cleanly && output.is_a?(PooledStreamOutput)
      @output = handle || released
      @stream = nil
      {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
        released_cleanly = output.retire if output.is_a?(SlotStreamOutput)
      {% end %}
      @io = Amber::Server::RetiredIO::INSTANCE
      {output, released_cleanly}
    end

    # Whether this response's request has finished.
    def retired? : Bool
      @io.same?(Amber::Server::RetiredIO::INSTANCE)
    end

    # Whether a write of this request is still in flight on its output's
    # lease.
    def writes_in_flight? : Bool
      if handle = @output_handle
        handle.writes_in_flight?
      else
        false
      end
    end

    # Returns the stream this response belongs to, or raises
    # `StreamClosedError` for a finished response.
    def stream : Stream
      @stream || raise StreamClosedError.new("This HTTP/2 response is finished")
    end

    # Clears the status, headers, cookies and body as stdlib does (as
    # `#respond_with_status` does), as one counted call through the
    # request's `OutputHandle`. Unlike stdlib's, it never sets `#output` to
    # the output itself, which a handler could keep past the request
    # (review 1, minor finding 1). Raises `IO::Error` once the request has
    # finished, and once the stream has sent its HEADERS: the status and
    # `content-length` the client was told are final, as HTTP/1's
    # `SlotResponse#reset` keeps them (decision 0034).
    # collar: none, response_body_limits_spec.cr drives both edges: reset before the HEADERS ("lets reset clear") and after a flush sent them ("calls reset afterward")
    def reset : Nil
      handle = open_handle
      handle.counted_call do
        raise IO::Error.new("Closed stream: this response's request has finished") if retired?
        raise IO::Error.new("Headers already sent") if @stream.try(&.has_sent_headers?)
        @headers.clear
        @cookies = nil
        @status = ::HTTP::Status::OK
        @status_message = nil
        @wrote_headers = false
        @output = handle
        handle.reset_output
      end
    end

    # Stages the status and headers and sets the upgrade handler as stdlib
    # does, as one counted call through the request's `OutputHandle`
    # (review 1, finding M2). Raises `IO::Error` once the request has
    # finished.
    def upgrade(&block : IO ->) : Nil
      handle = open_handle
      handle.counted_call do
        raise IO::Error.new("Closed stream: this response's request has finished") if retired?
        super(&block)
      end
    end

    # Sets the upgrade handler. Raises `IO::Error` once the request has
    # finished.
    def upgrade_handler=(handler : (IO ->)?) : (IO ->)?
      raise IO::Error.new("Closed stream: this response's request has finished") if retired?
      super
    end

    # :nodoc:
    #
    # Closes the response unless a fiber the handler started is still
    # running a call on its output; returns whether it closed it. The end
    # of a stream does not wait behind such a call (it may be waiting on
    # flow control that never opens).
    # collar: none, :nodoc: called only by Stream#finish_response; its describe in stream_response_spec.cr and the two-waiter cases of request_slot_http2_fuzz_spec.cr drive it
    def close_unless_busy : Bool
      # A response the handler closed itself is done: with slots on its
      # output has already returned its slot and refuses new calls, so
      # entering it again would raise for every stream.
      return true if retired? || closed?
      close_unless_busy_with { close }
    end

    # :nodoc:
    #
    # Runs the block as one counted call through the request's
    # `OutputHandle` and returns `true`, unless another fiber is running a
    # call on the output: then returns `false` at once.
    def close_unless_busy_with(&) : Bool
      open_handle.try_counted_call { yield }
    end

    private def open_handle : OutputHandle
      raise IO::Error.new("Closed stream: this response's request has finished") if retired?
      @output_handle || raise IO::Error.new("Closed stream: this response has no output")
    end

    def respond_with_status(status : ::HTTP::Status, message : String? = nil) : Nil
      raise IO::Error.new("Closed stream: this response's request has finished") if retired?
      super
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

    # Whether this response drops what is written to its body and sends
    # only its HEADERS, with END_STREAM: true for a request whose `:method`
    # is HEAD (RFC 9110 section 9.3.2, RFC 9113 section 8.1), as Amber's
    # HTTP/1.1 loop does (decision 0007). The output still counts the body,
    # so a HEAD reports the `content-length` a GET would.
    # `Amber::Router::Context` reads it to print a HEAD's content; the
    # output itself asks its `Stream`, and drops the body of a 204 or 304
    # as well (`StreamOutput#drops_its_body?`).
    # collar: none, read by Router::Context#finalize_response! for a HEAD; the HEAD cases of response_body_limits_spec.cr drive it end to end, with a GET of the same route as the golden case
    def discards_its_body? : Bool
      if request_stream = @stream
        request_stream.answers_head?
      else
        false
      end
    end

    # Returns `true` once the status and headers are decided (they leave
    # with the first body bytes or at `close`).
    def headers_sent? : Bool
      wrote_headers?
    end

    # :nodoc:
    #
    # Public, unlike the method it overrides, because stdlib's output calls
    # it from outside this class's namespace. A 204 sends no
    # `content-length` (RFC 9110 section 8.6), so a field the handler set
    # is removed before the headers are staged, as HTTP/1.1's
    # `SlotResponse#remove_prohibited_framing` does; a 304 keeps its field
    # (section 15.4.5). Then, for the field that would be sent, stages
    # nothing and raises `Amber::Server::InvalidContentLength` when it is
    # not 1*DIGIT within `UInt64`, so no HEADERS frame can carry it
    # (decision 0036).
    # collar: none, :nodoc: called by stdlib's output inside a counted call; the header-field cases of spare_output_safety_spec.cr drive it, the 204 and 304 cases of response_body_limits_spec.cr its content-length removal, and its refused content-length cases its refusal
    def write_headers : Bool
      headers.delete("Content-Length") if status.no_content?
      Amber::Server::InvalidContentLength.declared_length(headers)
      request_stream = stream
      output = @original_output
      if output.is_a?(StreamOutput)
        output.stage_headers(request_stream, status, headers)
      else
        request_stream.stage_response_headers(status, headers)
      end
      @wrote_headers = true
    end

    # The body of a `StreamResponse`: buffered as the HTTP/1.1 output is,
    # and written to the stream as DATA frames. Where its buffer comes from
    # is up to the subclass: `SlotStreamOutput` (request slots on) or
    # `PooledStreamOutput` (request slots off).
    class StreamOutput < ::HTTP::Server::Response::Output
      include Amber::Server::RequestSlotOwner

      @is_closing = false
      # Whether the committed `content-length` frames the body. Kept apart
      # from `@body_bytes_left`, since `UInt64::MAX` is also a legal length.
      # A field that is not 1*DIGIT within `UInt64` is never committed
      # (`StreamResponse#write_headers`).
      @has_declared_length = false
      # The body bytes the committed `content-length` still allows; read
      # only while `@has_declared_length`.
      @body_bytes_left = UInt64::MAX
      # This output's own call lock (see `Amber::Server::OutputCallLock`).
      @call_lock = Amber::Server::OutputCallLock.new
      @stream : Stream?

      # :nodoc:
      #
      # The response header fields as HPACK fields, refilled by each request
      # that uses this output (see `#stage_headers`). A reused output keeps
      # the list only while the core has encoded the fields of every request
      # that filled it (see `PooledStreamOutput`).
      getter list_of_header_fields = [] of ::Mica::HPACK::Header

      # :nodoc:
      #
      # Stages the response *status* and *headers* on *stream* as HPACK
      # fields (`Stream#stage_response_headers`), in this output's field
      # list. An output that is not reused (a fresh `SlotStreamOutput`, one
      # per stream) always uses its own list.
      def stage_headers(stream : Stream, status : ::HTTP::Status, headers : ::HTTP::Headers) : Nil
        stream.stage_response_headers(status, headers, @list_of_header_fields)
      end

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
      # Lets go of the stream and of the finished response, leaving the
      # output as it is (closed), so an idle output keeps nothing of that
      # request alive: not its headers, cookies or upgrade handler.
      def detach : Nil
        @stream = nil
        @response = nil
      end

      # The writes in flight on this output's own lease; outputs whose
      # writes are counted by their `OutputHandle` report 0.
      def writer_count : Int32
        0
      end

      # Runs the block holding the output's call lock (see
      # `Amber::Server::OutputCallLock#synchronize`).
      def synchronize_calls(& : -> T) : T forall T
        @call_lock.synchronize { yield }
      end

      # Runs the block holding the output's call lock unless another fiber
      # holds it (see `Amber::Server::OutputCallLock#try_synchronize`).
      def try_synchronize_calls(&) : Bool
        @call_lock.try_synchronize { yield }
      end

      private def call_lock : Amber::Server::OutputCallLock
        @call_lock
      end

      # :nodoc:
      #
      # Runs the block as one call on this output for the request bound
      # under *generation*: holding the output's call lock, and, where the
      # output has a lease, counted on it. Subclasses with a lease enter it.
      def counted_call(generation : UInt64, &)
        synchronize_calls { yield }
      end

      private def stream : Stream
        @stream || raise StreamClosedError.new("This HTTP/2 response is finished")
      end

      def reset : Nil
        super
        @is_closing = false
        @has_declared_length = false
        @body_bytes_left = UInt64::MAX
      end

      # Ends the stream: what is buffered goes out as the last DATA frame,
      # with END_STREAM. Raises `Amber::Server::ResponseLengthExceeded`
      # when what is buffered passes the committed `content-length`. A body
      # that ends short of that length gets no END_STREAM: the stream is
      # reset with INTERNAL_ERROR and this raises
      # `Amber::Server::ResponseLengthShort` (decision 0035).
      # collar: none, reached through StreamResponse#close and Stream#finish_response; response_body_limits_spec.cr drives exactly n, n - 1, n - 5 and 0 of n, 5 of 18446744073709551615, and a close after the handler's own reset, with the handler's own close and the server's
      def close : Nil
        return if closed?
        @is_closing = true
        super
        left = @body_bytes_left
        refuse_short_body(left) if @has_declared_length && left > 0_u64 && !stream.was_reset?
        stream.end_response
      rescue error : Amber::Server::ResponseLengthExceeded | Amber::Server::ResponseLengthShort
        raise error # re-raised as is: the IO::Error clause below would turn it into a ClientError
      rescue error : IO::Error
        raise ::HTTP::Server::ClientError.new("Error while writing data to the client", error)
      end

      # RFC 9110 sections 9.3.2, 15.3.5 and 15.4.5: a response to HEAD, and
      # a 204 or 304, sends no content, so its body is dropped here, after
      # the headers are staged; they leave with END_STREAM at `close`. RFC
      # 9113 section 8.1.1: DATA that does not add up to the committed
      # `content-length` would make the response malformed, so only the
      # bytes up to it are sent (decision 0034), and the last write of a
      # body that ends short of it carries no END_STREAM (decision 0035).
      # collar: none, private, reached through every write and flush; response_body_limits_spec.cr drives n, n + 1, 0 + 1, one write past the buffer, a closing write 1 and 5 bytes short, and the 204 and 304 drops
      private def unbuffered_write(slice : Bytes) : Nil
        return if slice.empty?
        ensure_headers_written
        return if drops_its_body?
        left = @body_bytes_left
        size = slice.size.to_u64
        unless @has_declared_length
          stream.send_response_body(slice, @is_closing)
          return
        end
        if size <= left
          @body_bytes_left = left - size
          # A closing write that leaves bytes owed must not end the stream:
          # `#close` resets it instead.
          stream.send_response_body(slice, @is_closing && size == left)
          return
        end
        send_up_to_declared_length(slice, left)
      rescue error : Amber::Server::ResponseLengthExceeded
        raise error # re-raised as is: the IO::Error clause below would turn it into a ClientError
      rescue error : IO::Error
        unbuffered_close
        raise ::HTTP::Server::ClientError.new("Error while writing data to the client", error)
      end

      # Sends the *left* bytes the committed `content-length` still allows
      # (without END_STREAM), drops the rest and whatever is buffered, resets
      # the stream with INTERNAL_ERROR so the client learns the response
      # failed, and raises `Amber::Server::ResponseLengthExceeded`. Every
      # later call that carries body bytes is refused the same way.
      # collar: none, private, called only by #unbuffered_write; the "just past the boundary" cases of response_body_limits_spec.cr assert its bytes, reset and error
      private def send_up_to_declared_length(slice : Bytes, left : UInt64) : NoReturn
        request_stream = stream
        # *left* is under *slice*'s size here, so it fits an `Int32`. With
        # nothing left this still sends the HEADERS when they have not gone;
        # once they have (a later refused call), the stream may be reset.
        unless left == 0_u64 && request_stream.has_sent_headers?
          request_stream.send_response_body(slice[0, left.to_i32], false)
        end
        @body_bytes_left = 0_u64
        @out_count = 0
        request_stream.reset_with_internal_error
        raise Amber::Server::ResponseLengthExceeded.new((slice.size.to_u64 - left).to_u32, resets_stream: true)
      end

      # Stages the headers as stdlib does, then takes the committed
      # `content-length` as the body's limit: a field changed after this
      # cannot change a length the client has been told.
      # collar: none, private, called by stdlib's output and #unbuffered_write; the "changes content-length afterward" case of response_body_limits_spec.cr drives it
      private def ensure_headers_written : Nil
        owner = response
        return if owner.wrote_headers?
        super
        declared = declared_body_length(owner)
        @has_declared_length = !declared.nil?
        @body_bytes_left = declared || UInt64::MAX
      end

      # Resets the stream with INTERNAL_ERROR in place of the END_STREAM a
      # body that ended *missing* bytes short of its committed
      # `content-length` would get, and raises
      # `Amber::Server::ResponseLengthShort`. The HEADERS go first when no
      # body byte sent them, so the client sees the status it was told.
      # collar: none, private, called only by #close; the "just past the boundary" short-body cases of response_body_limits_spec.cr assert its bytes, reset and error at 1, 5 and 10 bytes short
      private def refuse_short_body(missing : UInt64) : NoReturn
        request_stream = stream
        request_stream.send_response_body(Bytes.empty, false) unless request_stream.has_sent_headers?
        @body_bytes_left = 0_u64
        request_stream.reset_with_internal_error
        raise Amber::Server::ResponseLengthShort.new(missing, resets_stream: true)
      end

      # Whether this response sends no body, so what is written to it is
      # dropped: a response to HEAD (RFC 9110 section 9.3.2), a 204 No
      # Content (section 15.3.5) or a 304 Not Modified (section 15.4.5), as
      # HTTP/1.1's `SlotResponse#commits_only_headers?` decides. It reads
      # the `Stream` this output is bound to and the status of its
      # response, so `amber/http2` needs no `HTTP::Server::Response`
      # extension to compile.
      # collar: none, private, called by #unbuffered_write and #declared_body_length; the HEAD, 204 and 304 cases of response_body_limits_spec.cr drive it, with a 200 and a 205 of the same route as the golden cases
      private def drops_its_body? : Bool
        if request_stream = @stream
          return true if request_stream.answers_head?
        end
        if owner = @response
          status = owner.status
          return status.no_content? || status.not_modified?
        end
        false
      end

      # The committed `content-length` when it frames the body, else nil (no
      # limit): a response that drops its body has none, so it is never
      # short. `18446744073709551615` is a length like any other.
      # `StreamResponse#write_headers` has already refused a field that is
      # not 1*DIGIT within `UInt64`, and this reads it by the same rule
      # (`Amber::Server::InvalidContentLength.declared_length`).
      # collar: none, private, called only by #ensure_headers_written; response_body_limits_spec.cr drives a length of 0, 007, 5, 10 and 18446744073709551615 and the dropped length of a HEAD and a 304; invalid_content_length_spec.cr drives the shared rule at 18446744073709551615 and one past it
      private def declared_body_length(owner : ::HTTP::Server::Response) : UInt64?
        return if drops_its_body?
        Amber::Server::InvalidContentLength.declared_length(owner.headers)
      end

      # The connection's writer fiber sends what the stream queued as soon
      # as it runs, so there is nothing to flush here.
      private def unbuffered_flush : Nil
      end
    end

    # With request slots off: an output kept by a `ResponsePool` for the
    # next requests of every HTTP/2 connection of one server. Its buffer is
    # its own heap lease, with the same lease word as a request slot, which
    # `#bind_for` binds under a new generation for each request; every call
    # of that request's `OutputHandle` enters it under that generation.
    class PooledStreamOutput < StreamOutput
      # The output's buffer and its lease word.
      getter lease : Amber::Server::HeapRequestSlotLease
      # The generation the running call entered under; 0 outside a call.
      # Changed only by the holder of the call lock.
      @entered_generation = 0_u64

      # *buffer_bytesize* runs from `Amber::Server::RequestSlotPool::MIN_BUFFER_BYTESIZE`
      # to `MAX_BUFFER_BYTESIZE`; anything else raises `ArgumentError`
      # before the buffer is allocated.
      def initialize(stream : Stream?, buffer_bytesize : UInt32)
        # Defense in depth: HeapRequestSlotLease.new would refuse the same size before GC.malloc_atomic.
        Amber::Server::RequestSlotPool.buffer_bytesize_within_range(buffer_bytesize)
        super(stream)
        @lease = Amber::Server::HeapRequestSlotLease.new(buffer_bytesize)
        @buffer_size = buffer_bytesize.to_i32
      end

      # Binds the output's lease for a request of *stream*, attaches the
      # output to it and returns the new generation, or `nil` when the lease
      # is not free (a write of an earlier request is still in flight).
      def bind_for(stream : Stream) : UInt64?
        generation = @lease.bind?(self)
        return nil unless generation
        # The binder was counted; no write is in flight yet.
        @lease.leave(generation)
        synchronize_calls { attach(stream) }
        generation
      end

      # :nodoc:
      #
      # Runs the block as one call of the request bound under *generation*:
      # holding the output's call lock and entered on its lease under that
      # generation. Only inside such a call do the output's own `#write`,
      # `#write_byte`, `#flush` and `#close` reach its buffer or stream.
      # collar: none, :nodoc: reached through OutputHandle#counted_call, #write and #flush, whose collared specs drive it (stream_response_spec.cr)
      def counted_call(generation : UInt64, &)
        synchronize_calls do
          @lease.enter(generation)
          outer_generation = @entered_generation
          @entered_generation = generation
          begin
            yield
          ensure
            @entered_generation = outer_generation
            @lease.leave(generation)
          end
        end
      end

      def write(slice : Bytes) : Nil
        synchronize_calls do
          check_entered
          super
        end
      end

      def write_byte(byte : UInt8) : Nil
        synchronize_calls do
          check_entered
          super
        end
      end

      def flush : self
        synchronize_calls do
          check_entered
          super
        end
      end

      def close : Nil
        synchronize_calls do
          return if closed?
          check_entered
          super
        end
      end

      def reset : Nil
        synchronize_calls { super }
      end

      # :nodoc:
      #
      # Stages the response *status* and *headers* on *stream*, in this
      # output's field list only inside a call entered under the generation
      # its lease is bound under now, while that binding is live, and
      # holding the call lock all the while: the next request to bind the
      # output clears the list only inside its own call. Anywhere else (a
      # fiber of a finished request, or a call outside the handle) the
      # fields go into a fresh list.
      # collar: none, :nodoc: reached through StreamResponse#write_headers; the header-field cases of spare_output_safety_spec.cr drive it
      def stage_headers(stream : Stream, status : ::HTTP::Status, headers : ::HTTP::Headers) : Nil
        synchronize_calls do
          if entered_under_live_generation?
            super
          else
            stream.stage_response_headers(status, headers)
          end
        end
      end

      # :nodoc:
      #
      # Called once this output's lease went back with no write in flight
      # (`StreamResponse#retire`), so no call of *stream*'s request can
      # stage headers into the field list any more. When *stream* still
      # holds that list staged, unsent (a stream reset before its headers
      # went out, or a tunnel whose HEADERS leave after the response
      # retired), the stream keeps it and the output takes a fresh list
      # for its next request.
      # collar: none, :nodoc: called only by StreamResponse#retire; the header-field cases of spare_output_safety_spec.cr drive it
      def let_go_of_field_list_staged_on(stream : Stream?) : Nil
        return unless stream
        return unless stream.holds_staged_headers?(@list_of_header_fields)
        @list_of_header_fields = [] of ::Mica::HPACK::Header
      end

      # The buffer size is fixed by the lease.
      def buffer_size=(value) : NoReturn
        raise ArgumentError.new("A pooled HTTP/2 output's buffer size is fixed")
      end

      # The lease's buffer, only inside a call entered under the generation
      # the lease is bound under now, while that binding is live: a write
      # that reaches here after its request released the lease, or outside
      # a call of the current request, copies nothing.
      # collar: none, private buffer of PooledStreamOutput, reached only through OutputHandle#write, whose collared specs drive it (stream_response_spec.cr)
      private def out_buffer : UInt8*
        check_entered
        raise IO::Error.new("Closed stream") if closed?
        @lease.buffer
      end

      # Raises `IO::Error` unless the current call was entered (by
      # `#counted_call`) under the generation the lease is bound under now,
      # and that binding is not released.
      private def check_entered : Nil
        raise IO::Error.new("Closed stream") unless entered_under_live_generation?
      end

      # Whether the current call was entered (by `#counted_call`) under the
      # generation the lease is bound under now, and that binding is not
      # released. Read only while holding the call lock.
      private def entered_under_live_generation? : Bool
        generation = @entered_generation
        generation != 0 && @lease.generation == generation && !@lease.released?
      end
    end

    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      # With request slots on: a fresh output for every request, whose
      # buffer is a slot of the server's `Amber::Server::RequestSlotPool`
      # (a heap lease, counted as a slot miss, when the pool is empty),
      # bound by its first counted call and released when it is retired
      # (design AC12, sections 3.3 and 3.5). Every `#write`, `#write_byte`,
      # `#flush` and `#close` is counted for the whole call, including
      # `send_response` and its flow-control and queue waits.
      class SlotStreamOutput < StreamOutput
        include Amber::Server::RequestSlotCountedOutput

        def initialize(stream : Stream, @source : Amber::Server::RequestSlotSource)
          super(stream)
          @buffer_size = @source.buffer_bytesize.to_i32
        end

        # :nodoc:
        #
        # A fresh slot output counts its own calls; *generation* is unused.
        def counted_call(generation : UInt64, &)
          counted { yield }
        end

        private def bind_lease : {Amber::Server::RequestSlotLease, UInt64}
          @source.bind(self)
        end
      end
    {% end %}

    # The `IO` a handler writes the body to (`response.output`): it
    # forwards to the request's `StreamOutput` until the request is done,
    # then is closed for good, whatever the output does next.
    #
    # Around a pooled output the handle carries the lease and generation
    # its request bound, and every `#write`, `#flush` and `#close` enters
    # the lease by one compare-and-set on that generation for the whole
    # call, so a write that passed the handle's own check after the request
    # ended still fails at its entry.
    class OutputHandle < IO
      OPEN               = 0_u8
      RELEASING          = 1_u8
      RELEASED_CLEANLY   = 2_u8
      RELEASED_IN_FLIGHT = 3_u8

      @release_state = Atomic(UInt8).new(OPEN)

      def initialize(@output : StreamOutput, @lease : Amber::Server::RequestSlotLease? = nil,
                     @generation : UInt64 = 0_u64)
      end

      def read(slice : Bytes) : NoReturn
        raise IO::Error.new("Can't read from HTTP::Server::Response")
      end

      def write(slice : Bytes) : Nil
        output = open_output
        output.counted_call(@generation) { output.write(slice) }
      end

      def flush : Nil
        output = open_output
        output.counted_call(@generation) { output.flush }
      end

      # Ends the response; does nothing once the request is done.
      def close : Nil
        return if released?
        @output.counted_call(@generation) { @output.close }
      end

      # :nodoc:
      #
      # Runs the block as one call of this handle's request on its output:
      # holding the output's call lock and counted on the lease under the
      # request's generation. Raises `IO::Error` once the request is done.
      def counted_call(&)
        output = open_output
        output.counted_call(@generation) { yield }
      end

      # :nodoc:
      #
      # As `#counted_call`, but returns `false` at once, without running the
      # block, when another fiber is running a call on the output.
      def try_counted_call(&) : Bool
        output = open_output
        output.try_synchronize_calls do
          output.counted_call(@generation) { yield }
        end
      end

      # :nodoc:
      #
      # Opens the output again with an empty buffer, as stdlib's
      # `Response#reset` does; called inside `#counted_call` only.
      def reset_output : Nil
        open_output.reset
      end

      def closed? : Bool
        released? || @output.closed?
      end

      # Whether a write of this handle's request is in flight.
      def writes_in_flight? : Bool
        if lease = @lease
          lease.writers_in_flight?(@generation)
        else
          @output.writer_count > 0
        end
      end

      # :nodoc:
      #
      # Closes this handle for good and releases the generation its request
      # bound. Returns `true` when no write of the request was in flight, so
      # a pooled output may serve another request; the first call decides,
      # later calls repeat its answer.
      # collar: none, :nodoc: called only by StreamResponse#retire, whose collared specs drive it (stream_response_spec.cr)
      def release : Bool
        _, claimed = @release_state.compare_and_set(OPEN, RELEASING)
        unless claimed
          while (state = @release_state.get) == RELEASING
            Fiber.yield
          end
          return state == RELEASED_CLEANLY
        end
        released_cleanly = true
        if lease = @lease
          released_cleanly = lease.release(@output, @generation)
        end
        @release_state.set(released_cleanly ? RELEASED_CLEANLY : RELEASED_IN_FLIGHT)
        released_cleanly
      end

      private def released? : Bool
        @release_state.get != OPEN
      end

      private def open_output : StreamOutput
        raise IO::Error.new("Closed stream") if released?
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

      # Stays closed, and raises: a finished response's output is the one
      # every finished response shares, which nothing may open again.
      def reset : Nil
        raise IO::Error.new("Closed stream")
      end

      # Raises: a write still in flight when its response retired can reach
      # `write_headers` after the response points here and before it drops
      # its stream. Staging into the list every finished response shares
      # could put one request's header fields beside another's, so a
      # finished response stages nothing.
      def stage_headers(stream : Stream, status : ::HTTP::Status, headers : ::HTTP::Headers) : Nil
        raise IO::Error.new("Closed stream")
      end
    end
  end
end
