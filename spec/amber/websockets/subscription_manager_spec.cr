require "../../spec_helper"

# Each socket joins at most `websockets.max_channels_per_socket` channels,
# and each channel topic holds at most `websockets.max_subscribers_per_channel`
# sockets. A join past either limit is refused with a `join_refused` reply
# that names the limit, and the socket stays open and usable.

# The payload the limit room's clients send: `{"text":"..."}`.
private struct LimitText
  include JSON::Serializable

  getter text : String
end

private class LimitChannel < Amber::WebSockets::Channel
  class_property list_of_messages = [] of String
  class_property? refuse_next_join = false
  class_property? raise_in_on_error = false

  def handle_joined(client_socket, message) : Nil
    return unless @@refuse_next_join

    @@refuse_next_join = false
    raise Amber::WebSockets::JoinRefused.new
  end

  def on_error(ex : Exception, client_socket)
    raise "the error hook failed" if @@raise_in_on_error
  end

  def handle_message(client_socket, msg) : Nil
    @@list_of_messages << msg.payload_as(LimitText).text
  end
end

private struct LimitSocket < Amber::WebSockets::ClientSocket
  channel "limit_room:*", LimitChannel
end

# A wire whose writes go nowhere, so a reply sent to the client costs no
# buffer growth in the measurement.
private class DiscardingWire < IO
  def read(slice : Bytes) : Int32
    0
  end

  def write(slice : Bytes) : Nil
  end
end

# A socket writing its frames to *wire*, built as the endpoint builds one.
private def limit_socket(wire : IO) : LimitSocket
  LimitSocket.new(HTTP::WebSocket.new(wire), create_context(HTTP::Request.new("GET", "/")))
end

private def send_event(client_socket : LimitSocket, event : String, topic : String, text : String = "") : Nil
  client_socket.on_text_bytes({event: event, topic: topic, payload: {text: text}}.to_json.to_slice)
end

# The text frames the server wrote to *wire*, as a client reads them.
private def text_frames_in(wire : IO::Memory) : Array(String)
  reader = HTTP::WebSocket::Protocol.new(IO::Memory.new(wire.to_slice), masked: true, sync_close: false)
  buffer = Bytes.new(4096)
  list_of_texts = [] of String
  loop do
    frame_info = reader.receive(buffer)
    list_of_texts << String.new(buffer[0, frame_info.size]) if frame_info.opcode.text?
  rescue IO::Error
    break
  end
  list_of_texts
end

private def join_refusals_in(wire : IO::Memory) : Array(String)
  text_frames_in(wire).select(&.includes?(%("event":"join_refused")))
end

# Runs the block with `websockets` settings read from *yaml*, as an
# application's settings file sets them.
private def with_websockets_settings(yaml : String, &) : Nil
  app_config = Amber.settings.to_app_config
  earlier_config = app_config.websockets
  begin
    app_config.websockets = Amber::Configuration::WebSocketsConfig.from_yaml(yaml)
  rescue ex : YAML::ParseException
    fail "the settings were refused: #{ex.message}"
  end
  begin
    yield
  ensure
    app_config.websockets = earlier_config
  end
end

