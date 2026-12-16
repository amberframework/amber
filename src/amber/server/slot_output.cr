require "http/server"
require "./http1_shutdown"
require "./request_slot_pool"
require "./request_slot_counted_output"
require "./output_call_lock"
require "./response_length_exceeded"
require "./response_length_short"
require "./invalid_content_length"

module Amber
  class Server
    # Where one HTTP/1.1 connection's responses get their buffers: a slot of
    # the server's `RequestSlotPool` (a fresh heap lease, counted as a slot
    # miss, when the pool is empty), or, with request slots off, the one
    # heap lease the connection rebinds for each request (a fresh one in the
    # rare case it is still bound).
    class RequestSlotSource
      getter buffer_bytesize : UInt32
      # With request slots off, the connection's own buffer, made at its
      # first response.
      getter connection_lease : HeapRequestSlotLease?
      # The call lock the connection's response outputs share (see
      # `OutputCallLock`).
      getter call_lock = OutputCallLock.new

      # Sets up one connection's buffer source and its optional HTTP/1 shutdown signal.
      # *buffer_bytesize* runs from `RequestSlotPool::MIN_BUFFER_BYTESIZE` to
      # `MAX_BUFFER_BYTESIZE`; anything else raises `ArgumentError`. With a
      # *pool*, the pool's size is used instead.
      def initialize(@pool : RequestSlotPool?, buffer_bytesize : UInt32, *, @http1_shutdown : HTTP1Shutdown? = nil)
        RequestSlotPool.buffer_bytesize_within_range(buffer_bytesize)
        @buffer_bytesize = (pool = @pool) ? pool.buffer_bytesize : buffer_bytesize
      end

      # Checks the HTTP/1 processor at header commitment. HTTP/2 also uses
      # this buffer source and manages its own shutdown through GOAWAY.
      def http1_closing? : Bool
        shutdown = @http1_shutdown
        shutdown ? shutdown.requested? : false
      end

      # Binds a lease for *owner*, which is counted on it as its first
      # writer. Returns the lease and the generation it was bound under.
      def bind(owner : RequestSlotOwner) : {RequestSlotLease, UInt64}
        if pool = @pool
          if slot = pool.try_take
            generation = slot.bind?(owner)
            raise RequestSlotLease::StateError.new("Request slot #{slot.index} was on the free stack while bound") unless generation
            return {slot, generation}
          end
          lease = pool.fallback_lease
        else
          connection_lease = @connection_lease ||= HeapRequestSlotLease.new(@buffer_bytesize)
          if generation = connection_lease.bind?(owner)
            return {connection_lease, generation}
          end
          lease = HeapRequestSlotLease.new(@buffer_bytesize)
        end
        generation = lease.bind?(owner)
        raise RequestSlotLease::StateError.new("A fresh heap lease was not free") unless generation
        {lease, generation}
      end

      # Lets go of the connection's own lease and, when no response has it
      # bound, frees its buffer (`HeapRequestSlotLease#free_the_buffer_unless_bound`),
      # so a connection handed to an upgrade handler (a
      # WebSocket, which can stay open for hours) holds no response buffer
      # while it runs. `RequestLoop` calls it once the last response is
      # retired; a later `#bind` would make a fresh buffer.
      # :nodoc:
      def stop_holding_the_connection_lease : Nil
        connection_lease = @connection_lease
        @connection_lease = nil
        connection_lease.free_the_buffer_unless_bound if connection_lease
      end
    end

    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      # The output of one HTTP/1.1 response (`SlotResponse`), whose buffer is
      # a lease bound only while bytes are being written (design AC12,
      # sections 3.1 and 3.3).
      #
      # Every `#write`, `#write_byte`, `#flush` and `#close` is counted on
      # the lease for the whole call; the first counted call binds one.
      # `#retire` (at `#close`, and by `RequestLoop` at the end of every
      # request) releases the lease and closes the output for good: later
      # writes raise `IO::Error`, and a release while writes are in flight
      # leaves the lease quarantined until the last of them leaves.
      # :nodoc:
      class SlotOutput < HTTP::Server::Response::Output
        include RequestSlotCountedOutput

        # The body bytes the committed `Content-Length` still allows on the
        # wire (RFC 9112 §6.3 item 6), set when the headers commit; read only
        # while `SlotResponse#has_declared_length?`. That flag lives on the
        # response, since `UInt64::MAX` is also a legal length and a field
        # of its own here would take the output past ten granules
        # (decision 0041).
        @body_bytes_left : UInt64 = UInt64::MAX

        # The output takes its leases from its `SlotResponse`'s source; it
        # keeps no reference of its own, so it stays within ten 16-byte
        # granules of the collector's heap.
        def initialize(io : IO, source : RequestSlotSource)
          super(io)
          check_stdlib_internals
          @buffer_size = source.buffer_bytesize.to_i32
        end

        # Frees the buffer of the heap lease this output wrote on (a
        # pool miss's fallback lease with request slots on, or a fresh lease
        # with them off), so the retired output a WebSocket handler keeps
        # holds no buffer for the connection's life. A pool slot is left
        # alone: it is back in the pool. Returns whether it freed it; an output
        # that is still open, or quarantined, keeps its buffer.
        # `RequestLoop` calls it before it hands the connection to an upgrade
        # handler.
        def free_its_heap_buffer : Bool
          installed_lease = @lease.get
          return false unless installed_lease.is_a?(HeapRequestSlotLease)
          installed_lease.free_the_buffer_unless_bound
        end

        # Buffers a write exactly as large as the response buffer, made while
        # the buffer is empty and the headers are not committed, like any
        # smaller write. `IO::Buffered#write` hands such a write straight to
        # `#unbuffered_write`, which would commit chunked framing (or a body
        # the close ends, on HTTP/1.0) for a body that fits the buffer. The
        # edge is then the buffer's size however the handler splits its
        # writes: `buffer_bytesize` bytes get `Content-Length`, one byte more
        # gets chunks or the close (RFC 9112 §6.3).
        # collar: none, the output's write; slot_response_spec.cr "body framing at the response buffer size" drives `buffer_bytesize` bytes as one write and split three ways, and `buffer_bytesize + 1` as one write and split four ways, on HTTP/1.1 and HTTP/1.0, slots on and off, and a `buffer_bytesize` write after a flush, with `sync` and with `flush_on_newline`; response_content_length_spec.cr drives one past a declared length
        def write(slice : Bytes) : Nil
          return super unless slice.size == @buffer_size
          is_buffered = false
          counted do
            if @out_count == 0 && !sync? && !flush_on_newline? && !slot_response.headers_written?
              check_open
              slice.copy_to(out_buffer, slice.size)
              @out_count = slice.size
              is_buffered = true
            end
          end
          super unless is_buffered
        end

        # RFC 9112 §6.3. The status can change while the handler buffers data.
        # Commit the headers before dropping a body, ahead of chunk framing.
        private def unbuffered_write(slice : Bytes) : Nil
          return if slice.empty?
          # Crystal selects chunks before asking for the headers.
          response = slot_response
          response.headers.delete("Transfer-Encoding") if response.version == "HTTP/1.0"
          # RFC 9112 §6.1. Crystal chunks only an exact `chunked` value and
          # replaces any other coding with its own. Commit a handler's list
          # first, so its final coding decides the framing.
          ensure_headers_written if response.headers.has_key?("Transfer-Encoding")
          if response.commits_only_headers?
            ensure_headers_written
            return
          end
          # Crystal would select no chunking for a declared length, so commit
          # here and let that length bound this first write too.
          if !response.headers_written? && response.headers.has_key?("Content-Length") &&
             !response.headers.has_key?("Transfer-Encoding")
            ensure_headers_written
            return if response.commits_only_headers?
          end
          # Crystal checks the current header collection on every write.
          # A late field cannot change a length already sent on the wire.
          if response.headers_written? && !@chunked
            write_within_declared_length(slice)
            return
          end
          super
        rescue error : ResponseLengthExceeded
          raise error
        rescue error : IO::Error
          fail_header_write(error)
        rescue error : HTTP::Server::ClientError
          retire_failed_output
          raise error
        end

        # RFC 9112 §§6.3 and 9.3. Bytes past the committed length would be
        # read as the next response, so only the bytes up to it are sent and
        # flushed; the excess is dropped (buffered bytes included, so a
        # later close does not offer it again), the connection is marked to
        # close after this response, and the call raises. Without a declared
        # length every byte goes through; with one, each byte sent is
        # counted, so `#close` can tell a body that ended short of it.
        # collar: none, private, called only by #unbuffered_write; response_content_length_spec.cr drives n, n + 1, 0 + 1, one write past the buffer, and 5 of 18446744073709551615
        private def write_within_declared_length(slice : Bytes) : Nil
          unless slot_response.has_declared_length?
            @io.write(slice)
            return
          end
          left = @body_bytes_left
          size = slice.size.to_u64
          if size <= left
            @io.write(slice)
            @body_bytes_left = left - size
            return
          end
          @io.write(slice[0, left.to_i32]) unless left == 0_u64
          @body_bytes_left = 0_u64
          @out_count = 0
          slot_response.close_after_response
          @io.flush
          raise ResponseLengthExceeded.new((size - left).to_u32)
        end

        private def unbuffered_flush : Nil
          super
        rescue error : HTTP::Server::ClientError
          retire_failed_output
          raise error
        end

        # Ends the response: what is buffered goes out, then the final chunk
        # and its flush go directly to the transport. Raises
        # `ResponseLengthExceeded` when what is buffered passes the committed
        # `Content-Length`. A body that ended short of that length is the
        # last response on the connection (RFC 9112 §§6.3 and 9.6): every
        # byte written is sent, the connection closes after it, and this
        # raises `ResponseLengthShort` (decision 0041).
        # collar: none, reached through Response#close and RequestLoop's close_output; response_content_length_spec.cr drives exactly 10 of 10, 0 of 0, 9, 5 and 0 of 10, 5 of 18446744073709551615, HEAD, 304 and chunked bodies, and the server's own close of 5 of 10
        def close : Nil
          return if closed?
          if slot_response.version == "HTTP/1.0"
            # Let Crystal compute the buffered length under the same lock
            # that protects the final write, before it commits the headers.
            synchronize_calls do
              unless closed?
                slot_response.headers.delete("Transfer-Encoding")
                announce_close_for_a_buffered_body_off_its_length
                super
                refuse_short_body
              end
            end
          else
            announce_close_for_a_buffered_body_off_its_length
            super
            refuse_short_body
          end
        rescue error : ResponseLengthExceeded | ResponseLengthShort
          raise error # re-raised as is: the IO::Error clause below would turn it into a ClientError
        rescue error : IO::Error
          fail_header_write(error)
        end

        # RFC 9112 §9.6. While the whole body is still in the buffer, the
        # server knows before the head is written whether the body matches
        # the `Content-Length` the handler declared. A body short of it or
        # past it makes this the last response on the connection, and the
        # head says so with `Connection: close`. A head that
        # a flush already sent is final: `#refuse_short_body` and
        # `#write_within_declared_length` still close the connection after
        # it. A HEAD response, a 1xx, 204 or 304, and a body framed by a
        # transfer coding have no length to miss. A value that is not
        # 1*DIGIT within `UInt64` raises `InvalidContentLength` here, as
        # `SlotResponse#write_headers` would a moment later.
        # collar: none, private, called only by #close before the headers commit; response_content_length_spec.cr drives 9, 10 and 11 buffered bytes of 10, 5 and 15 of 10, 0 of 10, a flushed head, HEAD, 304, chunked with a length, and "5x"
        private def announce_close_for_a_buffered_body_off_its_length : Nil
          owner = slot_response
          return if owner.headers_written? || owner.discards_its_body? || owner.commits_only_headers?
          # RFC 9112 §6.2: on HTTP/1.1 a transfer coding replaces the length.
          return if owner.version != "HTTP/1.0" && owner.headers.has_key?("Transfer-Encoding")
          declared = InvalidContentLength.declared_length(owner.headers)
          owner.close_after_response if declared && declared != @out_count.to_u64
        end

        # Marks the connection to close after this response and raises
        # `ResponseLengthShort` when the committed `Content-Length` still
        # allows body bytes once the output has closed. The count goes to 0
        # first, so a second close does not raise again.
        # collar: none, private, called only by #close; the "just past the boundary" short-body cases of response_content_length_spec.cr assert its wire bytes, close and error at 1, 5, 10 and 18446744073709551610 bytes short
        private def refuse_short_body : Nil
          owner = slot_response
          missing = @body_bytes_left
          return unless owner.has_declared_length? && missing > 0_u64
          @body_bytes_left = 0_u64
          owner.close_after_response
          raise ResponseLengthShort.new(missing)
        end

        # Output#close has supplied the length by this point. A flush
        # reaches here before close, while the length can still be absent.
        # Records on the response whether the committed `Content-Length`
        # frames the body, apart from the bytes it allows here, since
        # `UInt64::MAX` is a legal length too.
        # collar: none, private, called by stdlib's output and #unbuffered_write; response_content_length_spec.cr drives a length committed by a flush and by close, and 18446744073709551615
        private def ensure_headers_written : Nil
          owner = slot_response
          return if owner.headers_written?
          owner.prepare_connection_header
          # RFC 9112 §7.1. With an empty body Crystal skips unbuffered_write,
          # so select the final chunk here while the headers are still current.
          unless owner.commits_only_headers? || owner.discards_its_body?
            @chunked = true if owner.chunks_its_body?
          end
          super
          declared = declared_body_length(owner)
          owner.record_declared_length(!declared.nil?)
          @body_bytes_left = declared || UInt64::MAX
        rescue error : IO::Error
          fail_header_write(error)
        end

        # The committed `Content-Length` when it frames the body on the wire,
        # else `nil`: a chunked or close-delimited body, a response to HEAD,
        # a 1xx, 204 or 304 sets no limit. `SlotResponse#write_headers` has
        # already refused a field that is not 1*DIGIT within `UInt64`, and
        # this reads it by the same rule (`InvalidContentLength.declared_length`);
        # `18446744073709551615` is a length like any other.
        # collar: none, private, called only by #ensure_headers_written after the headers commit; response_content_length_spec.cr drives 0, 3, 007, 10 and 18446744073709551615, HEAD, 304 and chunked, and the n + 1 cases the limit
        private def declared_body_length(owner : SlotResponse) : UInt64?
          return nil if @chunked || owner.discards_its_body? || owner.commits_only_headers?
          InvalidContentLength.declared_length(owner.headers)
        end

        # Ends both ordinary and upgrade writes at the last accepted byte.
        def fail_header_write(error : IO::Error) : NoReturn
          retire_failed_output
          raise HTTP::Server::ClientError.new("Error while writing data to the client", error)
        end

        # The counted call releases its quarantined lease on the way out.
        private def retire_failed_output : Nil
          owner = slot_response
          return if owner.retired?
          owner.cancel_handoff_and_close
          owner.retire
        end

        private def bind_lease : {RequestSlotLease, UInt64}
          slot_response.source.bind(self)
        end

        # The connection's, shared by its responses (see `OutputCallLock`).
        private def call_lock : OutputCallLock
          slot_response.source.call_lock
        end

        private def slot_response : SlotResponse
          owner_response = response
          unless owner_response.is_a?(SlotResponse)
            raise RequestSlotLease::StateError.new("A SlotOutput writes only for a SlotResponse")
          end
          owner_response
        end

        # Fails the build, naming what changed, when this Crystal's
        # `IO::Buffered` or `HTTP::Server::Response::Output` no longer has the
        # internals this output builds on (design section 3.2).
        private def check_stdlib_internals : Nil
          \{% begin %}
            \{% list_of_ivars = @type.instance_vars %}
            \{% for expected in [{"out_buffer", "Pointer(UInt8)"}, {"buffer_size", "Int32"}, {"out_count", "Int32"}, {"io", "IO"}, {"closed", "Bool"}, {"chunked", "Bool"}] %}
              \{% ivar = list_of_ivars.find { |var| var.name.stringify == expected[0] } %}
              \{% unless ivar && ivar.type.stringify == expected[1] %}
                \{% raise "Amber::Server::SlotOutput needs @#{expected[0].id} : #{expected[1].id} from IO::Buffered / HTTP::Server::Response::Output, which Crystal #{Crystal::VERSION} changed; request slots cannot be built on it" %}
              \{% end %}
            \{% end %}
            \{% for name in ["out_buffer", "unbuffered_write", "flush", "close"] %}
              \{% unless IO::Buffered.methods.any? { |method| method.name.stringify == name } %}
                \{% raise "Amber::Server::SlotOutput needs IO::Buffered##{name.id}, which Crystal #{Crystal::VERSION} no longer has" %}
              \{% end %}
            \{% end %}
          \{% end %}
        end
      end
    {% end %}

    # The IO a retired response and its output point at: every write raises
    # `IO::Error`, so nothing a kept response does reaches the connection
    # (design S4a).
    class RetiredIO < IO
      INSTANCE = new

      def read(slice : Bytes) : NoReturn
        raise IO::Error.new("Closed stream: the request this response belonged to has finished")
      end

      def write(slice : Bytes) : NoReturn
        raise IO::Error.new("Closed stream: the request this response belonged to has finished")
      end

      def closed? : Bool
        true
      end
    end
  end
end
