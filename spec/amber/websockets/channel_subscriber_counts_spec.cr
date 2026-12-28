require "../../spec_helper"

private class CountedChannel < Amber::WebSockets::Channel
  def handle_message(client_socket, msg) : Nil
  end
end

private struct CountedSocket < Amber::WebSockets::ClientSocket
  channel "counted_room:*", CountedChannel
end

private def counted_socket : CountedSocket
  CountedSocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(HTTP::Request.new("GET", "/")))
end

private def send_event(client_socket : CountedSocket, event : String, topic : String) : Nil
  client_socket.on_text_bytes({event: event, topic: topic}.to_json.to_slice)
end

module Amber::WebSockets
  describe ChannelSubscriberCounts do
    it "counts each socket joined to a topic once, and forgets the topic when the last one goes" do
      first_socket = counted_socket
      second_socket = counted_socket
      send_event(first_socket, "join", "counted_room:a")
      send_event(first_socket, "join", "counted_room:a")
      send_event(second_socket, "join", "counted_room:a")
      ChannelSubscriberCounts.count("counted_room:a").should eq 2

      send_event(first_socket, "leave", "counted_room:a")
      send_event(first_socket, "leave", "counted_room:a")
      ChannelSubscriberCounts.count("counted_room:a").should eq 1

      second_socket.disconnect!
      ChannelSubscriberCounts.count("counted_room:a").should eq 0
      first_socket.disconnect!
    end

    describe "#take_place_in?" do
      it "takes a place in an empty topic" do
        ChannelSubscriberCounts.take_place_in?("counted_room:golden", 2).should be_true
        ChannelSubscriberCounts.give_back_place_in("counted_room:golden")
      end

      context "at the boundary: the place that brings the topic to its limit" do
        it "is taken" do
          ChannelSubscriberCounts.take_place_in?("counted_room:direct", 2).should be_true
          ChannelSubscriberCounts.take_place_in?("counted_room:direct", 2).should be_true
          ChannelSubscriberCounts.count("counted_room:direct").should eq 2
          2.times { ChannelSubscriberCounts.give_back_place_in("counted_room:direct") }
        end
      end

      context "just past the boundary: a place in a topic at its limit" do
        it "is refused and the count stays at the limit" do
          2.times { ChannelSubscriberCounts.take_place_in?("counted_room:direct", 2) }
          ChannelSubscriberCounts.take_place_in?("counted_room:direct", 2).should be_false
          ChannelSubscriberCounts.count("counted_room:direct").should eq 2
          2.times { ChannelSubscriberCounts.give_back_place_in("counted_room:direct") }
        end
      end
    end

    describe "#give_back_place_in" do
      it "lowers the count by one" do
        2.times { ChannelSubscriberCounts.take_place_in?("counted_room:back", 5) }
        ChannelSubscriberCounts.give_back_place_in("counted_room:back")
        ChannelSubscriberCounts.count("counted_room:back").should eq 1
        ChannelSubscriberCounts.give_back_place_in("counted_room:back")
      end

      context "at the boundary: the last place of a topic" do
        it "forgets the topic, so a full topic opens again" do
          ChannelSubscriberCounts.take_place_in?("counted_room:last", 1).should be_true
          ChannelSubscriberCounts.give_back_place_in("counted_room:last")
          ChannelSubscriberCounts.count("counted_room:last").should eq 0
          ChannelSubscriberCounts.take_place_in?("counted_room:last", 1).should be_true
          ChannelSubscriberCounts.give_back_place_in("counted_room:last")
        end
      end

      context "just past the boundary: a topic holding no place" do
        it "leaves the count at 0, so it adds no place to the topic" do
          ChannelSubscriberCounts.give_back_place_in("counted_room:never")
          ChannelSubscriberCounts.count("counted_room:never").should eq 0
          ChannelSubscriberCounts.take_place_in?("counted_room:never", 1).should be_true
          ChannelSubscriberCounts.take_place_in?("counted_room:never", 1).should be_false
          ChannelSubscriberCounts.give_back_place_in("counted_room:never")
        end
      end
    end
  end
end
