require "./decoder"
require "../message"

module Amber
  module WebSockets
    module Decoders
      # JSON decoder for WebSocket messages.
      #
      # This is the default decoder used by `ClientSocket`. It encodes and decodes
      # messages as JSON strings, which is the standard format for Amber WebSocket
      # communication.
      #
      # Example:
      #
      # ```
      # decoder = Amber::WebSockets::Decoders::JsonDecoder.new
      # decoded = decoder.decode(%|{"event":"message","topic":"room:1"}|)
      # decoded.event # => "message"
      #
      # encoded = decoder.encode({"event" => "message", "topic" => "room:1"})
      # # => "{\"event\":\"message\",\"topic\":\"room:1\"}"
      # ```
      class JsonDecoder < Decoder
        # Parses *raw* as Amber's JSON message (`Message.parse`). Raises
        # `DecoderError` when it is empty, not a JSON object, or has no
        # string `event` or `topic`.
        def decode(raw : String) : Message
          Message.parse(raw)
        end

        def encode(payload : Hash) : String
          payload.to_json
        end

        # Writes *message* as JSON text; a null payload is left out.
        def encode(message : Message) : String
          message.to_json
        end

        def content_type : String
          "application/json"
        end
      end
    end
  end
end
