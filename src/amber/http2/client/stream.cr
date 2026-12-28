module Amber::HTTP2
  class Client
    # One request on a client `Connection`: what the server has sent on it
    # so far (the response's header block, body bytes, trailers) and how it
    # ended.
    #
    # A request's fiber waits in one place at a time, so an ordinary stream
    # has one wakeup for everything (the response, body bytes, the end of
    # the stream, flow-control window). A stream that carries a tunnel (a
    # WebSocket session) has a fiber waiting to receive while another
    # sends, and each must learn of its own event, so it gets a second
    # wakeup for sending. A wakeup is a token: one sent before the fiber
    # waits is kept, so none is lost, and a spurious one only makes the
    # fiber check again. A reset, a failed connection or the client's own
    # release wakes both.
    #
    # Every field is guarded by the connection's lock.
    class Stream
      # One shared declaration of how a read of an HTTP/2 response body or
      # WebSocket tunnel ends, and whether releasing the stream drops unread
      # body bytes. The running client (`Connection#read_body`,
      # `Connection#release`, `ResponseBody#read`, `Client#exec_with`) and the
      # in-memory state walk evaluate this same rule.
      module BodyReadRule
        # Outcome of a single read attempt from a stream's facts.
        enum Outcome : UInt8
          # Buffered body bytes are returned to the caller.
          Bytes
          # The response ended cleanly with no body bytes dropped unread.
          CleanEnd
          # No bytes wait yet and the stream is still live; the caller waits.
          Wait
          # The caller's `abandon` signal ended the request before its body finished.
          AbandonedError
          # The request timeout passed before the read completed.
          TimeoutError
          # The client released the stream before its body finished.
          StreamClosedError
          # The connection or stream failed before the server ended the response.
          ConnectionLostError
        end

        # Facts of a stream at the moment a read outcome is decided.
        struct Facts
          getter bytes_waiting : UInt32
          getter? has_dropped_body_bytes : Bool
          getter? has_response_ended : Bool
          getter? was_released : Bool
          getter? has_abandon_signal_fired : Bool
          getter time_left_of_request : Time::Span?
          getter? is_connection_over : Bool
          getter? carries_tunnel : Bool
          getter? has_stream_failure : Bool

          # Builds a snapshot of stream facts for `BodyReadRule.decide_read`.
          def initialize(
            @bytes_waiting : UInt32,
            @has_dropped_body_bytes : Bool,
            @has_response_ended : Bool,
            @was_released : Bool,
            @has_abandon_signal_fired : Bool,
            @time_left_of_request : Time::Span?,
            @is_connection_over : Bool,
            @carries_tunnel : Bool,
            @has_stream_failure : Bool = false,
          )
          end

          # Reports whether the request timeout has passed at this instant.
          # WebSocket tunnels have no request timeout, so this is always false
          # for a tunnel.
          def timeout_passed? : Bool
            return false if @carries_tunnel
            time_left = @time_left_of_request
            !time_left.nil? && time_left <= Time::Span.zero
          end
        end

        # Reports whether releasing a stream drops unread body bytes.
        #
        # A regular request drops unread bytes on release also after the
        # connection ended, so a later read sees the body was cut short. A
        # WebSocket tunnel keeps unread bytes once the connection is over, so a
        # session whose close could not be sent still reads arrived messages.
        def self.drops_unread_bytes_on_release?(is_connection_over : Bool, carries_tunnel : Bool) : Bool
          !(is_connection_over && carries_tunnel)
        end

        # Reports whether a read error becomes `AbandonedError` because the
        # caller's `abandon` signal fired on a request stream.
        def self.abandoned_outcome?(has_abandon_signal_fired : Bool, carries_tunnel : Bool) : Bool
          has_abandon_signal_fired && !carries_tunnel
        end

        # Decides the outcome of one read attempt from *facts*.
        def self.decide_read(facts : Facts) : Outcome
          if facts.bytes_waiting > 0_u32
            if facts.timeout_passed?
              return abandoned_outcome?(facts.has_abandon_signal_fired?, facts.carries_tunnel?) ? Outcome::AbandonedError : Outcome::TimeoutError
            end
            return Outcome::Bytes
          end

          if facts.has_response_ended? && !facts.has_dropped_body_bytes?
            return Outcome::CleanEnd
          end

          if facts.has_stream_failure?
            return abandoned_outcome?(facts.has_abandon_signal_fired?, facts.carries_tunnel?) ? Outcome::AbandonedError : Outcome::ConnectionLostError
          end

          if facts.was_released?
            return abandoned_outcome?(facts.has_abandon_signal_fired?, facts.carries_tunnel?) ? Outcome::AbandonedError : Outcome::StreamClosedError
          end

          if facts.timeout_passed?
            return abandoned_outcome?(facts.has_abandon_signal_fired?, facts.carries_tunnel?) ? Outcome::AbandonedError : Outcome::TimeoutError
          end

          Outcome::Wait
        end
      end

      getter id : Int32
      # The response's header block, once it has arrived.
      getter list_of_response_headers : Array(HPACK::Header)? = nil
      # The trailer block, once it has arrived.
      getter list_of_trailers : Array(HPACK::Header)? = nil
      # The code of the RST_STREAM that ended the stream, if one did.
      getter reset_code : ErrorCode? = nil
      getter reset_code_value : UInt32 = 0_u32
      # Why the stream cannot finish, when its connection failed.
      getter failure : Error? = nil
      # Whether the server ended the stream (END_STREAM).
      getter? has_ended = false
      # Whether the client released the stream (`Connection#release`).
      getter? was_released = false
      # Whether body bytes were dropped unread (`#discard`): a read then finds
      # none left, and what the caller read is not the whole body.
      getter? has_dropped_body_bytes = false

      @list_of_chunks = Deque(Bytes).new
      # Bytes of the first chunk already read.
      @first_chunk_offset = 0
      @wakeup = Channel(Nil).new(1)
      # The sender's own wakeup, on a stream that carries a tunnel.
      @send_wakeup : Channel(Nil)? = nil

      # A stream that *carries_tunnel* gets a second wakeup, for its sender.
      def initialize(@id : Int32, carries_tunnel : Bool = false)
        @send_wakeup = Channel(Nil).new(1) if carries_tunnel
      end

      # Whether the stream carries a tunnel (a WebSocket session).
      def carries_tunnel? : Bool
        !@send_wakeup.nil?
      end

      # Whether the server or the client reset the stream.
      def was_reset? : Bool
        !@reset_code.nil?
      end

      # Waits for a wakeup; returns false when *timeout* passes first.
      def wait_for_wakeup(timeout : Time::Span) : Bool
        select
        when @wakeup.receive
          true
        when timeout(timeout)
          false
        end
      end

      # Waits for flow-control window, a reset or a failed connection;
      # returns false when *time_limit* passes first.
      def wait_for_send_wakeup(time_limit : Time::Span) : Bool
        select
        when send_wakeup.receive
          true
        when timeout(time_limit)
          false
        end
      end

      # Wakes the fiber waiting for what the server sends, or leaves a token
      # for its next wait.
      def wake : Nil
        select
        when @wakeup.send(nil)
        else
        end
      end

      # Wakes the fiber waiting to send, or leaves a token for its next
      # wait.
      def wake_sender : Nil
        select
        when send_wakeup.send(nil)
        else
        end
      end

      # Wakes both fibers: the stream was reset, or its connection failed.
      def wake_all : Nil
        wake
        wake_sender
      end

      protected def accept_response(list_of_headers : Array(HPACK::Header)) : Nil
        @list_of_response_headers = list_of_headers
      end

      protected def accept_trailers(list_of_headers : Array(HPACK::Header)) : Nil
        @list_of_trailers = list_of_headers
      end

      protected def append(data : Bytes) : Nil
        @list_of_chunks << data unless data.empty?
      end

      protected def mark_ended : Nil
        @has_ended = true
      end

      protected def mark_reset(error_code : ErrorCode, error_code_value : UInt32) : Nil
        @reset_code = error_code
        @reset_code_value = error_code_value
      end

      protected def mark_released : Nil
        @was_released = true
      end

      protected def fail(error : Error) : Nil
        @failure ||= error
      end

      # Copies buffered body bytes into *slice*; returns how many.
      protected def take_into(slice : Bytes) : Int32
        copied = 0
        while copied < slice.size
          chunk = @list_of_chunks.first?
          break unless chunk
          available = chunk[@first_chunk_offset..]
          count = Math.min(available.size, slice.size - copied)
          slice[copied, count].copy_from(available[0, count])
          copied += count
          @first_chunk_offset += count
          if @first_chunk_offset == chunk.size
            @list_of_chunks.shift
            @first_chunk_offset = 0
          end
        end
        copied
      end

      # Drops every buffered body byte; returns how many there were.
      # collar: none, protected; Connection#release calls it and request_lifecycle_spec.cr covers empty, partial, full and post-close releases
      protected def discard : Int32
        bytesize = buffered_bytesize
        @list_of_chunks.clear
        @first_chunk_offset = 0
        @has_dropped_body_bytes = true if bytesize > 0_u32
        bytesize.to_i32
      end

      # Returns how many unread body bytes currently wait in the stream buffer.
      # collar: none, protected; Connection#read_body and Stream#discard call it and request_lifecycle_spec.cr exercises it across the walk
      protected def buffered_bytesize : UInt32
        (@list_of_chunks.sum(&.size) - @first_chunk_offset).to_u32
      end

      # Captures this stream's facts for `BodyReadRule.decide_read`.
      # collar: none, protected; Connection#read_body and the in-memory proof walk call it
      protected def read_facts(
        *,
        is_connection_over : Bool,
        bytes_waiting : UInt32 = buffered_bytesize,
        has_abandon_signal_fired : Bool = false,
        time_left_of_request : Time::Span? = nil,
      ) : BodyReadRule::Facts
        BodyReadRule::Facts.new(
          bytes_waiting: bytes_waiting,
          has_dropped_body_bytes: @has_dropped_body_bytes,
          has_response_ended: @has_ended,
          was_released: @was_released,
          has_abandon_signal_fired: has_abandon_signal_fired,
          time_left_of_request: time_left_of_request,
          is_connection_over: is_connection_over,
          carries_tunnel: carries_tunnel?,
          has_stream_failure: was_reset? || !@failure.nil?,
        )
      end

      # Whether body bytes wait to be read.
      protected def has_buffered_body? : Bool
        !@list_of_chunks.empty?
      end

      # The wakeup a sender waits on: its own on a stream that carries a
      # tunnel, the stream's one wakeup otherwise.
      private def send_wakeup : Channel(Nil)
        @send_wakeup || @wakeup
      end
    end
  end
end
