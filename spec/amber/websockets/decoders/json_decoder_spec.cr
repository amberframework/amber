require "../../../spec_helper"

# The payload the decoder examples read back typed.
private struct JsonDecoderSpecChat
  include JSON::Serializable

  getter text : String
end

module Amber
  describe Amber::WebSockets::Decoders::JsonDecoder do
    describe "#decode" do
      it "decodes a well-formed message into a Message" do
        decoder = WebSockets::Decoders::JsonDecoder.new
        raw = %|{"event":"message","topic":"room:1","payload":{"text":"hello"}}|
        result = decoder.decode(raw)

        result.event.should eq "message"
        result.topic.should eq "room:1"
        result.payload_as(JsonDecoderSpecChat).text.should eq "hello"
      end

      it "keeps fields other than event, topic and payload, and sends them on" do
        decoder = WebSockets::Decoders::JsonDecoder.new
        raw = %|{"event":"message","topic":"room:1","subject":"msg:new","ref":7}|
        result = decoder.decode(raw)

        result.json_unmapped.should eq({"subject" => JSON::Any.new("msg:new"), "ref" => JSON::Any.new(7_i64)})
        result.to_json.should eq raw
      end

      context "at the boundary: the smallest message" do
        it "accepts an empty event and topic and no payload" do
          result = WebSockets::Decoders::JsonDecoder.new.decode(%|{"event":"","topic":""}|)
          result.event.should eq ""
          result.topic.should eq ""
          result.payload.raw.should be_nil
          result.to_json.should eq %|{"event":"","topic":""}|
        end
      end

      context "just past the boundary: a message the decoder refuses" do
        {
          ""                                   => "empty input",
          "[]"                                 => "expected an object",
          %|{"topic":"room:1"}|                => %(missing "event"),
          %|{"event":"message"}|               => %(missing "topic"),
          %|{"event":7,"topic":"room:1"}|      => %("event" must be a string),
          %|{"event":"message","topic":null}|  => %("topic" must be a string),
          %|{"event":"message","topic":["a"]}| => %("topic" must be a string),
        }.each do |raw, reason|
          it "refuses #{raw.inspect} with DecoderError naming the reason" do
            error = expect_raises(WebSockets::Decoders::DecoderError, "Failed to decode JSON message: #{reason}") do
              WebSockets::Decoders::JsonDecoder.new.decode(raw)
            end
            error.raw_message.should eq raw
          end
        end

        it "refuses text that is not JSON, keeping the raw message in the error" do
          error = expect_raises(WebSockets::Decoders::DecoderError, "Failed to decode JSON message: Unexpected char 'b' at line 1, column 1") do
            WebSockets::Decoders::JsonDecoder.new.decode("broken json")
          end
          error.raw_message.should eq "broken json"
        end
      end
    end

    describe "#encode" do
      it "encodes a Hash to JSON string" do
        decoder = WebSockets::Decoders::JsonDecoder.new
        decoder.encode({"event" => "message", "topic" => "room:1"}).should eq %|{"event":"message","topic":"room:1"}|
      end

      it "encodes a Message to the JSON it was decoded from" do
        decoder = WebSockets::Decoders::JsonDecoder.new
        message = WebSockets::Message.new("message", "room:1", {"text" => "hello"})
        decoder.encode(message).should eq %|{"event":"message","topic":"room:1","payload":{"text":"hello"}}|
      end
    end

    describe "#content_type" do
      it "returns application/json" do
        decoder = WebSockets::Decoders::JsonDecoder.new
        decoder.content_type.should eq "application/json"
      end
    end
  end
end
