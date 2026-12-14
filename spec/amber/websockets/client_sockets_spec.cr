require "../../spec_helper"

module Amber::WebSockets
  # Records attempts before the normal session check and the actual wire write.
  struct HeartbeatTimingSocket < ClientSocket
    getter list_of_events = [] of String

    # Records the disconnect that removes this socket from the registry.
    def on_disconnect : Nil
      list_of_events << "disconnected"
    end

    protected def heartbeat : Nil
      list_of_events << "heartbeat"
      super
      list_of_events << "heartbeat_returned"
    end
  end
end

# A peer that stops accepting bytes while the local wire still appears open.
# An already closed IO skips the protocol's close write altogether.
private class FailedHeartbeatWire < IO::Memory
  getter flush_attempts = 0_u8

  def flush : Nil
    @flush_attempts += 1_u8
    raise IO::Error.new("heartbeat wire failed")
  end
end

# Record the first byte of each complete frame. The largest trace here is
# a six-byte text frame, a two-byte Ping and one control frame (127 bytes).
private class FailedPingWire < IO::Memory
  getter list_of_headers = [] of UInt8
  @frame_start = 0_u8

  def flush : Nil
    header = to_slice[@frame_start]
    @frame_start = size.to_u8
    list_of_headers << header
    return if header == 0x81_u8
    raise IO::Error.new("heartbeat control flush failed")
  end
end

private def heartbeat_timing_socket(wire : IO::Memory) : Amber::WebSockets::HeartbeatTimingSocket
  web_socket = HTTP::WebSocket.new(Amber::WebSockets::BoundedProtocol.new(wire, 1024_u16, sync_close: false))
  Amber::WebSockets::HeartbeatTimingSocket.new(web_socket, create_context(HTTP::Request.new("GET", "/")))
end

