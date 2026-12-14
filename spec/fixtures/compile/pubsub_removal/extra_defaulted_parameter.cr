# Standalone program compiled by spec/amber/websockets/removal_signature_spec.cr.
# It must not compile: a custom pub/sub adapter whose removal method takes
# a topic and a defaulted reason, a shape the removal wrapper cannot repeat exactly.
require "../../../../src/amber"

class RefusedRemovalAdapter < Amber::Adapters::PubSubAdapter
  getter storage = Amber::Adapters::MemoryPubSubAdapter.new

  def publish(topic : String, sender_id : String, message : JSON::Any) : Nil
    storage.publish(topic, sender_id, message)
  end

  def subscribe(topic : String, &block : (String, JSON::Any) -> Nil) : Nil
    storage.subscribe(topic, &block)
  end

  def unsubscribe(topic : String, reason : String? = nil) : Nil
    storage.unsubscribe(topic)
  end

  def unsubscribe_all : Nil
    storage.unsubscribe_all
  end

  def close : Nil
    storage.close
  end
end

RefusedRemovalAdapter.new.unsubscribe("room:lobby")
