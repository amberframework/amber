require "../../../spec_helper"

describe Amber::WebSockets::Adapters::MemoryAdapter do
  describe "#publish" do
    it "calls the path's listener with the sending socket's ID and the Message" do
      adapter = Amber::WebSockets::Adapters::MemoryAdapter.new
      _, client_socket = create_user_socket
      received = [] of {String, String}
      adapter.on_message("room", ->(sender_id : String, message : Amber::WebSockets::Message) { received << {sender_id, message.to_json}; nil })
      adapter.publish("room", client_socket, Amber::WebSockets::Message.new("message", "room:1", {"text" => "hi"}))
      wait_until { received.size >= 1 }
      received.map(&.[1]).should eq [%({"event":"message","topic":"room:1","payload":{"text":"hi"}})]
      received.first[0].size.should eq 36 # the socket's UUID
    end

    context "at the boundary: the smallest message" do
      it "delivers an empty event and topic and no payload" do
        adapter = Amber::WebSockets::Adapters::MemoryAdapter.new
        _, client_socket = create_user_socket
        received = [] of String
        adapter.on_message("room", ->(_sender_id : String, message : Amber::WebSockets::Message) { received << message.to_json; nil })
        adapter.publish("room", client_socket, Amber::WebSockets::Message.new("", ""))
        wait_until { received.size >= 1 }
        received.should eq [%({"event":"","topic":""})]
      end
    end

    context "just past the boundary: another path" do
      it "does not call the listener" do
        adapter = Amber::WebSockets::Adapters::MemoryAdapter.new
        _, client_socket = create_user_socket
        received = [] of String
        adapter.on_message("room", ->(_sender_id : String, message : Amber::WebSockets::Message) { received << message.topic; nil })
        adapter.publish("lobby", client_socket, Amber::WebSockets::Message.new("message", "lobby:1"))
        sleep 50.milliseconds
        received.should be_empty
      end
    end
  end
end
