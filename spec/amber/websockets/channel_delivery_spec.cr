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
        it "propagates the original decoder error" do
          expect_raises(Amber::WebSockets::Decoders::DecoderError, "invalid token") do
            Amber::WebSockets::ChannelDelivery.new(Amber::WebSockets::TokenDecoder.new, "invalid-token")
          end
        end
      end
    end
  end
end
