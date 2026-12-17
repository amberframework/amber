require "./decoder"
require "../message"

module Amber
  module WebSockets
    module Decoders
      # Plain text decoder for WebSocket messages.
      #
      # This decoder treats messages as plain text strings. Text that is not
      # JSON becomes a `"message"` event with an empty topic and the raw text
      # as its payload, making it compatible with the channel dispatch system.
      # Text that is JSON is decoded as `JsonDecoder` decodes it.
      #
      # This is useful for simple text-based protocols or when clients send
      # unstructured text messages.
      #
      # Example:
      #
      # ```
      # decoder = Amber::WebSockets::Decoders::TextDecoder.new
      # decoded = decoder.decode("hello world")
      # decoded.event              # => "message"
      # decoded.payload_as(String) # => "hello world"
      #
      # encoded = decoder.encode({"event" => "message", "payload" => "hello"})
      # # => "{\"event\":\"message\",\"payload\":\"hello\"}"
      # ```
      class TextDecoder < Decoder
        # Decodes JSON text as `Message.parse` does, raising `DecoderError`
        # for JSON that is not a whole message; wraps any other text.
        def decode(raw : String) : Message
          return Message.parse(raw) if json_text?(raw)

          Message.new("message", "", raw)
        end

        def encode(payload : Hash) : String
          payload.to_json
        end

        # Writes *message* as JSON text; a null payload is left out.
        def encode(message : Message) : String
          message.to_json
        end

        # Whether *raw* is one complete JSON value.
        private def json_text?(raw : String) : Bool
          pull = JSON::PullParser.new(raw)
          pull.skip
          pull.kind.eof?
        rescue JSON::ParseException
          false
        end

        def content_type : String
          "text/plain"
        end
      end
    end
  end
end
