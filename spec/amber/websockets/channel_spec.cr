require "../../spec_helper"

# Records what a channel sends instead of writing it to sockets.
private class RecordingChannel < Amber::WebSockets::Channel
  getter list_of_sent = [] of {String, String}

  def handle_message(client_socket, msg) : Nil
  end

  private def send_to_subscribers(topic, json : String) : Nil
    list_of_sent << {topic, json}
  end
end

# A typed payload a channel sends.
private struct ChannelSpecNotice
  include JSON::Serializable

  getter text : String

  def initialize(@text : String)
  end
end

module Amber
  describe Amber::WebSockets::Channel do
    describe "#on_message" do
      it "should call `handle_message`" do
        message = Amber::WebSockets::Message.parse({"event" => "message", "topic" => "user_room:123", "subject" => "msg:new", "payload" => {"message" => "hey guys"}}.to_json)
        _, client_socket = create_user_socket
        Amber::WebSockets::ClientSockets.add_client_socket(client_socket)

        channel = client_socket.get_channel("user_room").not_nil!
        channel.handle_message(client_socket, message)

        channel.as(UserChannel).test_field.last.should eq "hey guys"

        Amber::WebSockets::ClientSockets.remove_client_socket(client_socket)
      end
    end

    describe "#subscribe_to_channel" do
      it "should call `handle_joined`" do
        _, client_socket = create_user_socket
        channel = client_socket.get_channel("user_room").not_nil!
        channel.subscribe_to_channel(client_socket, Amber::WebSockets::Message.new("join", "room:1"))
        channel.as(UserChannel).test_field.should contain("handle joined #{client_socket.id}")
      end

      it "should call `after_join` after `handle_joined`" do
        _, client_socket = create_user_socket
        channel = client_socket.get_channel("user_room").not_nil!
        channel.subscribe_to_channel(client_socket, Amber::WebSockets::Message.new("join", "room:1"))

        test_field = channel.as(UserChannel).test_field
        test_field.should contain("handle joined #{client_socket.id}")
        test_field.should contain("after join #{client_socket.id}")

        # Verify ordering: handle_joined comes before after_join
        joined_index = test_field.index("handle joined #{client_socket.id}").not_nil!
        after_index = test_field.index("after join #{client_socket.id}").not_nil!
        joined_index.should be < after_index
      end
    end

    describe "#unsubscribe_from_channel" do
      it "should call `handle_leave`" do
        _, client_socket = create_user_socket
        channel = client_socket.get_channel("user_room").not_nil!
        channel.unsubscribe_from_channel(client_socket)
        channel.as(UserChannel).test_field.should contain("handle leave #{client_socket.id}")
      end

      it "should call `after_leave` after `handle_leave`" do
        _, client_socket = create_user_socket
        channel = client_socket.get_channel("user_room").not_nil!
        channel.unsubscribe_from_channel(client_socket)

        test_field = channel.as(UserChannel).test_field
        test_field.should contain("handle leave #{client_socket.id}")
        test_field.should contain("after leave #{client_socket.id}")

        # Verify ordering: handle_leave comes before after_leave
        leave_index = test_field.index("handle leave #{client_socket.id}").not_nil!
        after_index = test_field.index("after leave #{client_socket.id}").not_nil!
        leave_index.should be < after_index
      end
    end

    describe "#rebroadcast!" do
      it "sends a Message as it is to its own topic" do
        channel = RecordingChannel.new("room")
        message = WebSockets::Message.parse(%({"event":"message","topic":"room:7","payload":{"text":"hi"},"ref":"r1"}))
        channel.rebroadcast!(message)
        channel.list_of_sent.should eq [{"room:7", %({"event":"message","topic":"room:7","payload":{"text":"hi"},"ref":"r1"})}]
      end

      it "sends a typed payload as a message event to the topic it names" do
        channel = RecordingChannel.new("room")
        channel.rebroadcast!(ChannelSpecNotice.new("saved"), "room:archive")
        channel.list_of_sent.should eq [{"room:archive", %({"event":"message","topic":"room:archive","payload":{"text":"saved"}})}]
      end

      context "at the boundary: no topic and no sender" do
        it "sends the payload to the channel's own path" do
          channel = RecordingChannel.new("room")
          channel.rebroadcast!("")
          channel.list_of_sent.should eq [{"room", %({"event":"message","topic":"room","payload":""})}]
        end

        it "wraps a Message given with a topic as the payload" do
          channel = RecordingChannel.new("room")
          channel.rebroadcast!(WebSockets::Message.new("join", "room:1"), "room:archive")
          channel.list_of_sent.should eq [{"room:archive", %({"event":"message","topic":"room:archive","payload":{"event":"join","topic":"room:1"}})}]
        end
      end

      context "just past the boundary: a payload JSON cannot hold" do
        it "refuses NaN with JSON::Error and sends nothing" do
          channel = RecordingChannel.new("room")
          expect_raises(JSON::Error, "NaN not allowed in JSON") do
            channel.rebroadcast!(Float64::NAN, "room:1")
          end
          channel.list_of_sent.should be_empty
        end
      end
    end

    describe "#broadcast!" do
      it "sends a Message as rebroadcast! does" do
        channel = RecordingChannel.new("room")
        channel.broadcast!(WebSockets::Message.new("message", "room:2", {"n" => 1}))
        channel.list_of_sent.should eq [{"room:2", %({"event":"message","topic":"room:2","payload":{"n":1}})}]
      end

      context "at the boundary: a payload and a topic" do
        it "sends the payload as a message event to the topic" do
          channel = RecordingChannel.new("room")
          channel.broadcast!({"n" => 0_u8}, "room:3")
          channel.list_of_sent.should eq [{"room:3", %({"event":"message","topic":"room:3","payload":{"n":0}})}]
        end
      end

      context "just past the boundary: a payload JSON cannot hold" do
        it "refuses NaN with JSON::Error and sends nothing" do
          channel = RecordingChannel.new("room")
          expect_raises(JSON::Error, "NaN not allowed in JSON") do
            channel.broadcast!(Float64::NAN)
          end
          channel.list_of_sent.should be_empty
        end
      end
    end

    describe "#handle_message" do
      it "should process the message" do
        message = Amber::WebSockets::Message.parse({"event" => "message", "topic" => "user_room:123", "subject" => "msg:new", "payload" => {"message" => "hey guys"}}.to_json)
        _, client_socket = create_user_socket
        channel = client_socket.get_channel("user_room").not_nil!

        channel.handle_message(client_socket, message)

        channel.as(UserChannel).test_field.last.should eq "hey guys"
      end
    end

    describe "#on_error" do
      it "should catch errors during subscribe_to_channel" do
        error_channel = ErrorChannel.new("error_room")
        _, client_socket = create_user_socket

        # This should not raise because on_error catches it
        error_channel.subscribe_to_channel(client_socket, Amber::WebSockets::Message.new("join", "room:1"))

        error_channel.list_of_errors.size.should eq 1
        error_channel.list_of_errors.first.message.should eq "join error"
      end
    end

    describe ".broadcast_to" do
      it "should broadcast to all subscribers of the topic" do
        chan = Channel(String).new
        http_server, ws = create_socket_server
        client_socket = Amber::WebSockets::ClientSockets.client_sockets.values.first
        Amber::WebSockets::ClientSockets.add_client_socket(client_socket)
        client_socket.on_message({event: "join", topic: "user_room:939"}.to_json)
        ws.on_message &->(msg : String) { chan.send(msg) }

        UserChannel.broadcast_to("user_room:939", "msg:new", {"message" => "server announcement"})

        msg = JSON.parse(chan.receive)
        msg["event"]?.should eq "msg:new"
        msg["topic"]?.should eq "user_room:939"
        msg["payload"]["message"]?.should eq "server announcement"

        client_socket.disconnect!
        http_server.close
      end
    end

    describe "presence tracking" do
      it "should track presence when a socket subscribes" do
        Amber::WebSockets::Channel.reset_presence

        _, client_socket = create_user_socket
        channel = client_socket.get_channel("user_room").not_nil!
        channel.subscribe_to_channel(client_socket, Amber::WebSockets::Message.new("join", "room:1"))

        presence = channel.presence_list
        presence.has_key?(client_socket.id).should be_true
        presence[client_socket.id]["socket_id"].should eq client_socket.id
        presence[client_socket.id].has_key?("joined_at").should be_true
      end

      it "should remove presence when a socket unsubscribes" do
        Amber::WebSockets::Channel.reset_presence

        _, client_socket = create_user_socket
        channel = client_socket.get_channel("user_room").not_nil!

        channel.subscribe_to_channel(client_socket, Amber::WebSockets::Message.new("join", "room:1"))
        channel.presence_list.has_key?(client_socket.id).should be_true

        channel.unsubscribe_from_channel(client_socket)
        channel.presence_list.has_key?(client_socket.id).should be_false
      end

      it "should return the count of present sockets" do
        Amber::WebSockets::Channel.reset_presence

        _, client_socket1 = create_user_socket
        _, client_socket2 = create_user_socket

        channel1 = client_socket1.get_channel("user_room").not_nil!
        channel2 = client_socket2.get_channel("user_room").not_nil!

        channel1.subscribe_to_channel(client_socket1, Amber::WebSockets::Message.new("join", "room:1"))
        channel2.subscribe_to_channel(client_socket2, Amber::WebSockets::Message.new("join", "room:1"))

        channel1.presence_count.should eq 2

        Amber::WebSockets::Channel.reset_presence
      end

      it "should be accessible at the class level" do
        Amber::WebSockets::Channel.reset_presence

        _, client_socket = create_user_socket
        channel = client_socket.get_channel("user_room").not_nil!

        channel.subscribe_to_channel(client_socket, Amber::WebSockets::Message.new("join", "room:1"))

        class_presence = UserChannel.presence_list("user_room")
        class_presence.has_key?(client_socket.id).should be_true

        Amber::WebSockets::Channel.reset_presence
      end

      it "should reset presence data" do
        Amber::WebSockets::Channel.reset_presence

        _, client_socket = create_user_socket
        channel = client_socket.get_channel("user_room").not_nil!

        channel.subscribe_to_channel(client_socket, Amber::WebSockets::Message.new("join", "room:1"))
        channel.presence_count.should be > 0

        Amber::WebSockets::Channel.reset_presence
        channel.presence_count.should eq 0
      end
    end

    describe "delivery to the topic a socket joined" do
      it "rebroadcasts a received message to every subscriber of its topic, and to no other topic" do
        http_server, alice = start_socket_server(ChatRoomSocket)
        port = port_of(http_server)
        alice_inbox = Channel(String).new(16)
        alice.on_message { |text| alice_inbox.send(text) }
        bob, bob_inbox = connect_recording_client(port)
        carol, carol_inbox = connect_recording_client(port)

        join_and_wait(alice, "chat_room:lobby", 1)
        join_and_wait(bob, "chat_room:lobby", 2)
        join_and_wait(carol, "chat_room:other", 1)
        drain(alice_inbox)
        drain(bob_inbox)
        drain(carol_inbox)

        alice.send({event: "message", topic: "chat_room:lobby", subject: "msg:new", payload: {message: "hello lobby"}}.to_json)

        bob_message = JSON.parse(receive_within(bob_inbox).should_not be_nil)
        bob_message["topic"].should eq "chat_room:lobby"
        bob_message["payload"]["message"].should eq "hello lobby"
        JSON.parse(receive_within(alice_inbox).should_not be_nil)["payload"]["message"].should eq "hello lobby"
        receive_within(carol_inbox, 200.milliseconds).should be_nil
      ensure
        [alice, bob, carol].each { |client| client.try(&.close) }
        http_server.try(&.close)
      end

      it "sends a presence_diff for a join and a leave to the subscribers of the joined topic, and to no other topic" do
        Amber::WebSockets::Channel.reset_presence
        http_server, alice = start_socket_server(ChatRoomSocket)
        port = port_of(http_server)
        alice_inbox = Channel(String).new(16)
        alice.on_message { |text| alice_inbox.send(text) }
        carol, carol_inbox = connect_recording_client(port)
        join_and_wait(alice, "chat_room:presence", 1)
        join_and_wait(carol, "chat_room:elsewhere", 1)
        drain(alice_inbox)
        drain(carol_inbox)

        bob, _ = connect_recording_client(port)
        join_and_wait(bob, "chat_room:presence", 2)

        join_diff = JSON.parse(receive_within(alice_inbox).should_not be_nil)
        join_diff["event"].should eq "presence_diff"
        join_diff["topic"].should eq "chat_room:presence"
        join_diff["payload"]["joins"].as_h.size.should eq 1

        bob.send({event: "leave", topic: "chat_room:presence"}.to_json)
        leave_diff = JSON.parse(receive_within(alice_inbox).should_not be_nil)
        leave_diff["event"].should eq "presence_diff"
        leave_diff["topic"].should eq "chat_room:presence"
        leave_diff["payload"]["leaves"].as_h.keys.should eq join_diff["payload"]["joins"].as_h.keys

        receive_within(carol_inbox, 200.milliseconds).should be_nil
      ensure
        [alice, bob, carol].each { |client| client.try(&.close) }
        http_server.try(&.close)
        Amber::WebSockets::Channel.reset_presence
      end

      it "sends a presence_diff to each topic a socket in two of them leaves" do
        http_server, alice = start_socket_server(ChatRoomSocket)
        port = port_of(http_server)
        alice_inbox = Channel(String).new(16)
        alice.on_message { |text| alice_inbox.send(text) }
        carol, carol_inbox = connect_recording_client(port)
        bob, _ = connect_recording_client(port)
        join_and_wait(alice, "chat_room:first", 1)
        join_and_wait(carol, "chat_room:second", 1)
        join_and_wait(bob, "chat_room:first", 2)
        join_and_wait(bob, "chat_room:second", 2)
        drain(alice_inbox)
        drain(carol_inbox)

        bob.send({event: "leave", topic: "chat_room:first"}.to_json)
        first_leave = JSON.parse(receive_within(alice_inbox).should_not be_nil)
        first_leave["topic"].should eq "chat_room:first"
        first_leave["payload"]["leaves"].as_h.size.should eq 1
        receive_within(carol_inbox, 200.milliseconds).should be_nil

        bob.send({event: "leave", topic: "chat_room:second"}.to_json)
        second_leave = JSON.parse(receive_within(carol_inbox).should_not be_nil)
        second_leave["topic"].should eq "chat_room:second"
        second_leave["payload"]["leaves"].as_h.keys.should eq first_leave["payload"]["leaves"].as_h.keys
      ensure
        [alice, bob, carol].each { |client| client.try(&.close) }
        http_server.try(&.close)
      end

      it "broadcast! sends to the topic it is given" do
        http_server, alice = start_socket_server(ChatRoomSocket)
        alice_inbox = Channel(String).new(16)
        alice.on_message { |text| alice_inbox.send(text) }
        join_and_wait(alice, "chat_room:announcements", 1)
        drain(alice_inbox)

        ChatRoomChannel.new("chat_room").broadcast!({"message" => "server announcement"}.to_json, "chat_room:announcements")

        message = JSON.parse(receive_within(alice_inbox).should_not be_nil)
        message["topic"].should eq "chat_room:announcements"
      ensure
        alice.try(&.close)
        http_server.try(&.close)
      end

      it "sends a value to the channel's own path when there is neither a topic nor a sender" do
        http_server, alice = start_socket_server(ChatRoomSocket)
        alice_inbox = Channel(String).new(16)
        alice.on_message { |text| alice_inbox.send(text) }
        join_and_wait(alice, "chat_room:quiet", 1)
        drain(alice_inbox)

        ChatRoomChannel.new("chat_room").rebroadcast!("no topic")

        receive_within(alice_inbox, 200.milliseconds).should be_nil
      ensure
        alice.try(&.close)
        http_server.try(&.close)
      end
    end

    describe "which topic a relayed message goes to" do
      payloads = {
        "another topic of the channel"  => JSON.parse(%({"event": "presence_diff", "topic": "relay_room:archive", "payload": "text"})),
        "a topic of another channel"    => JSON.parse(%({"event": "note", "topic": "chat_room:relay_neighbor", "payload": "text"})),
        "a topic inside a nested value" => JSON.parse(%({"payload": {"event": "note", "topic": "relay_room:archive"}})),
      }

      {"payload", "payload_to_topic", "broadcast_payload"}.each do |relay_call|
        payloads.each do |description, payload|
          it "#{relay_call}: goes to the topic the sender joined, with #{description} kept as payload" do
            with_relay_room do |sender, lobby_inbox, archive_inbox, chat_inbox|
              sender.send({event: "message", topic: "relay_room:lobby", subject: relay_call, payload: payload}.to_json)

              message = JSON.parse(receive_within(lobby_inbox).should_not be_nil)
              message.should eq JSON.parse({event: "message", topic: "relay_room:lobby", payload: payload}.to_json)
              receive_within(archive_inbox, 100.milliseconds).should be_nil
              receive_within(chat_inbox, 100.milliseconds).should be_nil
            end
          end
        end
      end

      it "payload_as_h: a client payload Hash cannot name its own room; it goes to the topic the sender joined" do
        with_relay_room do |sender, lobby_inbox, archive_inbox, chat_inbox|
          payload = JSON.parse(%({"event": "presence_diff", "topic": "relay_room:archive", "payload": "text"}))
          sender.send({event: "message", topic: "relay_room:lobby", subject: "payload_as_h", payload: payload}.to_json)

          message = JSON.parse(receive_within(lobby_inbox).should_not be_nil)
          message.should eq JSON.parse({event: "message", topic: "relay_room:lobby", payload: payload}.to_json)
          receive_within(archive_inbox, 100.milliseconds).should be_nil
          receive_within(chat_inbox, 100.milliseconds).should be_nil
        end
      end

      it "sends the received message as it is to the topic it was sent on, for a sender in two topics" do
        with_relay_room do |sender, lobby_inbox, archive_inbox, _|
          join_and_wait(sender, "relay_room:archive", 2)
          drain(archive_inbox)
          sent = {event: "message", topic: "relay_room:lobby", subject: "message", payload: {topic: "relay_room:archive"}}.to_json
          sender.send(sent)

          JSON.parse(receive_within(lobby_inbox).should_not be_nil).should eq JSON.parse(sent)
          receive_within(archive_inbox, 100.milliseconds).should be_nil
        end
      end

      it "sends the received message as payload to the topic the channel names" do
        with_relay_room do |sender, lobby_inbox, archive_inbox, _|
          sent = {event: "message", topic: "relay_room:lobby", subject: "message_to_topic", payload: "text"}.to_json
          sender.send(sent)

          message = JSON.parse(receive_within(archive_inbox).should_not be_nil)
          message["topic"].should eq "relay_room:archive"
          message["payload"].should eq JSON.parse(sent)
          receive_within(lobby_inbox, 100.milliseconds).should be_nil
        end
      end
    end
  end

  # Yields a sender in relay_room:lobby and the inboxes of a client in the
  # same room, one in another room of the channel, and one in a room of
  # another channel.
  private def self.with_relay_room(&) : Nil
    http_server, sender = start_socket_server(RelayRoomSocket)
    port = port_of(http_server)
    lobby, lobby_inbox = connect_recording_client(port)
    archive, archive_inbox = connect_recording_client(port)
    chat, chat_inbox = connect_recording_client(port)
    join_and_wait(sender, "relay_room:lobby", 1)
    join_and_wait(lobby, "relay_room:lobby", 2)
    join_and_wait(archive, "relay_room:archive", 1)
    join_and_wait(chat, "chat_room:relay_neighbor", 1)
    [lobby_inbox, archive_inbox, chat_inbox].each { |inbox| drain(inbox) }

    yield sender, lobby_inbox, archive_inbox, chat_inbox
  ensure
    [sender, lobby, archive, chat].each { |client| client.try(&.close) }
    http_server.try(&.close)
  end

  private def self.port_of(http_server : HTTP::Server) : Int32
    http_server.addresses.each do |address|
      return address.port if address.is_a?(Socket::IPAddress)
    end
    raise "the socket server listens on no TCP port"
  end

  # Connects a second client to the socket server on *port* and returns it
  # with a channel that receives each message it gets.
  private def self.connect_recording_client(port : Int32) : {HTTP::WebSocket, ::Channel(String)}
    inbox = ::Channel(String).new(16)
    client = HTTP::WebSocket.new("ws://127.0.0.1:#{port}")
    client.on_message { |text| inbox.send(text) }
    spawn { client.run }
    {client, inbox}
  end

  # Sends a join for *topic* and waits until it has *subscriber_count*
  # subscribers.
  private def self.join_and_wait(client : HTTP::WebSocket, topic : String, subscriber_count : Int32) : Nil
    client.send({event: "join", topic: topic}.to_json)
    wait_until { WebSockets::ClientSockets.get_subscribers_for_topic(topic).size == subscriber_count }
    WebSockets::ClientSockets.get_subscribers_for_topic(topic).size.should eq subscriber_count
  end

  # Returns the next message in *inbox*, or nil when none arrives within *wait_time*.
  private def self.receive_within(inbox : ::Channel(String), wait_time : Time::Span = 2.seconds) : String?
    select
    when text = inbox.receive
      text
    when timeout(wait_time)
      nil
    end
  end

  # Takes every message already waiting in *inbox*.
  private def self.drain(inbox : ::Channel(String)) : Nil
    while receive_within(inbox, 50.milliseconds)
    end
  end
end
