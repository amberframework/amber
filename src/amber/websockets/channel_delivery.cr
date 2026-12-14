module Amber::WebSockets
  # Adapts the configured decoder's result once, before subscription routing.
  # Only the typed event and topic are visible to the router. Application
  # fields go unchanged to the existing join callback or adapter, including
  # values and extra fields supplied by custom decoders.
  # :nodoc:
  struct ChannelDelivery
    # Presence distinguishes an omitted field from a supplied null or
    # non-string. The operation that consumes it owns the error context.
    private struct RoutingFields
      include JSON::Serializable

      # Converts malformed JSON into the established decoder failure.
      def self.decode(input : String, wire_input : String = input) : self
        if input.blank?
          raise Decoders::DecoderError.new("Failed to decode JSON message: empty input", wire_input)
        end
        pull = JSON::PullParser.new(input)
        unless pull.kind.begin_object?
          raise Decoders::DecoderError.new("Failed to decode JSON message: expected an object", wire_input)
        end
        new(pull)
      rescue error : JSON::ParseException
        raise Decoders::DecoderError.new("Failed to decode JSON message: #{error.message}", wire_input)
      end

      private module RoutingString
        # Consumes the whole value, including nested objects and arrays.
        def self.from_json(pull : JSON::PullParser) : String?
          return pull.read_string if pull.kind.string?
          pull.skip
          nil
        end
      end

      @[JSON::Field(presence: true, converter: RoutingString)]
      @event : String?
      @[JSON::Field(presence: true, converter: RoutingString)]
      @topic : String?
      @[JSON::Field(ignore: true)]
      @event_present : Bool = false
      @[JSON::Field(ignore: true)]
      @topic_present : Bool = false

      # Returns a string only when the field was present and well formed.
      def event : String?
        return unless @event_present
        @event || raise TypeCastError.new("WebSocket event must be a string")
      end

      # Distinguishes an invalid topic from an omitted one.
      def topic : String?
        return unless @topic_present
        @topic || raise TypeCastError.new("WebSocket topic must be a string")
      end
    end

    # Requires a topic on the adapter's response, independently of the
    # socket's original publication. Only routing data crosses this boundary.
    # collar: none, Channel.on_message checks the adapter response in reliability_spec.cr
    def self.published_topic(input : String) : String
      RoutingFields.decode(input).topic || raise KeyError.new("Missing hash key: \"topic\"")
    end

    # Returns the supplied event and distinguishes omission from a type error.
    def event : String?
      @routing.event
    end

    # Returns the supplied topic and distinguishes omission from a type error.
    def topic : String?
      @routing.topic
    end

    # Preserves the original decoder value for the two compatibility calls.
    # collar: none, internal decoder boundary called by ClientSocket#decode_message and tested directly in channel_delivery_spec.cr
    def initialize(decoder : Decoders::Decoder, input : String)
      if decoder.class == Decoders::JsonDecoder
        @routing = RoutingFields.decode(input)
        @original = decoder.decode(input)
      else
        # A custom decoder can own a different wire format or override
        # JsonDecoder. Its result remains opaque to the application router.
        @original = decoder.decode(input)
        @routing = RoutingFields.decode(@original.to_json, input)
      end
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
