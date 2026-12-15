module Amber
  class Server
    # Raised by the `close` of an HTTP/2 response whose body ended before
    # the `content-length` its HEADERS committed (RFC 9113 §8.1.1: DATA that
    # does not add up to the content-length makes the response malformed).
    # Every body byte the handler wrote was sent, without END_STREAM, and
    # the stream was reset with INTERNAL_ERROR, so the client learns the
    # response failed instead of taking a short body as complete
    # (decision 0035). A response to HEAD, and a 204 or 304, sends no body
    # and is never short.
    class ResponseLengthShort < IO::Error
      # How many bytes short of the declared length the body ended.
      getter missing : UInt64

      # Names how many bytes short of the declared length the body ended.
      # collar: none, raised only by HTTP2::StreamResponse::StreamOutput; the "just past the boundary" cases of response_body_limits_spec.cr assert the message and missing at 1, 5 and 10 bytes short
      def initialize(@missing : UInt64)
        unit = missing == 1_u64 ? "byte" : "bytes"
        super("Response body ended #{missing} #{unit} short of its declared Content-Length; " \
              "the HTTP/2 stream was reset")
      end
    end
  end
end