module Amber
  describe Amber::WebSockets::ClientSockets do
    describe "#add_client_socket" do
      it "stops before the first tick when a registered socket closes immediately" do
        socket = heartbeat_timing_socket(IO::Memory.new)
        job = WebSockets::ClientSockets.add_client_socket(socket)
        socket.disconnect!
        Fiber.yield
        job.dead?.should be_true
        socket.list_of_events.should eq ["disconnected"]
        WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should be_false
      end

      context "at the boundary: the peer disconnects during the heartbeat sleep" do
        it "ends the sleeping fiber without another heartbeat and keeps the other peer alive" do
          interval = Amber.settings.websockets.heartbeat_interval_seconds
          Amber.settings.websockets.heartbeat_interval_seconds = 1
          wire = IO::Memory.new
          peer_wire = IO::Memory.new
          socket = heartbeat_timing_socket(wire)
          peer = heartbeat_timing_socket(peer_wire)
          begin
            job = Amber::WebSockets::ClientSockets.add_client_socket(socket)
            Amber::WebSockets::ClientSockets.add_client_socket(peer)
            Fiber.yield
            job.dead?.should be_false
            socket.list_of_events.should be_empty
            Amber::WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should be_true
            socket.disconnect!
            socket.list_of_events.should eq ["disconnected"]
            bytes_after_close = wire.to_slice.dup
            500_u16.times do
              break if job.dead? && !peer.list_of_events.empty?
              sleep 10_u8.milliseconds
            end
            job.dead?.should be_true
            socket.list_of_events.should eq ["disconnected"]
            wire.to_slice.should eq bytes_after_close
            Amber::WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should be_false
            peer.list_of_events.first.should eq "heartbeat"
            peer_wire.size.should be > 0_u8
            Amber::WebSockets::ClientSockets.client_sockets.has_key?(peer.id).should be_true
          ensure
            Amber.settings.websockets.heartbeat_interval_seconds = interval
            socket.disconnect! unless socket.socket.closed?
            peer.disconnect! unless peer.socket.closed?
          end
        end
      end

      context "at the boundary: the socket closes during the second sleep" do
        it "keeps the first completed heartbeat and lets the other peer finish a second" do
          interval = Amber.settings.websockets.heartbeat_interval_seconds
          Amber.settings.websockets.heartbeat_interval_seconds = 1
          wire = IO::Memory.new
          socket = heartbeat_timing_socket(wire)
          peer = heartbeat_timing_socket(IO::Memory.new)
          begin
            job = WebSockets::ClientSockets.add_client_socket(socket)
            WebSockets::ClientSockets.add_client_socket(peer)
            500_u16.times do
              break if socket.list_of_events.size >= 2_u8
              sleep 10_u8.milliseconds
            end
            job.dead?.should be_false
            socket.list_of_events.should eq ["heartbeat", "heartbeat_returned"]
            wire.to_slice.should_not be_empty
            socket.disconnect!
            bytes_after_close = wire.to_slice.dup
            job.dead?.should be_false
            socket.list_of_events.should eq ["heartbeat", "heartbeat_returned", "disconnected"]
            WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should be_false
            500_u16.times do
              break if job.dead? && peer.list_of_events.size >= 4_u8
              sleep 10_u8.milliseconds
            end
            job.dead?.should be_true
            wire.to_slice.should eq bytes_after_close
            socket.list_of_events.should eq ["heartbeat", "heartbeat_returned", "disconnected"]
            peer.list_of_events.should eq ["heartbeat", "heartbeat_returned", "heartbeat", "heartbeat_returned"]
            WebSockets::ClientSockets.client_sockets.has_key?(peer.id).should be_true
          ensure
            Amber.settings.websockets.heartbeat_interval_seconds = interval
            socket.disconnect! unless socket.socket.closed?
            peer.disconnect! unless peer.socket.closed?
          end
        end
      end

      context "just past the boundary: the wire closes before the socket observes it" do
        it "returns normally after a write to an already closed wire" do
          interval = Amber.settings.websockets.heartbeat_interval_seconds
          Amber.settings.websockets.heartbeat_interval_seconds = 1
          wire = IO::Memory.new
          socket = heartbeat_timing_socket(wire)
          begin
            job = Amber::WebSockets::ClientSockets.add_client_socket(socket)
            Fiber.yield
            wire.close
            socket.socket.closed?.should be_false
            500_u16.times do
              break if job.dead?
              sleep 10_u8.milliseconds
            end
            job.dead?.should be_true
            socket.list_of_events.should eq ["heartbeat", "disconnected", "heartbeat_returned"]
            socket.socket.closed?.should be_true
            wire.closed?.should be_true
            Amber::WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should be_false
          ensure
            Amber.settings.websockets.heartbeat_interval_seconds = interval
            Amber::WebSockets::ClientSockets.remove_client_socket(socket)
          end
        end

        it "returns normally when the first heartbeat write and close both fail to flush" do
          interval = Amber.settings.websockets.heartbeat_interval_seconds
          Amber.settings.websockets.heartbeat_interval_seconds = 1
          wire = FailedHeartbeatWire.new
          socket = heartbeat_timing_socket(wire)
          begin
            job = Amber::WebSockets::ClientSockets.add_client_socket(socket)
            Fiber.yield
            wire.flush_attempts.should eq 0_u8
            socket.socket.closed?.should be_false
            500_u16.times do
              break if job.dead?
              sleep 10_u8.milliseconds
            end
            job.dead?.should be_true
            socket.list_of_events.should eq ["heartbeat", "disconnected", "heartbeat_returned"]
            socket.socket.closed?.should be_true
            wire.flush_attempts.should eq 2_u8
            wire.closed?.should be_true
            Amber::WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should be_false
          ensure
            Amber.settings.websockets.heartbeat_interval_seconds = interval
            Amber::WebSockets::ClientSockets.remove_client_socket(socket)
          end
        end

        it "accepts the text flush and returns normally after Ping and Close both fail" do
          interval = Amber.settings.websockets.heartbeat_interval_seconds
          Amber.settings.websockets.heartbeat_interval_seconds = 1
          wire = FailedPingWire.new
          socket = heartbeat_timing_socket(wire)
          begin
            job = WebSockets::ClientSockets.add_client_socket(socket)
            Fiber.yield
            wire.list_of_headers.should be_empty
            socket.socket.closed?.should be_false
            500_u16.times do
              break if job.dead?
              sleep 10_u8.milliseconds
            end
            job.dead?.should be_true
            wire.list_of_headers.should eq [0x81_u8, 0x89_u8, 0x88_u8]
            socket.list_of_events.should eq ["heartbeat", "disconnected", "heartbeat_returned"]
            wire.closed?.should be_true
            socket.socket.closed?.should be_true
            WebSockets::ClientSockets.client_sockets.has_key?(socket.id).should be_false
          ensure
            Amber.settings.websockets.heartbeat_interval_seconds = interval
            WebSockets::ClientSockets.remove_client_socket(socket)
          end
        end
      end

      it "should add the client socket to the list" do
        _, client_socket = create_user_socket
        WebSockets::ClientSockets.add_client_socket(client_socket)

        WebSockets::ClientSockets.client_sockets[client_socket.id].should eq client_socket
        WebSockets::ClientSockets.remove_client_socket(client_socket)
      end
    end

    describe "#remove_client_socket do" do
      it "should remove the client socket from the list" do
        _, client_socket = create_user_socket
        WebSockets::ClientSockets.add_client_socket(client_socket)
        WebSockets::ClientSockets.remove_client_socket(client_socket)

        WebSockets::ClientSockets.client_sockets[client_socket.id]?.should be_nil
      end
    end

    describe "#get_subscribers_for_topic" do
      it "should return all of the subscribers for the topic" do
        _, client_socket1 = create_user_socket
        _, client_socket2 = create_user_socket
        WebSockets::ClientSockets.add_client_socket(client_socket1)
        WebSockets::ClientSockets.add_client_socket(client_socket2)
        client_socket1.on_message({event: "join", topic: "user_room:123"}.to_json)
        client_socket2.on_message({event: "join", topic: "user_room:123"}.to_json)
        WebSockets::ClientSockets.get_subscribers_for_topic("user_room:123").values.should eq [client_socket1, client_socket2]
        WebSockets::ClientSockets.remove_client_socket(client_socket1)
        WebSockets::ClientSockets.remove_client_socket(client_socket2)
      end
    end
  end
end
