require "./frame_protocol"

module Amber
  module WebSockets
    # A WebSocket protocol reader that caps how many bytes one message may
    # accumulate while its frames and fragments arrive.
    #
    # Crystal's `HTTP::WebSocket` reads each frame in 4 KiB blocks and joins
    # fragments into one message. This reader counts the payload bytes of
    # the data message being assembled (text, binary, and continuation
    # frames) and, separately, of a control frame, as each block arrives.
    # When a count passes *max_message_bytes* it sends a close frame with
    # code 1009 (message too big) and stops reading, so an oversized message
    # is never assembled.
    class BoundedProtocol < FrameProtocol
      Log = ::Log.for(self)

      getter max_message_bytes : UInt32

      @data_message_bytes = 0_u32
      @control_frame_bytes = 0_u32

      def initialize(io : IO, @max_message_bytes : UInt32, sync_close : Bool = true)
        super(io, sync_close: sync_close)
      end

      # Neither count ever passes *max_message_bytes*, so no subtraction from it
      # goes below 0.
      #
      # Reject the declared size before waiting for the first payload byte.
      # collar: none, the inherited Protocol#receive calls this once per frame (rfc6455_spec.cr)
      private def read_header : Opcode
        opcode = super
        reject_oversized_message if !control? && @remaining > @max_message_bytes - @data_message_bytes
        opcode
      end

      def receive(buffer : Bytes) : HTTP::WebSocket::Protocol::PacketInfo
        info = super
        opcode = info.opcode

        if opcode.ping? || opcode.pong? || opcode.close?
          reject_oversized_message if info.size > @max_message_bytes - @control_frame_bytes
          @control_frame_bytes = info.final ? 0_u32 : @control_frame_bytes + info.size
        else
          reject_oversized_message if info.size > @max_message_bytes - @data_message_bytes
          @data_message_bytes = info.final ? 0_u32 : @data_message_bytes + info.size
        end
        info
      end

      # Sends one frame, as `HTTP::WebSocket::Protocol#send` does. Over an
      # HTTP/2 tunnel (`Amber::HTTP2::StreamTunnel`), a flushed server frame
      # goes to the tunnel whole, its header and its payload in one call
      # (`StreamTunnel#write_message`), so the connection can write it to
      # the socket as one DATA frame without copying the payload. On any
      # other IO, unflushed and masked (client) frames are written as the
      # standard library writes them.
      def send(data : Bytes, opcode : HTTP::WebSocket::Protocol::Opcode,
               flags : HTTP::WebSocket::Protocol::Flags = HTTP::WebSocket::Protocol::Flags::FINAL,
               flush : Bool = true) : Nil
        if opcode.ping? || opcode.pong? || opcode.close?
          unless flags == HTTP::WebSocket::Protocol::Flags::FINAL && data.size <= 125
            raise ArgumentError.new("WebSocket control frames must be final and at most 125 bytes")
          end
        end
        io = @io
        return super unless flush && !@masked && io.is_a?(Amber::HTTP2::StreamTunnel)
        head = uninitialized StaticArray(UInt8, 10)
        head[0] = flags.value | opcode.value
        payload_bytesize = data.size
        head_bytesize = if payload_bytesize <= 125
                          head[1] = payload_bytesize.to_u8
                          2
                        elsif payload_bytesize <= UInt16::MAX
                          head[1] = 126_u8
                          IO::ByteFormat::NetworkEndian.encode(payload_bytesize.to_u16, head.to_slice[2, 2])
                          4
                        else
                          head[1] = 127_u8
                          IO::ByteFormat::NetworkEndian.encode(payload_bytesize.to_u64, head.to_slice[2, 8])
                          10
                        end
        io.write_message(head.to_slice[0, head_bytesize], data)
      end

      # Sends a close frame, as `HTTP::WebSocket::Protocol#close` does. When
      # the frame cannot be written, the wire is dead: this closes the wire
      # itself, even though the server owns it (`sync_close: false`), so the
      # fiber reading it and its file descriptor are released at once, and
      # re-raises the write error (an error from closing the wire is logged,
      # so the write error stays the cause). Without this,
      # `HTTP::WebSocket#close` marks the socket closed while the wire stays
      # open.
      #
      # The wire errors are `IO::Error`, plus `Beryl::TLS::Error` in an
      # app that requires `amber/tls`, as in `ClientSocket#beat`; the macro is
      # expanded when this method is instantiated, after every file is
      # required.
      def close(code : HTTP::WebSocket::CloseCode? = nil, message = nil) : Nil
        super
      rescue invalid_frame : ArgumentError
        raise invalid_frame
      rescue write_error
        {% begin %}
          {% wire_errors = Amber::TLS.has_constant?(:Backend) ? "IO::Error | ::Beryl::TLS::Error".id : "IO::Error".id %}
          begin
            @io.close
          rescue close_error : {{wire_errors}}
            Log.debug(exception: close_error) { "Closing the wire after a failed close frame also failed" }
          end
        {% end %}
        raise write_error
      end

      private def reject_oversized_message : NoReturn
        close(HTTP::WebSocket::CloseCode::MessageTooBig, "Message exceeds #{@max_message_bytes} bytes")
        raise IO::Error.new("WebSocket message exceeds #{@max_message_bytes} bytes")
      end
    end
  end
end
