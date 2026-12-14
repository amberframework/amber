module Amber::WebSockets
  # Adapts the configured decoder's result once, before subscription routing.
  # Only the typed event and topic are visible to the router. Application
  # fields go unchanged to the existing join callback or adapter, including
  # values and extra fields supplied by custom decoders.
  # :nodoc:
  struct ChannelDelivery
    # Returns the event, absent when the decoded message omits it.
    getter event : String?

    # Returns the concrete topic when the decoded message names one.
    getter topic : String?

    # Preserves the original decoder value for the two compatibility calls.
    # collar: none, internal decoder boundary called by ClientSocket#decode_message and tested directly in channel_delivery_spec.cr
    def initialize(decoder : Decoders::Decoder, input : String)
      @original = decoder.decode(input)
      @event = @original["event"]?.try(&.raw).as?(String)
      @topic = @original["topic"]?.try(&.raw).as?(String) if @event
    end

    # Supplies the application join hook with the decoder's original value.
    def request_join(channel : Channel, sender : ClientSocket, topic : String) : Exception?
      channel.error_refusing_join(sender, @original, topic)
    end

    # Publishes to an adapter that addresses the sender by socket ID.
    def publish_to(adapter : Amber::Adapters::PubSubAdapter, path : String, sender : ClientSocket) : Nil
      adapter.publish(path, sender.id, @original)
    end

    # Publishes to the legacy adapter that accepts the sending socket.
    def publish_to(adapter : Adapters::MemoryAdapter, path : String, sender : ClientSocket) : Nil
      adapter.publish(path, sender, @original)
    end
  end
end
