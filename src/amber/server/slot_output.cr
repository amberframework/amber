require "http/server"
require "./http1_shutdown"
require "./request_slot_pool"
require "./request_slot_counted_output"
require "./output_call_lock"
require "./response_length_exceeded"
require "./invalid_content_length"

module Amber
  class Server
    # Where one HTTP/1.1 connection's responses get their buffers: a slot of
    # the server's `RequestSlotPool` (a fresh heap lease, counted as a slot
    # miss, when the pool is empty), or, with request slots off, the one
    # heap lease the connection rebinds for each request (a fresh one in the
    # rare case it is still bound).
    class RequestSlotSource
      getter buffer_bytesize : Int32
      # With request slots off, the connection's own buffer, made at its
      # first response.
      getter connection_lease : HeapRequestSlotLease?
      # The call lock the connection's response outputs share (see
      # `OutputCallLock`).
      getter call_lock = OutputCallLock.new

      # Sets up one connection's buffer source and its optional HTTP/1 shutdown signal.
      def initialize(@pool : RequestSlotPool?, buffer_bytesize : Int32, *, @http1_shutdown : HTTP1Shutdown? = nil)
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
        # wire (RFC 9112 §6.3 item 6), set when the headers commit.
        # `UInt64::MAX` means no declared length limits the body (chunked,
        # close-delimited, bodyless or HEAD); a nilable field would take the
        # output past ten granules.
        @body_bytes_left : UInt64 = UInt64::MAX

        # The output takes its leases from its `SlotResponse`'s source; it
        # keeps no reference of its own, so it stays within ten 16-byte
        # granules of the collector's heap.
        def initialize(io : IO, source : RequestSlotSource)
          super(io)
          check_stdlib_internals
          @buffer_size = source.buffer_bytesize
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
        # close after this response, and the call raises.
        private def write_within_declared_length(slice : Bytes) : Nil
          left = @body_bytes_left
          size = slice.size.to_u64
          if size <= left
            @io.write(slice)
            @body_bytes_left = left - size unless left == UInt64::MAX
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

        # The final chunk and its flush go directly to the transport.
        def close : Nil
          return if closed?
          if slot_response.version == "HTTP/1.0"
            # Let Crystal compute the buffered length under the same lock
            # that protects the final write, before it commits the headers.
            synchronize_calls do
              unless closed?
                slot_response.headers.delete("Transfer-Encoding")
                super
              end
            end
          else
            super
          end
        rescue error : ResponseLengthExceeded
          raise error
        rescue error : IO::Error
          fail_header_write(error)
        end

        # Output#close has supplied the length by this point. A flush
        # reaches here before close, while the length can still be absent.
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
          @body_bytes_left = declared_body_length(owner)
        rescue error : IO::Error
          fail_header_write(error)
        end

        # The committed `Content-Length` when it frames the body on the wire,
        # else `UInt64::MAX` (no limit). `SlotResponse#write_headers` has
        # already refused a field that is not 1*DIGIT within `UInt64`, and
        # this reads it by the same rule (`InvalidContentLength.declared_length`).
        # collar: none, private, called only by #ensure_headers_written after the headers commit; the "at the boundary" cases of response_content_length_spec.cr drive 0, 007 and 18446744073709551615, and the n + 1 cases the limit
        private def declared_body_length(owner : SlotResponse) : UInt64
          return UInt64::MAX if @chunked || owner.discards_its_body? || owner.commits_only_headers?
          InvalidContentLength.declared_length(owner.headers) || UInt64::MAX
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
