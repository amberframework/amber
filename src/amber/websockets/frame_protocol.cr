require "http/web_socket"

module Amber::WebSockets
  # Checks the wire header once per frame. Crystal resolves a continuation
  # to the original data opcode and splits large frames into several reads.
  # At the packet layer a new text frame and another read look identical.
  class FrameProtocol < ::HTTP::WebSocket::Protocol
    # A peer broke the frame grammar before any payload was dispatched.
    class FrameError < Exception
    end

    @expects_continuation = false

    # RFC 6455 sections 5.2, 5.4 and 5.5. Inspect the raw opcode while
    # retaining the standard library's masking and payload reader.
    # collar: none, the inherited Protocol#receive calls this once per frame (rfc6455_spec.cr)
    private def read_header : Opcode
      opcode = super
      first = @header[0]
      raise FrameError.new("Unexpected reserved WebSocket bits") unless first & 0x70_u8 == 0
      raise FrameError.new("Invalid WebSocket length") if @remaining > 0x7fff_ffff_ffff_ffff_u64

      if control?
        unless final? && @remaining <= 125
          raise FrameError.new("WebSocket control frames must be final and at most 125 bytes")
        end
      else
        continuation = first & 0x0f_u8 == 0
        if continuation != @expects_continuation
          raise FrameError.new("Unexpected WebSocket data opcode during message assembly")
        end
        @expects_continuation = !final?
      end
      opcode
    end
  end
end
