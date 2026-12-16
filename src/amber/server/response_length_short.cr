module Amber
  class Server
    # Raised by the `close` of a response whose body ended before the
    # `Content-Length` it committed. Every body byte the handler wrote was
    # sent. Over HTTP/1.x the connection closes after the response, so the
    # client sees the body end early instead of reading the next response
    # into it (RFC 9112 §§6.3 and 9.6, decision 0041). Over HTTP/2 the
    # stream was reset with INTERNAL_ERROR in place of END_STREAM (RFC 9113
    # §8.1.1, decision 0035). A response to HEAD, a 1xx, 204 or 304, and a
    # chunked or close-delimited body are never short.
    class ResponseLengthShort < IO::Error
      # How many bytes short of the declared length the body ended.
      getter missing : UInt64

      # Names how many bytes short of the declared length the body ended,
      # and what ended: the HTTP/2 stream when *resets_stream*, else the
      # connection after this response.
      # collar: none, raised only by SlotOutput and HTTP2::StreamResponse::StreamOutput; the "just past the boundary" cases of response_content_length_spec.cr and response_body_limits_spec.cr assert the message and missing at 1, 5 and 10 bytes short
      def initialize(@missing : UInt64, *, resets_stream : Bool = false)
        unit = missing == 1_u64 ? "byte" : "bytes"
        ending = resets_stream ? "the HTTP/2 stream was reset" : "the connection closes after this response"
        super("Response body ended #{missing} #{unit} short of its declared Content-Length; #{ending}")
      end
    end
  end
end
