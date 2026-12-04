module Amber::HTTP2
  class Client
    # A response body coded with gzip, deflate (zlib) or Brotli, decoded as
    # it is read under the client's decode limits (Mica's
    # `HTTP_CLIENT_RESPONSE` by default). A malformed or oversized body
    # raises `DecodingError`.
    class DecodedBody < IO
      # Bytes read from the coded body at once after the decoded one ends.
      SKIP_BUFFER_BYTESIZE = 4_096

      getter? closed = false
      @has_ended = false

      # *closes_raw_body* says whether `close` closes the coded body too:
      # true over HTTP/2, where that releases the stream; false over
      # HTTP/1.1, where the connection skips what is left of it. At most
      # *max_trailing_bytesize* coded bytes may follow the end of the coded
      # stream.
      def initialize(@decoding_reader : IO, @raw_body : IO, @closes_raw_body : Bool, @max_trailing_bytesize : Int64)
      end

      def read(slice : Bytes) : Int32
        return 0 if @has_ended
        raise IO::Error.new("Closed stream") if @closed
        count = @decoding_reader.read(slice)
        if count == 0 && !slice.empty?
          @has_ended = true
          skip_rest_of_raw_body
        end
        count
      rescue error : MicaError
        close
        raise DecodingError.new("The response body could not be decoded: #{error.message}", cause: error)
      end

      def write(slice : Bytes) : NoReturn
        raise IO::Error.new("A decoded response body is read-only")
      end

      def close : Nil
        return if @closed
        @closed = true
        @raw_body.close if @closes_raw_body
      end

      # The coded body ends with the decoded one: reading it to its end
      # takes in the trailers of an HTTP/2 response. A server that sends
      # more than *max_trailing_bytesize* bytes after the coded stream is
      # cut off.
      private def skip_rest_of_raw_body : Nil
        buffer = Bytes.new(SKIP_BUFFER_BYTESIZE)
        skipped_bytesize = 0_i64
        while (count = @raw_body.read(buffer)) > 0
          skipped_bytesize += count
          if skipped_bytesize > @max_trailing_bytesize
            close
            raise DecodingError.new("More than #{@max_trailing_bytesize} bytes followed the coded response body")
          end
        end
      end
    end
  end
end
