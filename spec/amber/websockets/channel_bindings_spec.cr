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
        it "reserves the key before installation and refuses synchronous reentry" do
          adapter = Amber::Adapters::MemoryPubSubAdapter.new
          trace = [] of String
          adapter.register_channel_once(Amber::WebSockets::Channel, "chat") do |pending|
            pending.active?.should be_false
            failure = expect_raises(IO::Error) do
              adapter.register_channel_once(Amber::WebSockets::Channel, "chat") { trace << "duplicate" }
            end
            failure.message.should eq "WebSocket listener installation already in progress for chat"
            pending.active?.should be_false
            trace.should be_empty
            trace << "original"
          end
          adapter.register_channel_once(Amber::WebSockets::Channel, "chat") { trace << "duplicate" }
          trace.should eq ["original"]
          adapter.remove_channel_listeners("chat")
          adapter.register_channel_once(Amber::WebSockets::Channel, "chat") { trace << "replacement" }
          trace.should eq ["original", "replacement"]
        end

        it "leaves a recursively installed replacement in control of the key" do
          adapter = Amber::Adapters::MemoryPubSubAdapter.new
          trace = [] of String
          failure = expect_raises(IO::Error) do
            adapter.register_channel_once(Amber::WebSockets::Channel, "chat") do |pending|
              adapter.remove_all_channel_listeners
              pending.active?.should be_false
              adapter.register_channel_once(Amber::WebSockets::Channel, "chat") { trace << "replacement" }
              pending.active?.should be_false
            end
          end
          failure.message.should eq "WebSocket listener installation retired for chat"
          adapter.register_channel_once(Amber::WebSockets::Channel, "chat") { trace << "duplicate" }
          trace.should eq ["replacement"]
          adapter.remove_all_channel_listeners
          adapter.register_channel_once(Amber::WebSockets::Channel, "chat") { trace << "retry" }
          trace.should eq ["replacement", "retry"]
        end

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
