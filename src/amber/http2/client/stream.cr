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
      protected def discard : Int32
        bytesize = @list_of_chunks.sum(&.size) - @first_chunk_offset
        @list_of_chunks.clear
        @first_chunk_offset = 0
        @has_dropped_body_bytes = true if bytesize > 0
        bytesize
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
