module Amber::HTTP2
  # :nodoc:
  #
  # The right to write one HTTP/2 connection's socket, which one fiber holds
  # at a time, and the send credit with which the connection's lone tunnel
  # (a WebSocket) takes that right without the connection's lock.
  #
  # `ServeConnection` and its `StreamTunnel` share it. A message sent on
  # credit (`StreamTunnel#write_message`) touches the tunnel, this object
  # (32 bytes) and the socket, and nothing else of the connection: with
  # hundreds of connections, each object a message touches is a cache miss.
  #
  # Everything is one atomic word:
  #
  # | Bits | Content |
  # |---|---|
  # | 0 | a fiber holds the right (`HELD`) |
  # | 1 | a writer is asked for: frames or a close wait (`WRITER_ASKED`) |
  # | 2-31 | the send credit left, in bytes |
  # | 32-63 | the id of the stream the credit belongs to |
  #
  # So each step is one atomic operation, and any two of them happen one
  # after the other:
  #
  # - `#take_on_credit` takes the right and spends the credit together, for
  #   the stream the credit belongs to only. `#take_back_credit`, from any
  #   thread, therefore comes before a frame, which is then not sent on
  #   credit, or after it: the frame's bytes are spent, its sender holds the
  #   right, and whatever is queued next reaches the socket behind it.
  # - `#give_up` gives up the right and reads whether a writer was asked for
  #   together, and `#take_or_ask` takes the right or asks together. So the
  #   fiber that asks gets the right, or the holder sees that it asked.
  #
  # Credit is lent and taken back only under the connection's lock. While
  # none is lent, the right is taken only under that lock, so a fiber that
  # holds the lock and took the credit back may look (`#held?`) and then
  # take.
  class SocketWriteRight
    # The most credit lent at once. A peer may not set
    # SETTINGS_MAX_FRAME_SIZE below it (RFC 9113 section 6.5.2), so any
    # message that fits the credit fits one DATA frame. It fits a `UInt16`,
    # so no credit lent can reach the stream's bits.
    MOST_CREDIT_BYTESIZE = ::Mica::HTTP2::DEFAULT_MAX_FRAME_SIZE

    private HELD         = 1_u64
    private WRITER_ASKED = 2_u64
    private FLAGS        = HELD | WRITER_ASKED
    private CREDIT_SHIFT =  2
    private STREAM_SHIFT = 32

    @state = Atomic(UInt64).new(0_u64)

    def initialize(@socket : IO)
    end

    # Returns `true` while a fiber holds the right.
    def held? : Bool
      @state.get & HELD != 0
    end

    # Returns `true` while a writer is asked for.
    def writer_asked? : Bool
      @state.get & WRITER_ASKED != 0
    end

    # Takes the right to send one DATA frame of *data_bytesize* payload bytes
    # on *stream_id*, and spends that much credit. Returns `false`, having
    # changed nothing, when the credit lent to that stream is smaller, a
    # fiber holds the right, or a writer is asked for. Takes no lock and
    # never waits.
    # collar: none, internal to the HTTP/2 connection; socket_write_right_spec.cr drives it directly and raced on four threads
    def take_on_credit(stream_id : Int32, data_bytesize : UInt32) : Bool
      state = @state.get(:relaxed)
      loop do
        return false if state & FLAGS != 0 || state >> STREAM_SHIFT != stream_id
        return false if (state & UInt32::MAX) >> CREDIT_SHIFT < data_bytesize
        state, has_taken = @state.compare_and_set(state, (state - (data_bytesize.to_u64 << CREDIT_SHIFT)) | HELD)
        return true if has_taken
      end
    end

    # Takes the right and returns `true`, or, while another fiber holds it,
    # asks that fiber for a writer and returns `false`. Runs under the
    # connection's lock.
    # collar: none, internal to the HTTP/2 connection; socket_write_right_spec.cr drives it directly and raced on four threads
    def take_or_ask : Bool
      return false if @state.or(FLAGS) & HELD != 0
      # Only a fiber with the lock asks, so this forgets no one's request.
      @state.and(~WRITER_ASKED)
      true
    end

    # Takes the right, which the caller saw free (`#held?`) once no credit
    # was lent, and forgets a request for a writer: the caller saw nothing
    # queued. Runs under the connection's lock.
    def take_for_direct_send : Nil
      @state.set(HELD)
    end

    # Has the holder of the right write what is queued once it gives the
    # right up. Runs under the connection's lock.
    def ask_for_writer : Nil
      @state.or(WRITER_ASKED)
    end

    # Gives up the right, without the lock, and returns whether a writer
    # was asked for meanwhile: the caller must then write what is queued
    # (`ServeConnection#write_outbound`).
    def give_up : Bool
      @state.and(~HELD) & WRITER_ASKED != 0
    end

    # Gives up the right and forgets a request for a writer: the caller, a
    # writer under the connection's lock, saw that nothing is left to write.
    def give_up_with_nothing_to_write : Nil
      @state.and(~FLAGS)
    end

    # Gives up the right after a write that failed and takes back the credit
    # lent (see `#take_back_credit`), in one step: a message sent on credit
    # in between would follow a frame cut short. Runs under the connection's
    # lock, in the fiber that holds the right, which closes the connection.
    def give_up_and_take_back_credit : {Int32, UInt16}
      split_credit(@state.swap(0_u64))
    end

    # Lends *bytesize* bytes of send credit, at most `MOST_CREDIT_BYTESIZE`,
    # to *stream_id*. The caller reserved them in the core, and no credit is
    # lent. Runs under the connection's lock.
    def lend_credit(stream_id : Int32, bytesize : UInt16) : Nil
      @state.or((stream_id.to_u64 << STREAM_SHIFT) | (bytesize.to_u64 << CREDIT_SHIFT))
    end

    # Takes back the credit lent, so that no frame is sent on it from now
    # on, and returns the stream it was lent to and the bytes it did not
    # use. Runs under the connection's lock.
    # collar: none, internal to the HTTP/2 connection; socket_write_right_spec.cr drives it directly and raced on four threads
    def take_back_credit : {Int32, UInt16}
      # Credit is lent under the lock the caller holds: none seen is none.
      return {0, 0_u16} if @state.get(:relaxed) <= FLAGS
      split_credit(@state.and(FLAGS))
    end

    # Returns the stream id and the credit in *state*.
    private def split_credit(state : UInt64) : {Int32, UInt16}
      {(state >> STREAM_SHIFT).to_i32, ((state & UInt32::MAX) >> CREDIT_SHIFT).to_u16}
    end

    # Writes *head*, then *payload*, and flushes once (on TLS, one record
    # and one socket write). The caller holds the right.
    # collar: none, internal to the HTTP/2 connection; tunnel_send_credit_spec.cr drives it, its timeout and its failure
    def write(head : Bytes, payload : Bytes) : Nil
      socket = @socket
      socket.write(head)
      socket.write(payload) unless payload.empty?
      socket.flush
    end
  end
end
