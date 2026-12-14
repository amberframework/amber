# Standalone program compiled by spec/amber/websockets/removal_signature_spec.cr.
# It must not compile: a custom pub/sub adapter whose own unsubscribe takes a
# Symbol, so a String removal reaches the included module's method, which
# previous_def cannot wrap.
require "../../../../src/amber"

module SharedRemoval
  def unsubscribe(topic : String) : Nil
    storage.unsubscribe(topic)
  end
end

class RefusedRemovalAdapter < Amber::Adapters::PubSubAdapter
  include SharedRemoval
  getter storage = Amber::Adapters::MemoryPubSubAdapter.new

  def publish(topic : String, sender_id : String, message : JSON::Any) : Nil
    storage.publish(topic, sender_id, message)
  end

  def subscribe(topic : String, &block : (String, JSON::Any) -> Nil) : Nil
    storage.subscribe(topic, &block)
  end

  def unsubscribe(topic : Symbol) : Nil
    storage.unsubscribe(topic.to_s)
  end

  def unsubscribe_all : Nil
    storage.unsubscribe_all
  end

  def close : Nil
    storage.close
  end
end

RefusedRemovalAdapter.new.unsubscribe("room:lobby")
