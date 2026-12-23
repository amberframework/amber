require "./message"

module Amber::WebSockets
  # Adapts one decoded socket message before subscription routing. Only the
  # typed event and topic are visible to the router; the join callback and
  # the adapter get the whole `Message`, including the fields a custom
  # decoder adds.
  #
  # The default `Decoders::JsonDecoder` is routed from its raw text, so a
  # message whose `event` or `topic` is left out or is not a string reaches
  # the operation that needs it, which reports it (`KeyError` or
  # `TypeCastError`). A custom decoder returns a whole `Message` or raises
  # `Decoders::DecoderError`.
  # :nodoc:
  struct ChannelDelivery
    # The default decoder's routing fields, or a custom decoder's message.
    @decoded : Message::RoutingFields | Message

    # collar: none, internal decoder boundary called by ClientSocket#decode_message and tested directly in channel_delivery_spec.cr
    def initialize(decoder : Decoders::Decoder, @input : String)
      @decoded = if decoder.class == Decoders::JsonDecoder
                   Message::RoutingFields.decode(input)
                 else
                   ChannelDelivery.decode_with(decoder, input)
                 end
    end

    # Runs a custom decoder. It owns its wire format, so a plain
    # `DecoderError` names the text the socket received.
    # collar: none, ChannelDelivery.new calls it; channel_delivery_spec.cr covers the rewritten and the original decoder errors
    protected def self.decode_with(decoder : Decoders::Decoder, input : String) : Message
      decoder.decode(input)
    rescue error : Decoders::DecoderError
      raise error unless error.class == Decoders::DecoderError && error.raw_message != input
      raise Decoders::DecoderError.new(error.message || "Failed to decode message", input)
    end

    # Returns the supplied event and distinguishes omission from a type error.
    def event : String?
      @decoded.event
    end

    # Returns the supplied topic and distinguishes omission from a type error.
    def topic : String?
      @decoded.topic
    end

    # The whole message. Callers read it only after `#topic` has returned
    # the topic, so the default decoder's text holds a string event and topic.
    # collar: none, request_join and publish_to read it; channel_delivery_spec.cr "#message" and reliability_spec.cr cover both decoders
    def message : Message
      decoded = @decoded
      return decoded if decoded.is_a?(Message)
      Message.from_json(@input)
    end

    # Supplies the application join hook with the decoded message.
    def request_join(channel : Channel, sender : ClientSocket, topic : String) : Exception?
      channel.error_refusing_join(sender, message, topic)
    end

    # Publishes to an adapter that addresses the sender by socket ID.
    def publish_to(adapter : Amber::Adapters::PubSubAdapter, path : String, sender : ClientSocket) : Nil
      adapter.publish(path, sender.id, message)
    end

    # Publishes to the legacy adapter that accepts the sending socket.
    def publish_to(adapter : Adapters::MemoryAdapter, path : String, sender : ClientSocket) : Nil
      adapter.publish(path, sender, message)
    end
  end
end
