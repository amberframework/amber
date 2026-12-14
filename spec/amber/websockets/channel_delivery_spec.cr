require "../../spec_helper"
require "../../support/websocket_token_decoder"

module Amber
  describe Amber::WebSockets::ChannelDelivery do
    describe ".new" do
      it "extracts the event and concrete topic from the configured decoder" do
        delivery = Amber::WebSockets::ChannelDelivery.new(Amber::WebSockets::TokenDecoder.new, "deliver-token")
        delivery.event.should eq "message"
        delivery.topic.should eq "ws_retry:1"
      end

      context "at the boundary: a routing field is absent" do
        it "keeps absent fields distinct from the empty topic" do
          decoder = Amber::WebSockets::Decoders::JsonDecoder.new
          envelope = Amber::WebSockets::ChannelDelivery.new(decoder, "{}")
          envelope.event.should be_nil
          envelope.topic.should be_nil
          Amber::WebSockets::ChannelDelivery.new(decoder, %({"event":"message","topic":""})).topic.should eq ""
        end
      end

      context "just past the boundary: the configured decoder rejects the input" do
        it "reports the original input when the configured decoder normalizes an array" do
          {Amber::WebSockets::Decoders::TextDecoder.new, Amber::WebSockets::TokenDecoder.new}.each do |decoder|
            error = expect_raises(Amber::WebSockets::Decoders::DecoderError) do
              Amber::WebSockets::ChannelDelivery.new(decoder, " [ ] ")
            end
            error.raw_message.should eq " [ ] "
            error.message.should eq "Failed to decode JSON message: expected an object"
          end
        end

        it "preserves the malformed standard JSON and precise parser failure" do
          decoder = Amber::WebSockets::Decoders::JsonDecoder.new
          error = expect_raises(Amber::WebSockets::Decoders::DecoderError) do
            Amber::WebSockets::ChannelDelivery.new(decoder, "!")
          end
          error.raw_message.should eq "!"
          error.message.should eq "Failed to decode JSON message: Unexpected char '!' at line 1, column 1"
        end

        it "reports supplied nulls and malformed fields at the standard JSON boundary" do
          decoder = Amber::WebSockets::Decoders::JsonDecoder.new
          {"null", "false", "17", "[]", "{}"}.each do |invalid|
            envelope = Amber::WebSockets::ChannelDelivery.new(decoder, %({"event":#{invalid}}))
            event_error = expect_raises(TypeCastError) { envelope.event }
            event_error.message.should eq "WebSocket event must be a string"
            {"join", "message", "leave"}.each do |operation|
              delivery = Amber::WebSockets::ChannelDelivery.new(decoder, %({"event":"#{operation}","topic":#{invalid}}))
              delivery.event.should eq operation
              topic_error = expect_raises(TypeCastError) { delivery.topic }
              topic_error.message.should eq "WebSocket topic must be a string"
            end
          end
        end

        it "propagates the original decoder error" do
          error = expect_raises(Amber::WebSockets::Decoders::DecoderError) do
            Amber::WebSockets::ChannelDelivery.new(Amber::WebSockets::TokenDecoder.new, "invalid-token")
          end
          error.message.should eq "invalid token"
        end
      end
    end
  end
end