module Amber
  describe Amber::WebSockets::SubscriptionManager do
    describe "#dispatch" do
      Spec.before_each do
        LimitChannel.list_of_messages.clear
        Amber::WebSockets::Channel.reset_presence
      end

      it "subscribes a socket to the channel it joins" do
        wire = IO::Memory.new
        client_socket = limit_socket(wire)
        send_event(client_socket, "join", "limit_room:golden")

        client_socket.subscribed_to_topic?("limit_room:golden").should be_true
        join_refusals_in(wire).should be_empty
        client_socket.disconnect!
      end

      context "at the boundary: 100 joins on one socket (websockets.max_channels_per_socket defaults to 100)" do
        it "accepts every join" do
          wire = IO::Memory.new
          client_socket = limit_socket(wire)
          100.times { |index| send_event(client_socket, "join", "limit_room:#{index}") }

          join_refusals_in(wire).should be_empty
          100.times { |index| client_socket.subscribed_to_topic?("limit_room:#{index}").should be_true }
          client_socket.disconnect!
        end
      end

      context "just past the boundary: the 101st join on one socket" do
        it "is refused with the exact reply, and the socket keeps its channels and stays usable" do
          wire = IO::Memory.new
          client_socket = limit_socket(wire)
          Amber::WebSockets::ClientSockets.add_client_socket(client_socket)
          100.times { |index| send_event(client_socket, "join", "limit_room:#{index}") }
          send_event(client_socket, "join", "limit_room:100")

          join_refusals_in(wire).should eq [%({"event":"join_refused","topic":"limit_room:100","reason":"too_many_channels"})]
          client_socket.subscribed_to_topic?("limit_room:100").should be_false
          client_socket.subscribed_to_topic?("limit_room:99").should be_true

          send_event(client_socket, "message", "limit_room:0", "still here")
          wait_until { !LimitChannel.list_of_messages.empty? }
          LimitChannel.list_of_messages.should eq ["still here"]

          send_event(client_socket, "leave", "limit_room:0")
          send_event(client_socket, "join", "limit_room:100")
          client_socket.subscribed_to_topic?("limit_room:100").should be_true
          join_refusals_in(wire).size.should eq 1
          client_socket.disconnect!
        end
      end

      it "takes the limit from the settings" do
        with_websockets_settings("max_channels_per_socket: 2") do
          wire = IO::Memory.new
          client_socket = limit_socket(wire)
          3.times { |index| send_event(client_socket, "join", "limit_room:#{index}") }

          join_refusals_in(wire).should eq [%({"event":"join_refused","topic":"limit_room:2","reason":"too_many_channels"})]
          client_socket.disconnect!
        end
      end

      # Measured 24,310,208 to 24,334,864 bytes in 6 runs (about 2.4 KB per
      # refused join, more than half of it decoding the client's JSON); the
      # ceiling is that plus about a third, within decision 0004's margin. Accepting
      # the same joins allocated over 400 MB, because each join copied the
      # socket's growing list of topics.
      it "counts 10,000 refused joins against an allocation ceiling of 32 MiB" do
        client_socket = limit_socket(DiscardingWire.new)
        Amber::WebSockets::ClientSockets.add_client_socket(client_socket)
        100.times { |index| send_event(client_socket, "join", "limit_room:#{index}") }
        list_of_refused_joins = Array.new(10_000) do |index|
          {event: "join", topic: "limit_room:#{100 + index}", payload: {text: ""}}.to_json.to_slice
        end

        allocated = bytes_allocated_by do
          list_of_refused_joins.each { |join| client_socket.on_text_bytes(join) }
        end

        allocated.should be < 32_u64 * 1_048_576
        client_socket.subscribed_to_topic?("limit_room:100").should be_false
        client_socket.subscribed_to_topic?("limit_room:10099").should be_false
        client_socket.disconnect!
      end

      context "at the boundary: 3 sockets in a channel limited to 3 (websockets.max_subscribers_per_channel)" do
        it "accepts every join" do
          with_websockets_settings("max_subscribers_per_channel: 3") do
            list_of_wires = Array.new(3) { IO::Memory.new }
            list_of_sockets = list_of_wires.map { |wire| limit_socket(wire) }
            list_of_sockets.each { |client_socket| send_event(client_socket, "join", "limit_room:lobby") }

            list_of_wires.each { |wire| join_refusals_in(wire).should be_empty }
            list_of_sockets.each { |client_socket| client_socket.subscribed_to_topic?("limit_room:lobby").should be_true }
            list_of_sockets.each(&.disconnect!)
          end
        end
      end

      context "just past the boundary: a 4th socket in a channel limited to 3" do
        it "is refused with the exact reply, joins another channel, and joins once a place is free" do
          with_websockets_settings("max_subscribers_per_channel: 3") do
            list_of_sockets = Array.new(3) { limit_socket(IO::Memory.new) }
            list_of_sockets.each { |client_socket| send_event(client_socket, "join", "limit_room:lobby") }
            fourth_wire = IO::Memory.new
            fourth_socket = limit_socket(fourth_wire)
            send_event(fourth_socket, "join", "limit_room:lobby")

            join_refusals_in(fourth_wire).should eq [%({"event":"join_refused","topic":"limit_room:lobby","reason":"channel_full"})]
            fourth_socket.subscribed_to_topic?("limit_room:lobby").should be_false

            send_event(fourth_socket, "join", "limit_room:side")
            fourth_socket.subscribed_to_topic?("limit_room:side").should be_true

            send_event(list_of_sockets[0], "leave", "limit_room:lobby")
            list_of_sockets[1].disconnect!
            send_event(fourth_socket, "join", "limit_room:lobby")
            fourth_socket.subscribed_to_topic?("limit_room:lobby").should be_true
            join_refusals_in(fourth_wire).size.should eq 1

            fifth_wire = IO::Memory.new
            fifth_socket = limit_socket(fifth_wire)
            send_event(fifth_socket, "join", "limit_room:lobby")
            fifth_socket.subscribed_to_topic?("limit_room:lobby").should be_true
            sixth_wire = IO::Memory.new
            sixth_socket = limit_socket(sixth_wire)
            send_event(sixth_socket, "join", "limit_room:lobby")
            join_refusals_in(sixth_wire).should eq [%({"event":"join_refused","topic":"limit_room:lobby","reason":"channel_full"})]

            [list_of_sockets[0], list_of_sockets[2], fourth_socket, fifth_socket, sixth_socket].each(&.disconnect!)
          end
        end
      end

      it "gives a place back when handle_joined refuses the join" do
        with_websockets_settings("max_subscribers_per_channel: 1") do
          refused_wire = IO::Memory.new
          refused_socket = limit_socket(refused_wire)
          LimitChannel.refuse_next_join = true
          send_event(refused_socket, "join", "limit_room:guarded")
          join_refusals_in(refused_wire).should eq [%({"event":"join_refused","topic":"limit_room:guarded"})]

          accepted_socket = limit_socket(IO::Memory.new)
          send_event(accepted_socket, "join", "limit_room:guarded")
          accepted_socket.subscribed_to_topic?("limit_room:guarded").should be_true
          [refused_socket, accepted_socket].each(&.disconnect!)
        end
      end

      it "gives a place back when the channel's on_error raises while it hears of a refused join" do
        with_websockets_settings("max_subscribers_per_channel: 1") do
          refused_socket = limit_socket(IO::Memory.new)
          LimitChannel.refuse_next_join = true
          LimitChannel.raise_in_on_error = true
          begin
            send_event(refused_socket, "join", "limit_room:fragile")
          ensure
            LimitChannel.raise_in_on_error = false
          end
          refused_socket.subscribed_to_topic?("limit_room:fragile").should be_false

          accepted_socket = limit_socket(IO::Memory.new)
          send_event(accepted_socket, "join", "limit_room:fragile")
          accepted_socket.subscribed_to_topic?("limit_room:fragile").should be_true
          [refused_socket, accepted_socket].each(&.disconnect!)
        end
      end
    end
  end
end
