module Amber::HTTP2
  class Client
    # The body of one HTTP/2 response, as the caller reads it
    # (`response.body_io` in the block forms of `Client`).
    #
    # The connection's reader fiber hands each DATA frame's bytes to the
    # stream; a read takes them in order, credits them back to the server
    # (WINDOW_UPDATE), and waits while none have arrived, as long as the
    # request's clock allows (the body read timeout, and the request
    # timeout when one is set). A caller that reads slowly holds the server back by flow
    # control, so at most the stream's window is ever buffered.
    #
    # A request that ends before its body was read raises on the next read,
    # also when every byte had already arrived: `StreamClosedError` once it
    # was abandoned, which `Client#exec` turns into `AbandonedError`, and
    # `TimeoutError` once its request timeout has passed. A body with no
    # bytes left to read ends cleanly.
    #
    # At the end of the body the trailer fields, if any, join the
    # response's headers. Closing the body before its end resets the
    # stream with CANCEL.
    class ResponseBody < IO
      getter? closed = false
      # Set once the body was read to its end.
      @has_finished = false

      def initialize(@connection : Connection, @stream : Stream, @headers : ::HTTP::Headers, @clock : RequestClock)
      end

      def read(slice : Bytes) : Int32
        return 0 if @has_finished
        raise IO::Error.new("Closed stream") if @closed
        return 0 if slice.empty?
        loop do
          count = begin
            @connection.read_body(@stream, slice)
          rescue error : Client::Error
            close
            raise error
          end
          if count
            outcome = Stream::BodyReadRule.decide_read(
              Stream::BodyReadRule::Facts.new(
                bytes_waiting: count.to_u32,
                has_dropped_body_bytes: false,
                has_response_ended: count == 0,
                was_released: false,
                has_abandon_signal_fired: false,
                time_left_of_request: @clock.time_left_of_request,
                is_connection_over: false,
                carries_tunnel: false,
              )
            )
            if outcome.timeout_error?
              close
              raise @clock.timeout_error("The HTTP/2 response body on stream #{@stream.id} was not read in time", RequestClock::Phase::ReadingBody)
            end
            finish if outcome.clean_end?
            return count
          end
          unless @stream.wait_for_wakeup(@clock.next_wait(RequestClock::Phase::ReadingBody))
            close
            raise @clock.timeout_error("No HTTP/2 response bytes arrived on stream #{@stream.id}", RequestClock::Phase::ReadingBody)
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
