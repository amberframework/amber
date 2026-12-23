module Amber
  module WebSockets
    module Decoders
      # Abstract base class for WebSocket message decoders.
      #
      # Decoders handle the serialization and deserialization of messages
      # sent over WebSocket connections. The framework ships with JSON, text,
      # and binary decoders, but custom decoders can be created by inheriting
      # from this class.
      #
      # Example:
      #
      # ```
      # class CustomDecoder < Amber::WebSockets::Decoders::Decoder
      #   def decode(raw : String) : Amber::WebSockets::Message
      #     # custom decoding logic, raising DecoderError when raw has no
      #     # event or topic
      #   end
      #
      #   def encode(payload : Hash) : String
      #     # custom encoding logic
      #   end
      #
      #   def encode(message : Amber::WebSockets::Message) : String
      #     # custom encoding logic
      #   end
      #
      #   def content_type : String
      #     "application/x-custom"
      #   end
      # end
      # ```
      abstract class Decoder
        # Decodes one raw socket message into a `Message`.
        #
        # Implementations raise `DecoderError` when *raw* cannot be decoded
        # or carries no string `event` or `topic`.
        abstract def decode(raw : String) : Message

        # Encodes a Hash payload into a string suitable for sending over the socket.
        abstract def encode(payload : Hash) : String

        # Encodes *message* into a string suitable for sending over the socket.
        abstract def encode(message : Message) : String

        # Returns the MIME content type associated with this decoder.
        abstract def content_type : String
      end

      # Raised when a decoder encounters a message it cannot process.
      class DecoderError < Exception
        getter raw_message : String?

        def initialize(message : String, @raw_message : String? = nil)
          super(message)
        end
      end

      # Raised when a message is larger than a decoder accepts. The socket is
      # closed with code 1009 (message too big).
      class FrameTooLargeError < DecoderError
        def initialize(message : String)
          super(message, nil)
        end
      end
    end
  end
end
