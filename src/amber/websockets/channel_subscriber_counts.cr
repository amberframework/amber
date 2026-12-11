module Amber
  module WebSockets
    # How many sockets of this server process are joined to each channel
    # topic, so a join can be refused once a topic holds
    # `websockets.max_subscribers_per_channel` sockets without scanning every
    # socket. `SubscriptionManager` takes a place before a join runs and
    # gives it back when the join is refused or the subscription is removed.
    # A topic's entry is deleted when its count reaches zero, so the table
    # holds only topics that have a subscriber: at most one entry for each
    # place held, which is at most the open sockets times
    # `websockets.max_channels_per_socket`.
    module ChannelSubscriberCounts
      extend self

      @@count_by_topic = Hash(String, Int32).new
      @@mutex = Mutex.new

      # Takes a place in *topic* and returns true, or returns false when
      # *topic* already holds *limit* sockets.
      def take_place_in?(topic : String, limit : Int32) : Bool
        @@mutex.synchronize do
          count = @@count_by_topic.fetch(topic, 0)
          return false if count >= limit

          @@count_by_topic[topic] = count + 1
          true
        end
      end

      # Gives back a place taken with `take_place_in?`.
      def give_back_place_in(topic : String) : Nil
        @@mutex.synchronize do
          count = @@count_by_topic.fetch(topic, 0) - 1
          if count > 0
            @@count_by_topic[topic] = count
          else
            @@count_by_topic.delete(topic)
          end
        end
      end

      # The number of sockets joined to *topic*.
      def count(topic : String) : Int32
        @@mutex.synchronize { @@count_by_topic.fetch(topic, 0) }
      end
    end
  end
end
