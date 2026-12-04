module Amber::HTTP2
  class Client
    # The body of one HTTP/2 response, as the caller reads it
    # (`response.body_io` in the block forms of `Client`).
    #
    # The connection's reader fiber hands each DATA frame's bytes to the
    # stream; a read takes them in order, credits them back to the server
    # (WINDOW_UPDATE), and waits up to the read timeout while none have
    # arrived. A caller that reads slowly holds the server back by flow
    # control, so at most the stream's window is ever buffered.
    #
    # At the end of the body the trailer fields, if any, join the
    # response's headers. Closing the body before its end resets the
    # stream with CANCEL.
    class ResponseBody < IO
      getter? closed = false
      # Set once the body was read to its end.
      @has_finished = false

      def initialize(@connection : Connection, @stream : Stream, @headers : ::HTTP::Headers, @read_timeout : Time::Span)
      end

      def read(slice : Bytes) : Int32
        return 0 if @has_finished
        raise IO::Error.new("Closed stream") if @closed
        return 0 if slice.empty?
        loop do
          count = begin
            @connection.read_body(@stream, slice)
          rescue error : Error
            close
            raise error
          end
          if count
            finish if count == 0
            return count
          end
          unless @stream.wait_for_wakeup(@read_timeout)
            close
            raise TimeoutError.new("No HTTP/2 response bytes arrived on stream #{@stream.id} within #{@read_timeout}")
          end
        end
      end

      def write(slice : Bytes) : NoReturn
        raise IO::Error.new("An HTTP/2 response body is read-only")
      end

      def close : Nil
        return if @closed
        @closed = true
        @connection.release(@stream)
      end

      # Adds the trailer fields to the response's headers and releases the
      # stream.
      private def finish : Nil
        return if @closed
        @has_finished = true
        if list_of_trailers = @stream.list_of_trailers
          Client.add_fields(@headers, list_of_trailers)
        end
        close
      end
    end
  end
end
