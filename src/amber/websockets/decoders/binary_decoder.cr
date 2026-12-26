require "./decoder"
require "../message"

module Amber
  module WebSockets
    module Decoders
      # Binary decoder for WebSocket messages using a simple length-prefixed format.
      #
      # This decoder provides a compact binary serialization format for WebSocket
      # messages. Each field is encoded as a length-prefixed UTF-8 string:
      #
      #   [key_length:4 bytes][key_data][value_length:4 bytes][value_data]...
      #
      # The field count is stored as the first 4 bytes. This format is suitable
      # when bandwidth efficiency is important and both client and server support
      # binary WebSocket frames.
      #
      # Since Crystal WebSocket messages arrive as strings, the binary data is
      # Base64-encoded for transport. If you receive raw binary frames, decode
      # them from Base64 first.
      #
      # Example:
      #
      # ```
      # decoder = Amber::WebSockets::Decoders::BinaryDecoder.new
      # encoded = decoder.encode(Amber::WebSockets::Message.new("message", "room:1"))
      # decoded = decoder.decode(encoded)
      # decoded.event # => "message"
      # ```
      class BinaryDecoder < Decoder
        getter max_frame_bytes : UInt32

        # *max_frame_bytes* bounds the decoded message. It defaults to the
        # WebSocket ingress limit (`Amber.settings.params.max_websocket_message_bytes`),
        # so ingress governs unless a socket's `decoder` passes a smaller value.
        # A message over a smaller value raises `FrameTooLargeError`, and the
        # socket closes with code 1009.
        def initialize(@max_frame_bytes : UInt32 = Amber.settings.params.max_websocket_message_bytes)
          raise ArgumentError.new("max_frame_bytes must be positive, got #{@max_frame_bytes}") unless @max_frame_bytes > 0
        end

        # Decodes the fields of *raw* into a `Message`: `event` and `topic`
        # are required, `payload` becomes a string payload, and every other
        # field is kept as a string in `Message#json_unmapped`.
        #
        # Raises `FrameTooLargeError` past *max_frame_bytes*, and
        # `DecoderError` for a malformed frame or a missing `event` or
        # `topic`.
        def decode(raw : String) : Message
          # Checked before decoding: Base64 yields 3 bytes per 4 characters.
          max_encoded_bytes = (@max_frame_bytes.to_u64 + 2) // 3 * 4
          if raw.bytesize > max_encoded_bytes
            raise FrameTooLargeError.new("Failed to decode binary message: frame exceeds #{@max_frame_bytes} bytes")
          end

          bytes = Base64.decode(raw)
          # The encoded check allows up to two bytes of slack; this one is exact.
          if bytes.size > @max_frame_bytes
            raise FrameTooLargeError.new("Failed to decode binary message: frame exceeds #{@max_frame_bytes} bytes")
          end
          io = IO::Memory.new(bytes)

          field_count = read_uint32(io)
          # Each field needs at least two 4-byte length prefixes.
          remaining = io.size - io.pos
          raise IO::EOFError.new("field count #{field_count} exceeds the message size") if field_count > remaining // 8
          fields = Hash(String, String).new

          field_count.times do
            key = read_length_prefixed_string(io)
            value = read_length_prefixed_string(io)
            fields[key] = value
          end

          unless io.pos == io.size
            raise DecoderError.new("Failed to decode binary message: #{io.size - io.pos} trailing bytes after the declared fields", raw)
          end

          message_from_fields(fields, raw)
        rescue ex : IO::EOFError | IndexError | Base64::Error
          raise DecoderError.new("Failed to decode binary message: #{ex.message}", raw)
        end

        # Encodes *message*'s fields as strings: `event`, `topic`, then
        # `payload` when there is one, then the other fields.
        def encode(message : Message) : String
          fields = {"event" => message.event, "topic" => message.topic}
          payload = message.payload
          fields["payload"] = payload.to_s unless payload.raw.nil?
          message.json_unmapped.each { |key, value| fields[key] = value.to_s }
          encode_fields(fields)
        end

        # Writes the field count, then each key and value behind its length.
        private def encode_fields(fields : Hash(String, String)) : String
          io = IO::Memory.new
          write_uint32(io, fields.size.to_u32)
          fields.each do |key, value|
            write_length_prefixed_string(io, key)
            write_length_prefixed_string(io, value)
          end
          Base64.strict_encode(io.to_slice)
        end

        def content_type : String
          "application/octet-stream"
        end

        # Builds the message from decoded string *fields*.
        private def message_from_fields(fields : Hash(String, String), raw : String) : Message
          event = fields.delete("event") || raise DecoderError.new(%(Failed to decode binary message: missing "event"), raw)
          topic = fields.delete("topic") || raise DecoderError.new(%(Failed to decode binary message: missing "topic"), raw)
          payload = fields.delete("payload")
          message = payload ? Message.new(event, topic, payload) : Message.new(event, topic)
          fields.each { |key, value| message.json_unmapped[key] = JSON::Any.new(value) } # JSON::Any: extra fields Amber passes on unread
          message
        end

        private def read_uint32(io : IO::Memory) : UInt32
          bytes = Bytes.new(4)
          io.read_fully(bytes)
          IO::ByteFormat::BigEndian.decode(UInt32, bytes)
        end

        private def write_uint32(io : IO, value : UInt32)
          bytes = Bytes.new(4)
          IO::ByteFormat::BigEndian.encode(value, bytes)
          io.write(bytes)
        end

        private def read_length_prefixed_string(io : IO::Memory) : String
          length = read_uint32(io)
          # The prefix is untrusted: never allocate more than the message holds.
          remaining = io.size - io.pos
          raise IO::EOFError.new("length prefix #{length} exceeds the #{remaining} bytes remaining") if length > remaining
          bytes = Bytes.new(length)
          io.read_fully(bytes)
          String.new(bytes)
        end

        private def write_length_prefixed_string(io : IO, value : String)
          bytes = value.to_slice
          write_uint32(io, bytes.size.to_u32)
          io.write(bytes)
        end
      end
    end
  end
end
