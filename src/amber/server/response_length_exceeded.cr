module Amber
  class Server
    # Raised by the call that would carry response body bytes past a
    # committed `Content-Length` (RFC 9112 §6.3 item 6). The bytes up to the
    # declared length were sent; the excess was not, and the connection
    # closes after the response (RFC 9112 §9.6).
    class ResponseLengthExceeded < IO::Error
      # How many bytes past the declared length the refused call was carrying
      # to the connection. A call that only empties a buffer which already
      # held excess counts those buffered bytes, not the slice it was given.
      getter excess : UInt32

      # Names how many bytes past the declared length the call carried.
      # collar: none, raised only by SlotOutput; response_content_length_spec.cr asserts the message and excess at n + 1 and at 70,000 over
      def initialize(@excess : UInt32)
        unit = excess == 1_u32 ? "byte" : "bytes"
        super("Response body passed its declared Content-Length by #{excess} #{unit}; " \
              "the excess was not sent and the connection closes after this response")
      end
    end
  end
end
