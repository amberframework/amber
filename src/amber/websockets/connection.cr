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

      # Reads messages until the connection closes, as `HTTP::WebSocket#run`
      # does; text messages go to `#on_text_bytes` when it is set.
      def run : Nil
        return super unless @on_text_bytes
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
            close CloseCode::ProtocolError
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
            close CloseCode::ProtocolError
            return false
          end
          @current_message.write @buffer[0, frame_info.size]
          unless frame_info.final
            @fragmented_opcode = frame_info.opcode
            return true
          end
          if frame_info.opcode.text?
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
            close CloseCode::ProtocolError
            return false
          end
          close_payload = @buffer[0, frame_info.size]
          if close_payload.size >= 2
            code = CloseCode.new(IO::ByteFormat::NetworkEndian.decode(UInt16, close_payload).to_i)
            close_message = String.new(close_payload + 2)
          else
            code = CloseCode::NoStatusReceived
            close_message = String.new(close_payload)
          end
          do_close(code, close_message)
          @current_message.clear
          return false
        in .continuation?
        end
        true
      end
    end
  end
end
