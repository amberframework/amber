require "../../../spec_helper"

module Amber
  describe Amber::WebSockets::Decoders::TextDecoder do
    describe "#decode" do
      it "wraps plain text in a message structure" do
        decoder = WebSockets::Decoders::TextDecoder.new
        result = decoder.decode("hello world")

        result.event.should eq "message"
        result.payload_as(String).should eq "hello world"
        result.topic.should eq ""
      end

      it "decodes a JSON message as JsonDecoder does" do
        decoder = WebSockets::Decoders::TextDecoder.new
        raw = %|{"event":"join","topic":"room:1"}|
        result = decoder.decode(raw)

        result.event.should eq "join"
        result.topic.should eq "room:1"
      end

      it "handles text with special characters" do
        decoder = WebSockets::Decoders::TextDecoder.new
        result = decoder.decode("hello <world> & \"friends\"")

        result.payload_as(String).should eq "hello <world> & \"friends\""
      end

      context "at the boundary: the shortest text" do
        it "wraps an empty string in a message structure" do
          result = WebSockets::Decoders::TextDecoder.new.decode("")

          result.event.should eq "message"
          result.payload_as(String).should eq ""
        end

        it "wraps text that only starts like JSON" do
          WebSockets::Decoders::TextDecoder.new.decode("1 apple").payload_as(String).should eq "1 apple"
        end
      end

      context "just past the boundary: JSON that is not a whole message" do
        {
          %|{"event":"message"}|       => %(missing "topic"),
          %|{"topic":"room:1"}|        => %(missing "event"),
          %|{"event":1,"topic":"r:1"}| => %("event" must be a string),
          %|"hello"|                   => "expected an object",
        }.each do |raw, reason|
          it "refuses #{raw} with DecoderError naming the reason" do
            error = expect_raises(WebSockets::Decoders::DecoderError, "Failed to decode JSON message: #{reason}") do
              WebSockets::Decoders::TextDecoder.new.decode(raw)
            end
            error.raw_message.should eq raw
          end
        end
      end
    end

    describe "#encode" do
      it "encodes a Hash to JSON string" do
        decoder = WebSockets::Decoders::TextDecoder.new
        decoder.encode({"event" => "message", "payload" => "hello"}).should eq %|{"event":"message","payload":"hello"}|
      end

      it "encodes a Message to JSON" do
        decoder = WebSockets::Decoders::TextDecoder.new
        decoder.encode(WebSockets::Message.new("message", "", "hello")).should eq %|{"event":"message","topic":"","payload":"hello"}|
      end
    end

    describe "#content_type" do
      it "returns text/plain" do
        decoder = WebSockets::Decoders::TextDecoder.new
        decoder.content_type.should eq "text/plain"
      end
    end
  end
end
