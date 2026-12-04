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
      @on_text_bytes : Proc(Bytes, Nil)?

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
      # `@current_message`. Returns false once the connection is closed.
      private def receive_and_dispatch : Bool
        begin
          info = @ws.receive(@buffer)
        rescue
          @on_close.try &.call(CloseCode::AbnormalClosure, "")
          @closed = true
          return false
        end

        case info.opcode
        in .ping?, .pong?
          unless info.final
            close CloseCode::ProtocolError
            return false
          end
          control_message = String.new(@buffer[0, info.size])
          if info.opcode.ping?
            do_ping(control_message)
          else
            @on_pong.try &.call(control_message)
          end
        in .text?, .binary?
          unless @current_message_opcode.in?(nil, info.opcode)
            close CloseCode::ProtocolError
            return false
          end
          @current_message.write @buffer[0, info.size]
          unless info.final
            @current_message_opcode = info.opcode
            return true
          end
          if info.opcode.text?
            @on_text_bytes.try &.call(@current_message.to_slice)
            # A handler set with `#on_message` still gets its String.
            @on_message.try &.call(String.new(@current_message.to_slice))
          else
            @on_binary.try &.call(@current_message.to_slice.clone)
          end
          @current_message.clear
          @current_message_opcode = nil
        in .close?
          @current_message.write @buffer[0, info.size]
          return true unless info.final
          @current_message.rewind
          code = if @current_message.size >= 2
                   CloseCode.new(@current_message.read_bytes(UInt16, IO::ByteFormat::NetworkEndian).to_i)
                 else
                   CloseCode::NoStatusReceived
                 end
          close_message = @current_message.gets_to_end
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
