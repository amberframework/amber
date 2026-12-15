module Amber
  module WebSockets
    # The WebSocket connection Amber hands each `ClientSocket`: Crystal's
    # `HTTP::WebSocket`, plus a text path that allocates nothing per message.
    #
    # - `#on_text_bytes` receives each text message as a view of the
    #   connection's own message buffer, which is reused for every message,
    #   instead of a new `String`. The view is valid only during the call;
    #   copy what must outlive it.
    # - `#send_text` sends bytes as one text frame, so a message encoded once
    #   can be written to every recipient as the same bytes.
    #
    # Each connection keeps a 4 KiB frame buffer and a message buffer that
    # grows to the largest message it has received (at most
    # `params.max_websocket_message_bytes`, which `BoundedProtocol` enforces).
    #
    # ```
    # connection.on_text_bytes do |payload|
    #   room.relay(payload) # payload is reused once this block returns
    # end
    # connection.send_text(encoded_once)
    # ```
    class Connection < HTTP::WebSocket
      Log = ::Log.for(self)

      @on_text_bytes : Proc(Bytes, Nil)?
      # The opcode of a message whose later fragments are still to come.
      @fragmented_opcode : Protocol::Opcode? = nil

      # Called with each text message's bytes. A handler set with
      # `#on_message` as well still gets each message as a String.
      def on_text_bytes(&@on_text_bytes : Bytes ->) : Nil
      end

      # Sends *payload*, which must be UTF-8, as one text frame.
      def send_text(payload : Bytes) : Nil
        check_open
        @ws.send(payload, Protocol::Opcode::TEXT)
      end

      # Rejects an oversized reason before HTTP::WebSocket marks this socket
      # closed. Match the inherited HTTP::WebSocket#close integer boundary
      # so a signed literal or wider input cannot bypass validation through
      # the parent's overload. Only UInt16 reaches the wire-code predicate.
      # RFC 6455 section 5.5.1 reserves the first two bytes for the code.
      def close(code : CloseCode | Int? = nil, message : String? = nil) : Nil
        return if closed?
        if message && message.bytesize > 123_u8
          raise ArgumentError.new("WebSocket control frames must be final and at most 125 bytes")
        end
        return super(nil, message) unless code
        value = code.is_a?(CloseCode) ? code.value : code
        unless 1000_u16 <= value <= 4999_u16 && Connection.valid_close_code?(value.to_u16)
          raise ArgumentError.new("Invalid WebSocket close code #{value}")
        end
        wire_code = value.to_u16
        super(CloseCode.new(wire_code.to_i32), message)
      end

      # The close codes a peer may send (RFC 6455 section 7.4): the codes
      # section 7.4.1 defines for an endpoint to send, the registered codes
      # 1012 to 1014 (section 11.7), and the codes 3000 to 4999 left to
      # libraries and applications (section 7.4.2). 1004 is reserved, and
      # 1005, 1006 and 1015 must never appear in a close frame.
      VALID_CLOSE_CODE_RANGES = {1000..1003, 1007..1014, 3000..4999}

      # Whether *code*, read from a peer's close frame, is one a peer may send.
      def self.valid_close_code?(code : UInt16) : Bool
        VALID_CLOSE_CODE_RANGES.any?(&.includes?(code))
      end

      # Reads messages until the connection closes, as `HTTP::WebSocket#run`
      # does; text messages go to `#on_text_bytes` when it is set, and to
      # `#on_message` as a String. Framing violations close with 1002 and
      # invalid UTF-8 closes with 1007. Both paths call `#on_close`.
      def run : Nil
        loop do
          break unless receive_and_dispatch
        end
      end

      # One frame, handled as `HTTP::WebSocket#receive?` handles it, except
      # that a complete text message is handed over as a view of
      # `@current_message`, and a close frame is read from the frame buffer.
      # Returns false once the connection is closed.
      #
      # This mirrors stdlib `HTTP::WebSocket#receive?` (src/http/web_socket.cr)
      # and reads its private state (`@ws`, `@buffer`, `@current_message`, the
      # `@on_*` handlers, `@closed`, `do_ping`, `do_close`). It was checked
      # against Crystal 1.20.0, 1.22.1 and crystal-alpha 1.22.3 (the CI
      # matrix); re-diff it against `receive?` on every Crystal upgrade.
      private def receive_and_dispatch : Bool
        begin
          frame_info = @ws.receive(@buffer)
        rescue error : FrameProtocol::FrameError
          Log.debug(exception: error) { "Invalid WebSocket frame" }
          close_for_protocol_error
          return false
        rescue read_error
          # As `HTTP::WebSocket#receive?`: a failed read ends the connection.
          Log.debug(exception: read_error) { "WebSocket read failed; closing the connection" }
          @on_close.try &.call(CloseCode::AbnormalClosure, "")
          @closed = true
          return false
        end

        case frame_info.opcode
        in .ping?, .pong?
          unless frame_info.final
            close_for_protocol_error
            return false
          end
          control_message = String.new(@buffer[0, frame_info.size])
          if frame_info.opcode.ping?
            do_ping(control_message)
          else
            @on_pong.try &.call(control_message)
          end
        in .text?, .binary?
          unless @fragmented_opcode.in?(nil, frame_info.opcode)
            close_for_protocol_error
            return false
          end
          @current_message.write @buffer[0, frame_info.size]
          unless frame_info.final
            @fragmented_opcode = frame_info.opcode
            return true
          end
          if frame_info.opcode.text?
            # A code point may span frames. Validate the assembled bytes once
            # before either text callback sees them (RFC 6455 section 8.1).
            unless Unicode.valid?(@current_message.to_slice)
              close_for_protocol_error(CloseCode::InvalidFramePayloadData)
              return false
            end
            @on_text_bytes.try &.call(@current_message.to_slice)
            # A handler set with `#on_message` still gets its String.
            @on_message.try &.call(String.new(@current_message.to_slice))
          else
            @on_binary.try &.call(@current_message.to_slice.clone)
          end
          @current_message.clear
          @fragmented_opcode = nil
        in .close?
          # A control frame is never fragmented (RFC 6455 section 5.5), and its
          # payload is read from the frame buffer, as ping and pong are, so a
          # close that arrives between the fragments of a text message gives its
          # own code and reason, not the partial text.
          unless frame_info.final
            close_for_protocol_error
            return false
          end
          # A close body is empty, or a 2-byte code and an optional reason
          # (RFC 6455 section 5.5.1); a 1-byte body or a code a peer may not
          # send is a protocol error.
          close_payload = @buffer[0, frame_info.size]
          if close_payload.empty?
            code = CloseCode::NoStatusReceived
            close_message = ""
          else
            received_code = close_payload.size >= 2 ? IO::ByteFormat::NetworkEndian.decode(UInt16, close_payload) : nil
            unless received_code && Connection.valid_close_code?(received_code)
              Log.debug { "WebSocket close frame with an invalid code #{received_code.inspect}; closing with 1002" }
              close_for_protocol_error
              @current_message.clear
              return false
            end
            code = CloseCode.new(received_code.to_i)
            close_message = String.new(close_payload + 2)
            unless close_message.valid_encoding?
              close_for_protocol_error(CloseCode::InvalidFramePayloadData)
              return false
            end
          end
          do_close(code, close_message)
          @current_message.clear
          return false
        in .continuation?
        end
        true
      end

      # Ends the connection with 1002 for framing or 1007 for UTF-8, then calls
      # `#on_close` with that code, as a peer's close does, so the socket's
      # disconnect cleanup runs at once. A wire that fails while the close
      # frame is written does not stop it.
      private def close_for_protocol_error(code : CloseCode = CloseCode::ProtocolError) : Nil
        {% begin %}
          {% wire_errors = Amber::TLS.has_constant?(:Backend) ? "IO::Error | ::Beryl::TLS::Error".id : "IO::Error".id %}
          begin
            close code
          rescue write_error : {{wire_errors}}
            Log.debug(exception: write_error) { "WebSocket close frame could not be written" }
          ensure
            @closed = true
            @on_close.try &.call(code, "")
          end
        {% end %}
      end
    end
  end
end
