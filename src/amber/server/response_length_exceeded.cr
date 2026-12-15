module Amber
  class Server
    # Raised by the call that would carry response body bytes past a
    # committed `Content-Length` (RFC 9112 §6.3 item 6). The bytes up to the
    # declared length were sent; the excess was not. Over HTTP/1.1 the
    # connection closes after the response (RFC 9112 §9.6); over HTTP/2 the
    # stream is reset with INTERNAL_ERROR and the connection carries on
    # (RFC 9113 §8.1.1, decision 0020).
    class ResponseLengthExceeded < IO::Error
      # How many bytes past the declared length the refused call was carrying
      # to the connection. A call that only empties a buffer which already
      # held excess counts those buffered bytes, not the slice it was given.
      getter excess : UInt32

      # Names how many bytes past the declared length the call carried, and
      # what ended: the HTTP/2 stream when *resets_stream*, else the
      # connection after this response.
      # collar: none, raised only by SlotOutput and HTTP2::StreamResponse::StreamOutput; response_content_length_spec.cr and response_body_limits_spec.cr assert the message and excess at n + 1 and far past n
      def initialize(@excess : UInt32, *, resets_stream : Bool = false)
        unit = excess == 1_u32 ? "byte" : "bytes"
        ending = resets_stream ? "the HTTP/2 stream was reset" : "the connection closes after this response"
        super("Response body passed its declared Content-Length by #{excess} #{unit}; " \
              "the excess was not sent and #{ending}")
      end
    end
  end
end
