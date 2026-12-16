require "../../spec_helper"

# Test implementations to verify the adapter interfaces
class TestSessionAdapter < Amber::Adapters::SessionAdapter
  def get(session_id : String, key : String) : String?
    nil
  end

  def set(session_id : String, key : String, value : String) : Nil
  end

  def delete(session_id : String, key : String) : Nil
  end

  def destroy(session_id : String) : Nil
  end

  def exists?(session_id : String, key : String) : Bool
    false
  end

  def keys(session_id : String) : Array(String)
    Array(String).new
  end

  def values(session_id : String) : Array(String)
    Array(String).new
  end

  def to_hash(session_id : String) : Hash(String, String)
    Hash(String, String).new
  end

  def empty?(session_id : String) : Bool
    true
  end

  def expire(session_id : String, seconds : Int32) : Nil
  end

  def batch_set(session_id : String, hash : Hash(String, String)) : Nil
  end

  def batch(session_id : String, &block : Amber::Adapters::SessionBatchOperations ->) : Nil
  end
end

class TestPubSubAdapter < Amber::Adapters::PubSubAdapter
  # A backend that carries text, as a networked adapter does.
  getter list_of_published = [] of {String, String, String}
  @listeners = {} of String => (String, Amber::WebSockets::Message) -> Nil

  def publish(topic : String, sender_id : String, message : Amber::WebSockets::Message) : Nil
    list_of_published << {topic, sender_id, message.to_json}
    if listener = @listeners[topic]?
      listener.call(sender_id, Amber::WebSockets::Message.parse(message.to_json))
    end
  end

  def subscribe(topic : String, &block : (String, Amber::WebSockets::Message) -> Nil) : Nil
    @listeners[topic] = block
  end

  def unsubscribe(topic : String) : Nil
  end

  def unsubscribe_all : Nil
  end

  def close : Nil
  end
end

describe "Adapter Interfaces" do
  describe Amber::Adapters::SessionAdapter do
    it "defines the correct abstract interface" do
      # This test verifies that all required methods are defined as abstract
      # by attempting to create concrete implementations

      adapter = TestSessionAdapter.new

      # Test that all methods are callable with correct signatures
      adapter.get("session_1", "key").should be_nil
      adapter.exists?("session_1", "key").should be_false
      adapter.keys("session_1").should be_empty
      adapter.values("session_1").should be_empty
      adapter.to_hash("session_1").should be_empty
      adapter.empty?("session_1").should be_true
      adapter.healthy?.should be_true

      # Test that void methods don't raise
      adapter.set("session_1", "key", "value")
      adapter.delete("session_1", "key")
      adapter.destroy("session_1")
      adapter.expire("session_1", 60)
      adapter.batch_set("session_1", {"key" => "value"})
      adapter.close
    end
  end

  describe Amber::Adapters::PubSubAdapter do
    it "defines the correct abstract interface" do
      # This test verifies that all required methods are defined as abstract
      # by attempting to create concrete implementations

      adapter = TestPubSubAdapter.new

      # Test that all methods are callable with correct signatures
      message = Amber::WebSockets::Message.new("message", "test_topic", {"test" => "message"})

      adapter.healthy?.should be_true
      adapter.subscriber_count.should eq(0)
      adapter.active_topics.should be_empty

      # Test that void methods don't raise
      adapter.publish("test_topic", "sender_123", message)
      adapter.subscribe("test_topic") { |sender_id, msg| }
      adapter.unsubscribe("test_topic")
      adapter.unsubscribe_all
      adapter.close
    end

    describe "#publish" do
      it "hands the backend the message as JSON text" do
        adapter = TestPubSubAdapter.new
        adapter.publish("room", "sender_1", Amber::WebSockets::Message.new("message", "room:1", {"text" => "hi"}))
        adapter.list_of_published.should eq [{"room", "sender_1", %({"event":"message","topic":"room:1","payload":{"text":"hi"}})}]
      end

      context "at the boundary: the smallest message" do
        it "hands over an empty event and topic and no payload" do
          adapter = TestPubSubAdapter.new
          adapter.publish("room", "", Amber::WebSockets::Message.new("", ""))
          adapter.list_of_published.should eq [{"room", "", %({"event":"","topic":""})}]
        end
      end

      context "just past the boundary: text a backend returns without a topic" do
        it "is refused by Message.parse before any listener" do
          expect_raises(Amber::WebSockets::Decoders::DecoderError, %(Failed to decode JSON message: missing "topic")) do
            Amber::WebSockets::Message.parse(%({"event":"message"}))
          end
        end
      end
    end

    describe "#subscribe" do
      it "gives the listener the sender's ID and the message parsed back from text" do
        adapter = TestPubSubAdapter.new
        received = [] of {String, String}
        adapter.subscribe("room") { |sender_id, message| received << {sender_id, message.to_json} }
        adapter.publish("room", "sender_1", Amber::WebSockets::Message.parse(%({"event":"message","topic":"room:1","ref":"r1"})))
        received.should eq [{"sender_1", %({"event":"message","topic":"room:1","ref":"r1"})}]
      end

      context "at the boundary: a payload of every JSON kind" do
        it "parses each one back unchanged" do
          adapter = TestPubSubAdapter.new
          received = [] of String
          adapter.subscribe("room") { |_, message| received << message.payload.to_json }
          [%("text"), "0", "1.5", "true", "[1,{}]", %({"a":null})].each do |payload|
            adapter.publish("room", "s", Amber::WebSockets::Message.parse(%({"event":"message","topic":"room:1","payload":#{payload}})))
          end
          received.should eq [%("text"), "0", "1.5", "true", "[1,{}]", %({"a":null})]
        end
      end

      context "just past the boundary: another topic" do
        it "does not call the listener" do
          adapter = TestPubSubAdapter.new
          received = [] of String
          adapter.subscribe("room") { |_, message| received << message.topic }
          adapter.publish("lobby", "s", Amber::WebSockets::Message.new("message", "lobby:1"))
          received.should be_empty
        end
      end
    end
  end
end
