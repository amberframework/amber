require "../../websockets/frame_protocol"

module Amber::HTTP2
  class Client
    # One WebSocket carried by a stream of an HTTP/2 connection (RFC 8441),
    # opened with `Client#open_websocket`. Many sessions, and ordinary
    # requests, share the connection; each session is one stream.
    #
    # ```
    # client = Amber::HTTP2::Client.new("game.example", tls: true)
    # session = client.open_websocket("/socket")
    # session.send(%({"event":"join","topic":"room:1"}))
    # while message = session.receive?
    #   # a String for a text message, Bytes for a binary one
    # end
    # session.close
    # ```
    #
    # The frames are RFC 6455's, masked as a client masks them. Receive from
    # one fiber at a time; it answers the server's pings with pongs. Any
    # fiber may send: sends are serialized, so one message's frame header
    # and payload always leave together.
    #
    # `close` sends a close frame and ends the client's side of the stream;
    # keep calling `receive?` until it returns nil to read the server's
    # close frame and the end of its side, which releases the stream (a
    # server that does not end its side within the read timeout has the
    # stream reset instead).
    # `abort` resets the stream at once instead.
    class WebSocketSession
      alias Opcode = ::HTTP::WebSocket::Protocol::Opcode
      alias CloseCode = ::HTTP::WebSocket::CloseCode

      # Rejects a complete oversized declaration before waiting for any
      # payload bytes. The session also checks cumulative fragment sizes.
      private class TunnelProtocol < ::Amber::WebSockets::FrameProtocol
        # Signals a legal frame length above the configured message limit.
        class OversizedFrame < Exception
        end

        # Reads unmasked server frames and closes the tunnel with the session.
        def initialize(tunnel : StreamTunnel, @limit : UInt64)
          @available = @limit
          super(tunnel, masked: true, sync_close: true)
        end

        private def read_header : Opcode
          opcode = super
          # Charge each data declaration once. Controls can intervene at
          # zero credit. The next message starts with the entire allowance.
          unless control?
            raise OversizedFrame.new if @remaining > @available
            @available = final? ? @limit : @available - @remaining
          end
          opcode
        end
      end

      # Bytes read from the stream at once.
      RECEIVE_BUFFER_BYTESIZE = 4_096

      # The largest payload a control frame (close, ping, pong) may carry
      # (RFC 6455 section 5.5).
      MAX_CONTROL_PAYLOAD_BYTESIZE = 125

      # The server's response to the extended CONNECT, such as the
      # `Sec-WebSocket-Protocol` it chose.
      getter response_headers : ::HTTP::Headers
      # The largest message `receive?` assembles; a larger one closes the
      # WebSocket with 1009 (message too big) and raises
      # `WebSocketProtocolError`.
      getter max_message_bytesize : Int64

      @protocol : ::HTTP::WebSocket::Protocol
      @receive_buffer = Bytes.new(RECEIVE_BUFFER_BYTESIZE)
      @message = IO::Memory.new
      # The payload of a close frame, apart from the data message being
      # assembled: a control frame may arrive between its fragments
      # (RFC 6455 section 5.4).
      @close_payload = IO::Memory.new
      # The opcode of the message being assembled from fragments.
      @message_opcode : Opcode? = nil
      @send_lock = Mutex.new
      @has_sent_close = false
      @has_received_close = false

      # Validates the signed client setting before unsigned frame accounting.
      # Zero permits empty messages and all valid control frames.
      # collar: none, Client#max_response_body_bytesize= refuses a negative value before any stream opens (websocket_over_http2_spec.cr:2065)
      def self.validate_message_limit(limit : Int64) : Nil
        raise ArgumentError.new("WebSocket message limit must be nonnegative, got #{limit}") if limit < 0
      end

      # Wraps a negotiated tunnel with its validated message limit.
      def initialize(@tunnel : StreamTunnel, @response_headers : ::HTTP::Headers, @max_message_bytesize : Int64)
        WebSocketSession.validate_message_limit(@max_message_bytesize)
        # Closing the protocol (after the close frame) closes the tunnel,
        # which ends the client's side of the stream.
        @protocol = TunnelProtocol.new(@tunnel, @max_message_bytesize.to_u64)
      end

      # The id of the HTTP/2 stream this session runs on.
      def stream_id : Int32
        @tunnel.stream_id
      end

      # The subprotocol the server chose from the `Sec-WebSocket-Protocol`
      # the client offered, or nil.
      def subprotocol : String?
        @response_headers["Sec-WebSocket-Protocol"]?
      end

      # Sends a text message (a `String`) or a binary one (`Bytes`). Raises
      # `IO::Error` once the WebSocket is closed.
      def send(message : String | Bytes) : Nil
        @send_lock.synchronize do
          check_open
          @protocol.send(message)
        end
      end

      # Sends a Ping containing up to 125 bytes. An oversized Ping raises
      # ArgumentError and leaves the session open for retry.
      def ping(message : String? = nil) : Nil
        @send_lock.synchronize do
          check_open
          if message && message.bytesize > MAX_CONTROL_PAYLOAD_BYTESIZE
            raise ArgumentError.new("WebSocket Ping payload exceeds 125 bytes")
          end
          @protocol.ping(message)
        end
      end

      # Returns the next message: a `String` for text, `Bytes` for binary.
      # Raises `IO::Error` once the WebSocket has closed.
      def receive : String | Bytes
        receive? || raise IO::Error.new("The WebSocket is closed")
      end

      # Returns the next message, or nil once the WebSocket has closed: the
      # server's close frame (answered with one, unless the client sent its
      # own first), the end of the server's side of the stream (even inside
      # a frame header), or a reset.
      #
      # A one-byte close or an invalid peer code receives a 1002 response
      # and returns nil. For the following violations the session raises
      # `WebSocketProtocolError`
      # after closing with the code below and releasing the stream; later
      # calls return nil:
      # - 1002 (protocol error) for a masked frame (on Crystal 1.22 and
      #   later), a reserved bit or opcode, an invalid 64-bit length, an
      #   unexpected data opcode, or a fragmented or oversized control frame.
      # - 1007 for invalid UTF-8 in a text message or close reason.
      # - 1009 (message too big) for a message over `max_message_bytesize`.
      def receive? : String | Bytes | Nil
        return nil if @has_received_close
        loop do
          frame_info = begin
            @protocol.receive(@receive_buffer)
          rescue TunnelProtocol::OversizedFrame
            close_for_protocol_error(CloseCode::MessageTooBig)
            raise WebSocketProtocolError.new("The server sent a message over max_message_bytesize (#{@max_message_bytesize} bytes) on stream #{stream_id}")
          rescue error : IO::Error
            Log.debug { "HTTP/2 WebSocket on stream #{stream_id} ended: #{error.message}" }
            finish_receiving
            return nil
          rescue NilAssertionError
            # Stdlib reads a 16-bit or 64-bit extended payload length byte
            # by byte with `not_nil!`, so a server side that ends inside it
            # raises this instead of `IO::EOFError`.
            Log.debug { "HTTP/2 WebSocket on stream #{stream_id} ended inside a frame header" }
            finish_receiving
            return nil
          rescue error : Exception
            # Stdlib raises a plain `Exception` for a masked frame (after
            # sending close 1002 itself), and `FrameProtocol` raises
            # `FrameError` for a reserved opcode and other bad frames; any
            # other error is not the server's.
            raise error unless error.class == Exception || error.is_a?(::Amber::WebSockets::FrameProtocol::FrameError)
            close_for_protocol_error
            raise WebSocketProtocolError.new("The server broke the WebSocket protocol on stream #{stream_id}: #{error.message}")
          end
          chunk = @receive_buffer[0, frame_info.size]
          opcode = frame_info.opcode
          if control_opcode?(opcode) && (!frame_info.final || chunk.size > MAX_CONTROL_PAYLOAD_BYTESIZE)
            # A control frame carries at most 125 bytes and is never
            # fragmented (RFC 6455 section 5.5); stdlib reads a larger one
            # in chunks whose tail looks like data.
            close_for_protocol_error
            raise WebSocketProtocolError.new("The server sent a control frame over #{MAX_CONTROL_PAYLOAD_BYTESIZE} bytes or fragmented on stream #{stream_id}")
          end
          if opcode.ping?
            answer_ping(chunk)
          elsif opcode.close?
            @close_payload.write(chunk)
            next unless frame_info.final
            answer_close
            return nil
          elsif opcode.text? || opcode.binary? || opcode.continuation?
            @message_opcode ||= opcode unless opcode.continuation?
            if @message.bytesize + chunk.size > @max_message_bytesize
              close_for_protocol_error(CloseCode::MessageTooBig)
              raise WebSocketProtocolError.new("The server sent a message over max_message_bytesize (#{@max_message_bytesize} bytes) on stream #{stream_id}")
            end
            @message.write(chunk)
            if frame_info.final
              return take_message
            end
          end
          # A PONG needs no answer.
        end
      end

      # Sends a close frame with *code* and *message* (once) and ends the
      # client's side of the stream. Invalid codes and reasons over 123
      # bytes raise ArgumentError before committing the close.
      def close(code : CloseCode = CloseCode::NormalClosure, message : String? = nil) : Nil
        @send_lock.synchronize do
          next if @has_sent_close
          unless sendable_close_code?(code.value)
            raise ArgumentError.new("Invalid WebSocket close code #{code.value}")
          end
          if message && message.bytesize > MAX_CONTROL_PAYLOAD_BYTESIZE - 2_u8
            raise ArgumentError.new("WebSocket close reason exceeds 123 bytes")
          end
          @has_sent_close = true
          begin
            @protocol.close(code, message)
          ensure
            # Release the tunnel on a failed write after a valid close.
            @tunnel.close
          end
        end
      end

      # Returns true once either side sent its close frame, or the stream
      # ended.
      def closed? : Bool
        @send_lock.synchronize { @has_sent_close } || @has_received_close
      end

      # Resets the stream (RST_STREAM CANCEL) without a close handshake.
      def abort : Nil
        @has_received_close = true
        @tunnel.abort
      end

      private def check_open : Nil
        raise IO::Error.new("The WebSocket is closed") if @has_sent_close || @has_received_close
      end

      private def answer_ping(payload : Bytes) : Nil
        @send_lock.synchronize do
          @protocol.pong(String.new(payload)) unless @has_sent_close
        end
      rescue error : IO::Error
        Log.debug { "HTTP/2 WebSocket on stream #{stream_id}: the pong could not be sent: #{error.message}" }
      end

      # Echoes the server's close code (RFC 6455 section 5.5.1), unless the
      # client already sent its close frame. A code an endpoint may not send
      # (RFC 6455 section 7.4: 0-999, 1004-1006, 1015 and up to 2999, or
      # over 4999), or a one-byte payload, is answered with 1002 (protocol
      # error).
      private def answer_close : Nil
        payload = @close_payload.to_slice
        code = CloseCode::NormalClosure
        if payload.size == 1
          code = CloseCode::ProtocolError
        elsif payload.size >= 2
          code_value = IO::ByteFormat::NetworkEndian.decode(UInt16, payload).to_i
          code = sendable_close_code?(code_value) ? CloseCode.new(code_value) : CloseCode::ProtocolError
          if sendable_close_code?(code_value) && !Unicode.valid?(payload + 2)
            close_for_protocol_error(CloseCode::InvalidFramePayloadData)
            raise WebSocketProtocolError.new("Invalid UTF-8 in WebSocket close reason on stream #{stream_id}")
          end
        end
        @close_payload.clear
        begin
          close(code)
        rescue error : IO::Error
          Log.debug { "HTTP/2 WebSocket on stream #{stream_id}: the close frame could not be sent: #{error.message}" }
        end
        finish_receiving
      end

      # Whether *code_value* may be sent in a close frame (RFC 6455 section
      # 7.4.1): 1000-1003, 1007-1014, or 3000-4999 (registered and private
      # codes).
      private def sendable_close_code?(code_value : Int32) : Bool
        (1000..1003).includes?(code_value) || (1007..1014).includes?(code_value) || (3000..4999).includes?(code_value)
      end

      private def control_opcode?(opcode : Opcode) : Bool
        opcode.close? || opcode.ping? || opcode.pong?
      end

      # Closes with *code*, 1002 (protocol error) unless given, and ends the
      # stream.
      private def close_for_protocol_error(code : CloseCode = CloseCode::ProtocolError) : Nil
        begin
          close(code)
        rescue error : IO::Error
          Log.debug { "HTTP/2 WebSocket on stream #{stream_id}: the close frame could not be sent: #{error.message}" }
        end
        finish_receiving
      end

      # Ends the client's side of the stream, then reads the server's side
      # to its end, which releases the stream.
      private def finish_receiving : Nil
        @has_received_close = true
        @tunnel.close
        @tunnel.read_to_end
      end

      # Returns the assembled message and starts the next one.
      private def take_message : String | Bytes
        opcode = @message_opcode
        @message_opcode = nil
        bytes = @message.to_slice
        if opcode && opcode.text? && !Unicode.valid?(bytes)
          close_for_protocol_error(CloseCode::InvalidFramePayloadData)
          raise WebSocketProtocolError.new("Invalid UTF-8 in WebSocket text on stream #{stream_id}")
        end
        message = opcode && opcode.binary? ? bytes.dup : String.new(bytes)
        @message.clear
        message
      end
    end
  end
end
