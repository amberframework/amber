require "../../spec_helper"

module Amber
  describe Amber::WebSockets::ChannelBindings do
    describe "#register_channel_once" do
      it "registers one declared binding" do
        adapter = Amber::Adapters::MemoryPubSubAdapter.new
        list_of_installs = [] of String
        adapter.register_channel_once(Amber::WebSockets::Channel, "chat") { list_of_installs << "chat" }
        list_of_installs.should eq ["chat"]
      end

      context "at the boundary: the same class and path are requested twice" do
        it "runs the installer only on the first request" do
          adapter = Amber::Adapters::MemoryPubSubAdapter.new
          list_of_installs = [] of String
          adapter.register_channel_once(Amber::WebSockets::Channel, "chat") { list_of_installs << "first" }
          adapter.register_channel_once(Amber::WebSockets::Channel, "chat") { list_of_installs << "duplicate" }
          list_of_installs.should eq ["first"]
        end
      end

      context "just past the boundary: installation fails before the listener exists" do
        it "preserves the error and installs on retry" do
          adapter = Amber::Adapters::MemoryPubSubAdapter.new
          list_of_installs = [] of String
          expect_raises(IO::Error, "registration refused") do
            adapter.register_channel_once(Amber::WebSockets::Channel, "chat") { raise IO::Error.new("registration refused") }
          end
          list_of_installs.should be_empty
          adapter.register_channel_once(Amber::WebSockets::Channel, "chat") { list_of_installs << "retry" }
          list_of_installs.should eq ["retry"]
        end
      end
    end
  end
end
