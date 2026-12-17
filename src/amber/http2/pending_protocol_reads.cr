require "./preface_detection"

module Amber::HTTP2
  # Owns the transport during the first read, before an HTTP/1 processor
  # or a live HTTP/2 connection can take responsibility for shutdown.
  private class PendingProtocolReads
    private CLOSED = "HTTP protocol selection has stopped"

    @lock = Mutex.new
    @input_by_id = {} of UInt64 => IO
    @closed = false

    # The number of transports still waiting for a protocol decision.
    def size : UInt32
      @lock.synchronize { @input_by_id.size.to_u32 }
    end

    # Selects a protocol while the listener is open. A read can return
    # buffered bytes after close. The release under the lock determines
    # whether shutdown or handoff won that race.
    def detect(io : IO, serves_h2c : Bool, preface_timeout : Time::Span) : PrefaceDetection
      key = io.object_id
      @lock.synchronize do
        raise IO::Error.new(CLOSED) if @closed
        @input_by_id[key] = io
      end

      stopped : Bool
      begin
        result = PrefaceDetection.detect(io, serves_h2c, preface_timeout)
      ensure
        stopped = @lock.synchronize do
          @input_by_id.delete(key)
          @closed
        end
      end
      raise IO::Error.new(CLOSED) if stopped
      result
    end

    # Stops admission and hands pending transports to the listener for
    # closure outside the lock. Each read releases its entry on return.
    def close(& : IO ->) : Nil
      list_of_inputs = @lock.synchronize do
        return if @closed
        @closed = true
        @input_by_id.values
      end
      list_of_inputs.each { |input| yield input }
    end
  end
end
