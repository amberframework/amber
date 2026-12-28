require "json"
require "./decoders/decoder"

module Amber::WebSockets
  # One message on a channel topic: its event (`"join"`, `"message"`,
  # `"leave"` or an application event), the concrete topic it names
  # (`"chat:lobby"`), and the application's payload.
  #
  # Decoders produce it, pub/sub adapters carry it, and a channel receives it
  # in `Channel#handle_joined` and `Channel#handle_message`. Fields other
  # than these three (a `"subject"` or a client's `"ref"`) are kept in
  # `#json_unmapped` and sent on unchanged.
  #
  # ```
  # struct ChatPayload
  #   include JSON::Serializable
  #   getter text : String
  # end
  #
  # def handle_message(client_socket, message) : Nil
  #   chat = message.payload_as(ChatPayload)
  #   rebroadcast!(message) unless chat.text.blank?
  # end
  # ```
  struct Message
    include JSON::Serializable
    include JSON::Serializable::Unmapped

    getter event : String
    getter topic : String

    # The application's payload, JSON `null` when the message carries none.
    # A `null` payload is left out when the message is written.
    @[JSON::Field(ignore_serialize: payload.raw.nil?)]
    getter payload : JSON::Any = JSON::Any.new(nil) # JSON::Any: the application's payload, which Amber passes on unread

    # A message with no payload.
    def initialize(@event : String, @topic : String)
    end

    # A message carrying *payload*, a value already parsed elsewhere.
    def initialize(@event : String, @topic : String, @payload : JSON::Any) # JSON::Any: a payload Amber passes on unread
    end

    # A message carrying *payload*, any value with `to_json`.
    def self.new(event : String, topic : String, payload : T) : Message forall T
      new(event, topic, JSON.parse(payload.to_json)) # JSON::Any: stores the caller's typed payload as the pass-through field
    end

    # Reads the payload as *type*, usually the channel's own
    # `JSON::Serializable` struct. A missing payload is JSON `null`.
    #
    # Raises when the payload does not fit *type*:
    #
    # - `JSON::SerializableError`, a `JSON::ParseException`, for a
    #   `JSON::Serializable` type: a missing field, a value of another JSON
    #   type or a number out of range.
    # - `JSON::ParseException` for JSON's own types, such as `String`, a number or
    #   an `Array` of them, and for an enum.
    # - `Time::Format::Error` for text that is not a time, and `ArgumentError`
    #   for a time that does not exist (February 30), in a `Time`.
    # - `ArgumentError` for text that is not a UUID, in a `UUID`.
    # - What the type's own `from_json` raises, for any other type: for example
    #   `InvalidBigDecimalException` for text that is not a number, in a
    #   `BigDecimal`.
    #
    # A converter or an `after_initialize` of the application's own raises
    # what it raises. In `Channel#handle_message` each of these reaches
    # `Channel#on_error`; in `Channel#handle_joined` it also refuses the join.
    def payload_as(type : T.class) : T forall T
      type.from_json(payload.to_json)
    end

    # Parses *input*, Amber's JSON message text, into a message. *wire_input*
    # is the text the socket received, which the error carries.
    #
    # Raises `Decoders::DecoderError` when *input* is empty or not a JSON
    # object, or when its `event` or `topic` is missing or not a string.
    def self.parse(input : String, wire_input : String = input) : Message
      routing = RoutingFields.decode(input, wire_input)
      routing.require_string!("event", wire_input)
      routing.require_string!("topic", wire_input)
      from_json(input)
    rescue error : JSON::ParseException
      raise Decoders::DecoderError.new("Failed to decode JSON message: #{error.message}", wire_input)
    end

    # Reads only a message's `event` and `topic`, telling a field that was
    # left out from one that is present with another type. Amber routes the
    # default JSON decoder's messages with it before any channel sees them.
    # :nodoc:
    struct RoutingFields
      include JSON::Serializable

      # Converts malformed JSON into the established decoder failure.
      # collar: none, Message.parse and ChannelDelivery call it; message_spec.cr and channel_delivery_spec.cr cover each refusal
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
      # collar: none, ChannelDelivery#event reads it; channel_delivery_spec.cr and reliability_spec.cr cover absent and wrong-typed events
      def event : String?
        return unless @event_present
        @event || raise TypeCastError.new("WebSocket event must be a string")
      end

      # Distinguishes an invalid topic from an omitted one.
      # collar: none, ChannelDelivery#topic reads it; channel_delivery_spec.cr and reliability_spec.cr cover absent and wrong-typed topics
      def topic : String?
        return unless @topic_present
        @topic || raise TypeCastError.new("WebSocket topic must be a string")
      end

      # Raises `Decoders::DecoderError` unless *field* (`"event"` or
      # `"topic"`) is present as a string.
      # collar: none, Message.parse calls it; message_spec.cr ".parse" covers each missing and wrong-typed field
      def require_string!(field : String, wire_input : String) : Nil
        present, value = field == "event" ? {@event_present, @event} : {@topic_present, @topic}
        unless present
          raise Decoders::DecoderError.new("Failed to decode JSON message: missing #{field.inspect}", wire_input)
        end
        unless value
          raise Decoders::DecoderError.new("Failed to decode JSON message: #{field.inspect} must be a string", wire_input)
        end
      end
    end
  end
end
