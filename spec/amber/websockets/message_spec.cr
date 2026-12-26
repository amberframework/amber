require "../../spec_helper"
require "big/json"
require "uuid/json"

# A channel's own payload type, as an application declares it.
private struct MessageSpecChat
  include JSON::Serializable

  getter text : String
  getter likes : UInt8
end

# A payload whose fields convert text into a time and a UUID.
private struct MessageSpecBooking
  include JSON::Serializable

  getter starts_at : Time
  getter room_id : UUID
end

describe Amber::WebSockets::Message do
  describe ".parse" do
    it "parses a well-formed message into its event, topic and payload" do
      message = Amber::WebSockets::Message.parse(%({"event":"message","topic":"chat:1","payload":{"text":"hi","likes":2}}))
      message.event.should eq "message"
      message.topic.should eq "chat:1"
      message.payload_as(MessageSpecChat).text.should eq "hi"
    end

    it "keeps other fields in json_unmapped and writes the same JSON back" do
      raw = %({"event":"message","topic":"chat:1","payload":[null,{"custom":true}],"ref":"r1"})
      message = Amber::WebSockets::Message.parse(raw)
      message.json_unmapped.keys.should eq ["ref"]
      message.to_json.should eq raw
    end

    context "at the boundary: the smallest message" do
      it "accepts an empty event and topic, and no payload" do
        message = Amber::WebSockets::Message.parse(%({"event":"","topic":""}))
        message.event.should eq ""
        message.topic.should eq ""
        message.payload.raw.should be_nil
        message.to_json.should eq %({"event":"","topic":""})
      end
    end

    context "just past the boundary: text that is not a whole message" do
      {
        ""                                => "empty input",
        "   "                             => "empty input",
        "null"                            => "expected an object",
        "[]"                              => "expected an object",
        %({"topic":"chat:1"})             => %(missing "event"),
        %({"event":"message"})            => %(missing "topic"),
        %({"event":null,"topic":"c:1"})   => %("event" must be a string),
        %({"event":"message","topic":1})  => %("topic" must be a string),
        %({"event":"message","topic":{}}) => %("topic" must be a string),
        %({"event":"message")             => "Unexpected token: <EOF> at line 1, column 19",
      }.each do |raw, reason|
        it "refuses #{raw.inspect} with DecoderError" do
          error = expect_raises(Amber::WebSockets::Decoders::DecoderError, "Failed to decode JSON message: #{reason}") do
            Amber::WebSockets::Message.parse(raw)
          end
          error.raw_message.should eq raw
        end
      end

      it "names the wire text it was given in the error" do
        error = expect_raises(Amber::WebSockets::Decoders::DecoderError, %(Failed to decode JSON message: missing "topic")) do
          Amber::WebSockets::Message.parse(%({"event":"message"}), "token-7")
        end
        error.raw_message.should eq "token-7"
      end
    end
  end

  describe ".new" do
    it "stores a typed payload as the message's payload" do
      message = Amber::WebSockets::Message.new("message", "chat:1", {"text" => "hi", "likes" => 3})
      message.to_json.should eq %({"event":"message","topic":"chat:1","payload":{"text":"hi","likes":3}})
    end

    context "at the boundary: no payload" do
      it "writes no payload field" do
        Amber::WebSockets::Message.new("join", "chat:1").to_json.should eq %({"event":"join","topic":"chat:1"})
      end
    end

    context "just past the boundary: a payload JSON cannot hold" do
      it "refuses NaN with JSON::Error" do
        expect_raises(JSON::Error, "NaN not allowed in JSON") do
          Amber::WebSockets::Message.new("message", "chat:1", Float64::NAN)
        end
      end
    end
  end

  describe "#payload_as" do
    it "reads the payload as the channel's type" do
      message = Amber::WebSockets::Message.parse(%({"event":"message","topic":"chat:1","payload":{"text":"hi","likes":2}}))
      chat = message.payload_as(MessageSpecChat)
      chat.text.should eq "hi"
      chat.likes.should eq 2_u8
    end

    context "at the boundary: the largest count and no payload" do
      it "reads 255 into a UInt8 and a missing payload as nil" do
        message = Amber::WebSockets::Message.parse(%({"event":"message","topic":"chat:1","payload":{"text":"","likes":255}}))
        message.payload_as(MessageSpecChat).likes.should eq 255_u8
        Amber::WebSockets::Message.parse(%({"event":"message","topic":"chat:1"})).payload_as(String?).should be_nil
      end
    end

    context "just past the boundary: a payload that does not fit the type" do
      {
        "a count one past the largest" => { %({"text":"hi","likes":256}), "Can't read UInt8 at line 1, column 22\n  parsing MessageSpecChat#likes at line 1, column 14" },
        "a missing field"              => { %({"text":"hi"}), "Missing JSON attribute: likes\n  parsing MessageSpecChat#likes at line 1, column 1" },
        "a wrong-typed field"          => { %({"text":7,"likes":1}), "Expected String but was Int at line 1, column 10\n  parsing MessageSpecChat#text at line 1, column 2" },
        "no payload"                   => {"null", "Expected BeginObject but was Null at line 1, column 1\n  parsing MessageSpecChat at line 0, column 0"},
      }.each do |description, (payload, reason)|
        it "refuses #{description} with JSON::SerializableError" do
          message = Amber::WebSockets::Message.parse(%({"event":"message","topic":"chat:1","payload":#{payload}}))
          expect_raises(JSON::SerializableError, reason) do
            message.payload_as(MessageSpecChat)
          end
        end
      end

      it "refuses a payload of another JSON type with JSON::ParseException itself" do
        message = Amber::WebSockets::Message.new("message", "chat:1", 7)
        error = expect_raises(JSON::ParseException, "Expected String but was Int at line 1, column 1") { message.payload_as(String) }
        error.class.should eq JSON::ParseException
      end

      it "passes on the error of a type that reads its own text, such as BigDecimal" do
        Amber::WebSockets::Message.new("message", "chat:1", "12.50").payload_as(BigDecimal).should eq BigDecimal.new("12.50")
        message = Amber::WebSockets::Message.new("message", "chat:1", "abc")
        error = expect_raises(InvalidBigDecimalException) { message.payload_as(BigDecimal) }
        error.message.should eq "Invalid BigDecimal: abc (Unexpected 'a' character)"
      end
    end

    context "at the boundary: a time and a UUID that do convert" do
      it "reads the last day of February and a whole UUID" do
        payload = {"starts_at" => "2026-02-28T23:59:59Z", "room_id" => "00000000-0000-0000-0000-000000000000"}
        booking = Amber::WebSockets::Message.new("message", "chat:1", payload).payload_as(MessageSpecBooking)
        booking.starts_at.should eq Time.utc(2026, 2, 28, 23, 59, 59)
        booking.room_id.to_s.should eq "00000000-0000-0000-0000-000000000000"
      end
    end

    context "just past the boundary: a time or UUID that does not convert" do
      it "refuses text that is not a time with Time::Format::Error" do
        message = Amber::WebSockets::Message.new("message", "chat:1", {"starts_at" => "soon", "room_id" => "00000000-0000-0000-0000-000000000000"})
        error = expect_raises(Time::Format::Error) { message.payload_as(MessageSpecBooking) }
        error.message.should eq %(Invalid number at 0: ">>soon")
      end

      {
        "a time that does not exist" => {"2026-02-29T00:00:00Z", "00000000-0000-0000-0000-000000000000", "Invalid time"},
        "a UUID one character short" => {"2026-02-28T00:00:00Z", "00000000-0000-0000-0000-00000000000", "Invalid string length 35 for UUID, expected 32 (hexstring), 36 (hyphenated) or 45 (urn)"},
      }.each do |description, (starts_at, room_id, reason)|
        it "refuses #{description} with ArgumentError" do
          message = Amber::WebSockets::Message.new("message", "chat:1", {"starts_at" => starts_at, "room_id" => room_id})
          error = expect_raises(ArgumentError) { message.payload_as(MessageSpecBooking) }
          error.message.should eq reason
        end
      end
    end
  end
end
