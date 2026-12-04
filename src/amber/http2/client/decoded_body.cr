module Amber::HTTP2
  class Client
    # A response body coded with gzip, deflate (zlib) or Brotli, decoded as
    # it is read under the `HTTP_CLIENT_RESPONSE` limits of Mica's
    # decoders. A malformed or oversized body raises `DecodingError`.
    class DecodedBody < IO
      getter? closed = false

      # *closes_raw_body* says whether `close` closes the coded body too:
      # true over HTTP/2, where that releases the stream; false over
      # HTTP/1.1, where the connection skips what is left of it.
      def initialize(@decoding_reader : IO, @raw_body : IO, @closes_raw_body : Bool)
      end

      def read(slice : Bytes) : Int32
        raise IO::Error.new("Closed stream") if @closed
        count = @decoding_reader.read(slice)
        # The coded body ends with the decoded one: reading it to its end
        # takes in the trailers of an HTTP/2 response.
        @raw_body.skip_to_end if count == 0 && !slice.empty?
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
    end
  end
end
