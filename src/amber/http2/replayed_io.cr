module Amber::HTTP2
  # An IO that returns some bytes already read from a connection, then
  # reads the connection; writes go straight to it. It gives the HTTP/1.1
  # processor back the bytes `PrefaceDetection` read while deciding.
  class ReplayedIO < IO
    def initialize(@list_of_early_bytes : Bytes, @io : IO)
    end

    def read(slice : Bytes) : Int32
      return 0 if slice.empty?
      unless @list_of_early_bytes.empty?
        count = Math.min(slice.size, @list_of_early_bytes.size)
        slice.copy_from(@list_of_early_bytes.to_unsafe, count)
        @list_of_early_bytes += count
        return count
      end
      @io.read(slice)
    end

    def write(slice : Bytes) : Nil
      @io.write(slice)
    end

    def flush : Nil
      @io.flush
    end

    def close : Nil
      @io.close
    end

    def closed? : Bool
      @io.closed?
    end

    # The connection's read timeout, so the HTTP/1.1 processor can time
    # reads through this IO as it would on the socket itself.
    def read_timeout=(timeout : Time::Span?) : Nil
      io = @io
      io.read_timeout = timeout if io.responds_to?(:read_timeout=)
    end

    def write_timeout=(timeout : Time::Span?) : Nil
      io = @io
      io.write_timeout = timeout if io.responds_to?(:write_timeout=)
    end

    def remote_address : Socket::Address?
      io = @io
      io.remote_address if io.responds_to?(:remote_address)
    end

    def local_address : Socket::Address?
      io = @io
      io.local_address if io.responds_to?(:local_address)
    end
  end
end
