require "../../spec_helper"
require "json"

describe Amber::Adapters::MemoryPubSubAdapter do
  describe "#publish" do
    it "delivers the Message and the sender's ID to the topic's subscriber" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      message = Amber::WebSockets::Message.parse(%({"event":"message","topic":"room:1","payload":{"text":"hi"},"ref":"r1"}))
      received = [] of {String, Amber::WebSockets::Message}
      adapter.subscribe("room") { |sender_id, delivered| received << {sender_id, delivered} }
      adapter.publish("room", "sender_1", message)
      wait_until { received.size >= 1 }
      received.should eq [{"sender_1", message}]
      received.first[1].to_json.should eq message.to_json
    end

    context "at the boundary: the smallest message" do
      it "delivers a message with an empty event and topic and no payload" do
        adapter = Amber::Adapters::MemoryPubSubAdapter.new
        received = [] of Amber::WebSockets::Message
        adapter.subscribe("room") { |_, delivered| received << delivered }
        adapter.publish("room", "", Amber::WebSockets::Message.new("", ""))
        wait_until { received.size >= 1 }
        received.map(&.to_json).should eq [%({"event":"","topic":""})]
      end
    end

    context "just past the boundary: a topic nobody subscribed to" do
      it "delivers nothing to another topic's subscriber" do
        adapter = Amber::Adapters::MemoryPubSubAdapter.new
        received = [] of Amber::WebSockets::Message
        adapter.subscribe("room") { |_, delivered| received << delivered }
        adapter.publish("lobby", "sender_1", Amber::WebSockets::Message.new("message", "lobby:1"))
        sleep 50.milliseconds
        received.should be_empty
      end
    end
  end

  describe "#subscribe" do
    it "calls each of the topic's listeners with the message" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      first = [] of String
      second = [] of String
      adapter.subscribe("room") { |_, delivered| first << delivered.event }
      adapter.subscribe("room") { |_, delivered| second << delivered.event }
      adapter.publish("room", "sender_1", Amber::WebSockets::Message.new("message", "room:1"))
      wait_until { first.size >= 1 && second.size >= 1 }
      {first, second}.should eq({["message"], ["message"]})
    end

    context "at the boundary: a listener that raises" do
      it "still lets the topic's next listener receive the message" do
        adapter = Amber::Adapters::MemoryPubSubAdapter.new
        received = [] of String
        adapter.subscribe("room") { |_, _| raise "listener failed" }
        adapter.subscribe("room") { |_, delivered| received << delivered.topic }
        adapter.publish("room", "sender_1", Amber::WebSockets::Message.new("message", "room:1"))
        wait_until { received.size >= 1 }
        received.should eq ["room:1"]
      end
    end

    context "just past the boundary: a listener removed by unsubscribe" do
      it "receives nothing" do
        adapter = Amber::Adapters::MemoryPubSubAdapter.new
        received = [] of Amber::WebSockets::Message
        adapter.subscribe("room") { |_, delivered| received << delivered }
        adapter.unsubscribe("room")
        adapter.publish("room", "sender_1", Amber::WebSockets::Message.new("message", "room:1"))
        sleep 50.milliseconds
        received.should be_empty
      end
    end
  end

  describe "#publish and #subscribe" do
    it "delivers messages to subscribers" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      topic = "test_topic"
      sender_id = "sender_123"
      message = Amber::WebSockets::Message.parse(%({"event":"message","topic":"test_topic","payload":{"text":"Hello World","timestamp":123456}}))
      received_messages = [] of {String, Amber::WebSockets::Message}

      # Subscribe to the topic
      adapter.subscribe(topic) do |sid, msg|
        received_messages << {sid, msg}
      end

      # Publish a message
      adapter.publish(topic, sender_id, message)

      # Give some time for message delivery
      sleep(0.1.seconds)

      received_messages.size.should eq(1)
      received_messages[0][0].should eq(sender_id)
      received_messages[0][1].should eq(message)
    end

    it "delivers messages to multiple subscribers" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      topic = "test_topic"
      sender_id = "sender_123"
      message = Amber::WebSockets::Message.parse(%({"event":"message","topic":"test_topic","payload":{"text":"Hello World","timestamp":123456}}))
      received_messages_1 = [] of {String, Amber::WebSockets::Message}
      received_messages_2 = [] of {String, Amber::WebSockets::Message}

      # Multiple subscribers
      adapter.subscribe(topic) do |sid, msg|
        received_messages_1 << {sid, msg}
      end

      adapter.subscribe(topic) do |sid, msg|
        received_messages_2 << {sid, msg}
      end

      # Publish a message
      adapter.publish(topic, sender_id, message)

      # Give some time for message delivery
      sleep(0.1.seconds)

      # Both subscribers should receive the message
      received_messages_1.size.should eq(1)
      received_messages_2.size.should eq(1)
    end

    it "handles publishing to topics with no subscribers" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      sender_id = "sender_123"
      message = Amber::WebSockets::Message.parse(%({"event":"message","topic":"test_topic","payload":{"text":"Hello World","timestamp":123456}}))

      # Should not raise an error
      adapter.publish("empty_topic", sender_id, message)
    end

    it "isolates messages between different topics" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      sender_id = "sender_123"
      message = Amber::WebSockets::Message.parse(%({"event":"message","topic":"test_topic","payload":{"text":"Hello World","timestamp":123456}}))
      topic1_messages = [] of {String, Amber::WebSockets::Message}
      topic2_messages = [] of {String, Amber::WebSockets::Message}

      # Subscribe to different topics
      adapter.subscribe("topic1") do |sid, msg|
        topic1_messages << {sid, msg}
      end

      adapter.subscribe("topic2") do |sid, msg|
        topic2_messages << {sid, msg}
      end

      # Publish to topic1 only
      adapter.publish("topic1", sender_id, message)

      sleep(0.1.seconds)

      topic1_messages.size.should eq(1)
      topic2_messages.size.should eq(0)
    end
  end

  describe "#remove_channel_listeners" do
    it "removes the named path's listener and keeps the listener on every other path" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      {"room", "inbox"}.each do |path|
        adapter.register_channel_once(Amber::WebSockets::Channel, path) do |registration|
          adapter.install_channel_listener(path, registration) { |_, _| nil }
        end
      end
      adapter.remove_channel_listeners("room")
      adapter.subscriber_count("room").should eq 0_u8
      adapter.subscriber_count("inbox").should eq 1_u8
      adapter.active_topics.should eq ["inbox"]
    end

    context "at the boundary: removing the only listener for a declared path" do
      it "allows the same channel to install exactly one replacement" do
        adapter = Amber::Adapters::MemoryPubSubAdapter.new
        adapter.register_channel_once(Amber::WebSockets::Channel, "room") do |registration|
          adapter.install_channel_listener("room", registration) { |_, _| nil }
        end
        adapter.subscriber_count("room").should eq 1_u8
        adapter.remove_channel_listeners("room")
        adapter.subscriber_count("room").should eq 0_u8
        2_u8.times do
          adapter.register_channel_once(Amber::WebSockets::Channel, "room") do |registration|
            adapter.install_channel_listener("room", registration) { |_, _| nil }
          end
        end
        adapter.subscriber_count("room").should eq 1_u8
      end
    end

    context "just past the boundary: removing a missing path" do
      it "preserves the other registration and reports a failed installation" do
        adapter = Amber::Adapters::MemoryPubSubAdapter.new
        adapter.subscribe("other") { |_, _| nil }
        adapter.remove_channel_listeners("room")
        error = expect_raises(IO::Error) do
          adapter.register_channel_once(Amber::WebSockets::Channel, "room") { raise IO::Error.new("room refused") }
        end
        error.message.should eq "room refused"
        adapter.subscriber_count("room").should eq 0_u8
        adapter.subscriber_count("other").should eq 1_u8
      end
    end
  end

  describe "#remove_all_channel_listeners" do
    it "removes a channel listener and a plain backend subscription together" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      adapter.register_channel_once(Amber::WebSockets::Channel, "room") do |registration|
        adapter.install_channel_listener("room", registration) { |_, _| nil }
      end
      adapter.subscribe("events") { |_, _| nil }
      adapter.active_topics.sort.should eq ["events", "room"]
      adapter.remove_all_channel_listeners
      adapter.active_topics.should be_empty
    end

    context "at the boundary: clearing every registered path" do
      it "allows each listener to return once" do
        adapter = Amber::Adapters::MemoryPubSubAdapter.new
        {"room", "inbox"}.each do |path|
          adapter.register_channel_once(Amber::WebSockets::Channel, path) do |registration|
            adapter.install_channel_listener(path, registration) { |_, _| nil }
          end
          adapter.subscriber_count(path).should eq 1_u8
        end
        adapter.remove_all_channel_listeners
        adapter.active_topics.should be_empty
        {"room", "inbox"}.each do |path|
          adapter.register_channel_once(Amber::WebSockets::Channel, path) do |registration|
            adapter.install_channel_listener(path, registration) { |_, _| nil }
          end
          adapter.subscriber_count(path).should eq 1_u8
        end
      end
    end

    context "just past the boundary: clearing an already empty adapter" do
      it "preserves the next installer failure and allows a retry" do
        adapter = Amber::Adapters::MemoryPubSubAdapter.new
        adapter.remove_all_channel_listeners
        error = expect_raises(IO::Error) do
          adapter.register_channel_once(Amber::WebSockets::Channel, "room") { raise IO::Error.new("install interrupted") }
        end
        error.message.should eq "install interrupted"
        adapter.active_topics.should be_empty
        adapter.register_channel_once(Amber::WebSockets::Channel, "room") do |registration|
          adapter.install_channel_listener("room", registration) { |_, _| nil }
        end
        adapter.subscriber_count("room").should eq 1_u8
      end
    end
  end

  describe "#unsubscribe" do
    it "removes the backend listeners only, so Amber's registration for the path stays in place" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      list_of_installs = [] of String
      adapter.register_channel_once(Amber::WebSockets::Channel, "room") do |registration|
        list_of_installs << "first"
        adapter.install_channel_listener("room", registration) { |_, _| nil }
      end
      adapter.unsubscribe("room")
      adapter.subscriber_count("room").should eq 0_u8
      adapter.register_channel_once(Amber::WebSockets::Channel, "room") { list_of_installs << "second" }
      list_of_installs.should eq ["first"]
    end

    it "removes all subscribers from a topic" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      topic = "test_topic"
      sender_id = "sender_123"
      message = Amber::WebSockets::Message.parse(%({"event":"message","topic":"test_topic","payload":{"text":"Hello World","timestamp":123456}}))
      received_messages = [] of {String, Amber::WebSockets::Message}

      # Subscribe and verify it works
      adapter.subscribe(topic) do |sid, msg|
        received_messages << {sid, msg}
      end

      adapter.publish(topic, sender_id, message)
      sleep(0.1.seconds)
      received_messages.size.should eq(1)

      # Unsubscribe and verify messages are no longer delivered
      adapter.unsubscribe(topic)
      received_messages.clear

      adapter.publish(topic, sender_id, message)
      sleep(0.1.seconds)
      received_messages.size.should eq(0)
    end

    it "handles unsubscribing from non-existent topics" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new

      # Should not raise an error
      adapter.unsubscribe("non_existent_topic")
    end
  end

  describe "#subscriber_count" do
    it "returns correct count of subscribers" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      topic = "test_topic"

      adapter.subscriber_count(topic).should eq(0)

      # Add first subscriber
      adapter.subscribe(topic) do |_, _|
        # Empty listener
      end
      adapter.subscriber_count(topic).should eq(1)

      # Add second subscriber
      adapter.subscribe(topic) do |_, _|
        # Empty listener
      end
      adapter.subscriber_count(topic).should eq(2)

      # Unsubscribe all
      adapter.unsubscribe(topic)
      adapter.subscriber_count(topic).should eq(0)
    end

    it "returns 0 for non-existent topics" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new

      adapter.subscriber_count("non_existent_topic").should eq(0)
    end

    it "counts a topic's subscribers as a UInt32, and the adapter-wide count defaults to 0" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      adapter.subscribe("room") { |_, _| nil }
      adapter.subscribe("room") { |_, _| nil }
      typeof(adapter.subscriber_count("room")).should eq UInt32
      adapter.subscriber_count("room").should eq 2_u32
      typeof(adapter.subscriber_count).should eq UInt32
      adapter.subscriber_count.should eq 0_u32
    end

    context "at the boundary: a topic with no subscribers" do
      it "counts 0, and has_subscribers? is false" do
        adapter = Amber::Adapters::MemoryPubSubAdapter.new
        adapter.subscriber_count("room").should eq 0_u32
        adapter.has_subscribers?("room").should be_false
      end
    end

    context "just past the boundary: one subscriber" do
      it "counts 1, and has_subscribers? is true" do
        adapter = Amber::Adapters::MemoryPubSubAdapter.new
        adapter.subscribe("room") { |_, _| nil }
        adapter.subscriber_count("room").should_not eq 0_u32
        adapter.subscriber_count("room").should eq 1_u32
        adapter.has_subscribers?("room").should be_true
      end
    end
  end

  describe "#has_subscribers?" do
    it "returns true when topic has subscribers" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      topic = "test_topic"

      adapter.has_subscribers?(topic).should be_false

      adapter.subscribe(topic) do |_, _|
        # Empty listener
      end

      adapter.has_subscribers?(topic).should be_true
    end

    it "returns false for topics with no subscribers" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new

      adapter.has_subscribers?("empty_topic").should be_false
    end
  end

  describe "#active_topics" do
    it "returns list of topics with active subscribers" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new

      adapter.active_topics.should be_empty

      # Add subscribers to different topics
      adapter.subscribe("topic1") do |_, _|
        # Empty listener
      end

      adapter.subscribe("topic2") do |_, _|
        # Empty listener
      end

      active_topics = adapter.active_topics
      active_topics.should contain("topic1")
      active_topics.should contain("topic2")
      active_topics.size.should eq(2)
    end
  end

  describe "#stats" do
    it "returns correct statistics" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new

      stats = adapter.stats
      stats["total_topics"].should eq(0)
      stats["active_topics"].should eq(0)
      stats["total_subscribers"].should eq(0)

      # Add subscribers to topics
      adapter.subscribe("topic1") do |_, _|
        # Empty listener
      end

      adapter.subscribe("topic1") do |_, _|
        # Empty listener
      end

      adapter.subscribe("topic2") do |_, _|
        # Empty listener
      end

      stats = adapter.stats
      stats["total_topics"].should eq(2)
      stats["active_topics"].should eq(2)
      stats["total_subscribers"].should eq(3)
    end
  end

  describe "#unsubscribe_all" do
    it "removes all subscriptions" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new

      # Add multiple subscriptions
      adapter.subscribe("topic1") do |_, _|
        # Empty listener
      end

      adapter.subscribe("topic2") do |_, _|
        # Empty listener
      end

      adapter.subscriber_count("topic1").should eq(1)
      adapter.subscriber_count("topic2").should eq(1)

      # Clear all
      adapter.unsubscribe_all

      adapter.subscriber_count("topic1").should eq(0)
      adapter.subscriber_count("topic2").should eq(0)
      adapter.active_topics.should be_empty
    end
  end

  describe "error handling" do
    it "continues delivery to other subscribers when one fails" do
      adapter = Amber::Adapters::MemoryPubSubAdapter.new
      topic = "test_topic"
      sender_id = "sender_123"
      message = Amber::WebSockets::Message.parse(%({"event":"message","topic":"test_topic","payload":{"text":"Hello World","timestamp":123456}}))
      successful_deliveries = 0
      failed_deliveries = 0

      # Add subscriber that will fail
      adapter.subscribe(topic) do |_, _|
        failed_deliveries += 1
        raise "Subscriber error"
      end

      # Add subscriber that will succeed
      adapter.subscribe(topic) do |_, _|
        successful_deliveries += 1
      end

      # Publish message
      adapter.publish(topic, sender_id, message)

      sleep(0.1.seconds)

      # Both subscribers should have been called
      failed_deliveries.should eq(1)
      successful_deliveries.should eq(1)
    end
  end
end
