require "../../spec_helper"

# The authorization boundaries of a socket endpoint: a connection that
# `on_connect` refuses does nothing further, an earlier connection is
# recovered only by an accepted connection of the same owner, and a join
# that `handle_joined` refuses leaves the socket unsubscribed.
#
# Each connection here is a real handshake through the endpoint's handler,
# followed by the client's frames read from an in-memory wire, so every
# frame has been read by the time the handler returns.

private SAMPLE_KEY = "dGhlIHNhbXBsZSBub25jZQ=="

private struct RefusedSocket < Amber::WebSockets::ClientSocket
  class_property list_of_messages = [] of String
  class_property disconnect_count = 0
  class_property reconnect_count = 0

  def on_connect : Bool
    false
  end

  def on_text_bytes(payload : Bytes) : Nil
    @@list_of_messages << String.new(payload)
  end

  def on_disconnect
    @@disconnect_count += 1
  end

  def on_reconnect
    @@reconnect_count += 1
  end
end

private struct RaisingConnectSocket < Amber::WebSockets::ClientSocket
  class_property list_of_error_contexts = [] of String
  class_property list_of_messages = [] of String

  def on_connect : Bool
    raise "the session store is down"
  end

  def on_text_bytes(payload : Bytes) : Nil
    @@list_of_messages << String.new(payload)
  end

  def handle_error(ex : Exception, context : String = "unknown")
    @@list_of_error_contexts << context
  end
end

# A socket whose connections belong to the user named in `X-User`, and
# which accepts only requests that name one.
private struct OwnedSocket < Amber::WebSockets::ClientSocket
  class_property list_of_reconnected_users = [] of String

  def user : String?
    context.request.headers["X-User"]?
  end

  def on_connect : Bool
    !user.nil?
  end

  def recovery_identity : String?
    user
  end

  def on_reconnect
    if reconnected_user = user
      @@list_of_reconnected_users << reconnected_user
    end
  end
end

private class MembersOnlyChannel < Amber::WebSockets::Channel
  class_property list_of_errors = [] of String
  class_property list_of_messages = [] of String
  class_property after_join_count = 0

  def handle_joined(client_socket, message)
    raise "Unauthorized"
  end

  def after_join(client_socket)
    @@after_join_count += 1
  end

  def handle_message(client_socket, msg)
    @@list_of_messages << msg.to_json
  end

  def on_error(ex : Exception, client_socket)
    @@list_of_errors << ex.message.to_s
  end
end

private class FailsAfterJoinChannel < Amber::WebSockets::Channel
  def after_join(client_socket)
    raise "the welcome message failed"
  end

  def handle_message(client_socket, msg); end

  def on_error(ex : Exception, client_socket); end
end

private struct JoiningSocket < Amber::WebSockets::ClientSocket
  class_property list_of_error_contexts = [] of String
  channel "members:*", MembersOnlyChannel
  channel "lobby:*", FailsAfterJoinChannel

  def handle_error(ex : Exception, context : String = "unknown")
    @@list_of_error_contexts << context
  end
end

private record ServerFrame, opcode : HTTP::WebSocket::Protocol::Opcode, payload : Bytes do
  def text : String
    String.new(payload)
  end

  def close_code : Int32
    IO::ByteFormat::NetworkEndian.decode(UInt16, payload[0, 2]).to_i
  end
end

# Opens a connection to *handler* at *resource*, sends what the block sends
# and then a close frame, and returns the frames the server sent.
private def frames_sent_to_client(handler : HTTP::Handler, resource : String, headers : HTTP::Headers = HTTP::Headers.new,
                                  & : HTTP::WebSocket::Protocol ->) : Array(ServerFrame)
  headers["Upgrade"] = "websocket"
  headers["Connection"] = "Upgrade"
  headers["Sec-WebSocket-Version"] = HTTP::WebSocket::Protocol::VERSION
  headers["Sec-WebSocket-Key"] = SAMPLE_KEY
  context = HTTP::Server::Context.new(HTTP::Request.new("GET", resource, headers), HTTP::Server::Response.new(IO::Memory.new))
  handler.call(context)
  context.response.status_code.should eq 101

  from_client = IO::Memory.new
  client = HTTP::WebSocket::Protocol.new(from_client, masked: true, sync_close: false)
  yield client
  client.close
  from_client.rewind

  to_client = IO::Memory.new
  upgrade_handler = context.response.upgrade_handler
  raise "the handler did not upgrade the connection" unless upgrade_handler
  upgrade_handler.call(IO::Stapled.new(from_client, to_client))

  to_client.rewind
  # A client-side reader: it accepts the unmasked frames a server sends.
  reader = HTTP::WebSocket::Protocol.new(to_client, masked: true, sync_close: false)
  list_of_frames = [] of ServerFrame
  buffer = Bytes.new(4096)
  loop do
    received_packet = reader.receive(buffer)
    list_of_frames << ServerFrame.new(received_packet.opcode, buffer[0, received_packet.size].dup)
  rescue IO::Error
    break
  end
  list_of_frames
end

private def send_text(client : HTTP::WebSocket::Protocol, text : String) : Nil
  client.send(text.to_slice, HTTP::WebSocket::Protocol::Opcode::TEXT)
end

# Records a disconnected connection of *user* on an `OwnedSocket` with one
# buffered message, and returns its connection id.
private def disconnected_connection_of(user : String) : String
  request = HTTP::Request.new("GET", "/", HTTP::Headers{"X-User" => user})
  socket = OwnedSocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(request))
  Amber::WebSockets::ClientSockets.track_disconnection(socket)
  Amber::WebSockets::ClientSockets.buffer_message(socket.connection_id, "missed by #{user}")
  socket.connection_id
end

private def registered_count(socket_class : T.class) : Int32 forall T
  Amber::WebSockets::ClientSockets.client_sockets.count { |_, client_socket| client_socket.is_a?(T) }
end

module Amber
  describe "WebSocket authorization boundaries" do
    Spec.before_each do
      Amber::WebSockets::ClientSockets.clear_disconnected_connections
      Amber::WebSockets::Channel.reset_presence
    end

    describe "a connection on_connect refuses" do
      it "is closed with 1008, reads no message, is never registered and gets no on_disconnect" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/refused", RefusedSocket)
        RefusedSocket.list_of_messages.clear
        RefusedSocket.disconnect_count = 0

        list_of_frames = frames_sent_to_client(handler, "/authz/refused") do |client|
          send_text(client, "unauthenticated secret")
          send_text(client, {event: "join", topic: "members:1"}.to_json)
        end

        list_of_frames.first.opcode.should eq HTTP::WebSocket::Protocol::Opcode::CLOSE
        list_of_frames.first.close_code.should eq HTTP::WebSocket::CloseCode::PolicyViolation.value
        list_of_frames.count(&.opcode.text?).should eq 0
        RefusedSocket.list_of_messages.should be_empty
        RefusedSocket.disconnect_count.should eq 0
        registered_count(RefusedSocket).should eq 0
      end

      it "leaves the earlier connection it names recoverable, with its buffered messages" do
        victim_connection_id = disconnected_connection_of("alice")
        handler = Amber::WebSockets::Server.create_endpoint("/authz/refused_recovery", RefusedSocket)
        RefusedSocket.reconnect_count = 0

        list_of_frames = frames_sent_to_client(handler, "/authz/refused_recovery?connection_id=#{victim_connection_id}") { }

        list_of_frames.count(&.opcode.text?).should eq 0
        RefusedSocket.reconnect_count.should eq 0
        entry = Amber::WebSockets::ClientSockets.recover_connection(victim_connection_id, "alice")
        entry.should_not be_nil
        entry.not_nil!.list_of_buffered_messages.should eq ["missed by alice"]
      end

      it "is refused when on_connect raises, and the error reaches handle_error" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/raising", RaisingConnectSocket)
        RaisingConnectSocket.list_of_error_contexts.clear
        RaisingConnectSocket.list_of_messages.clear

        list_of_frames = frames_sent_to_client(handler, "/authz/raising") do |client|
          send_text(client, "unauthenticated secret")
        end

        list_of_frames.first.close_code.should eq HTTP::WebSocket::CloseCode::PolicyViolation.value
        RaisingConnectSocket.list_of_error_contexts.should eq ["on_connect"]
        RaisingConnectSocket.list_of_messages.should be_empty
        registered_count(RaisingConnectSocket).should eq 0
      end
    end

    describe "recovering an earlier connection" do
      it "gives the buffered messages and on_reconnect to an accepted connection of the same owner" do
        connection_id = disconnected_connection_of("alice")
        handler = Amber::WebSockets::Server.create_endpoint("/authz/owner", OwnedSocket)
        OwnedSocket.list_of_reconnected_users.clear

        list_of_frames = frames_sent_to_client(handler, "/authz/owner?connection_id=#{connection_id}", HTTP::Headers{"X-User" => "alice"}) { }

        list_of_frames.select(&.opcode.text?).map(&.text).should eq ["missed by alice"]
        OwnedSocket.list_of_reconnected_users.should eq ["alice"]
      end

      it "gives nothing to an accepted connection of another owner, and keeps the entry for its owner" do
        connection_id = disconnected_connection_of("alice")
        handler = Amber::WebSockets::Server.create_endpoint("/authz/other_owner", OwnedSocket)
        OwnedSocket.list_of_reconnected_users.clear

        list_of_frames = frames_sent_to_client(handler, "/authz/other_owner?connection_id=#{connection_id}", HTTP::Headers{"X-User" => "bob"}) { }

        list_of_frames.count(&.opcode.text?).should eq 0
        OwnedSocket.list_of_reconnected_users.should be_empty

        # Bob's own disconnect was recorded under an id of his own, so
        # Alice's entry and its message are still hers to recover.
        Amber::WebSockets::ClientSockets.recover_connection(connection_id, "bob").should be_nil
        entry = Amber::WebSockets::ClientSockets.recover_connection(connection_id, "alice")
        entry.should_not be_nil
        entry.not_nil!.list_of_buffered_messages.should eq ["missed by alice"]
      end

      it "gives nothing to a refused connection that names the owner's connection" do
        connection_id = disconnected_connection_of("alice")
        handler = Amber::WebSockets::Server.create_endpoint("/authz/no_user", OwnedSocket)
        OwnedSocket.list_of_reconnected_users.clear

        list_of_frames = frames_sent_to_client(handler, "/authz/no_user?connection_id=#{connection_id}") { }

        list_of_frames.first.close_code.should eq HTTP::WebSocket::CloseCode::PolicyViolation.value
        list_of_frames.count(&.opcode.text?).should eq 0
        OwnedSocket.list_of_reconnected_users.should be_empty
        Amber::WebSockets::ClientSockets.has_recoverable_connection?(connection_id).should be_true
      end

      it "is taken once: a second connection of the owner gets a connection of its own" do
        connection_id = disconnected_connection_of("alice")
        handler = Amber::WebSockets::Server.create_endpoint("/authz/once", OwnedSocket)
        OwnedSocket.list_of_reconnected_users.clear

        first = frames_sent_to_client(handler, "/authz/once?connection_id=#{connection_id}", HTTP::Headers{"X-User" => "alice"}) { }
        Amber::WebSockets::ClientSockets.clear_disconnected_connections
        second = frames_sent_to_client(handler, "/authz/once?connection_id=#{connection_id}", HTTP::Headers{"X-User" => "alice"}) { }

        first.count(&.opcode.text?).should eq 1
        second.count(&.opcode.text?).should eq 0
        OwnedSocket.list_of_reconnected_users.should eq ["alice"]
      end
    end

    describe "a join handle_joined refuses" do
      it "leaves the socket unsubscribed, tells handle_error, and delivers it no channel message" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/join", JoiningSocket)
        JoiningSocket.list_of_error_contexts.clear
        MembersOnlyChannel.list_of_errors.clear
        MembersOnlyChannel.list_of_messages.clear
        MembersOnlyChannel.after_join_count = 0

        frames_sent_to_client(handler, "/authz/join") do |client|
          send_text(client, {event: "join", topic: "members:1"}.to_json)
          send_text(client, {event: "message", topic: "members:1", subject: "msg:new", payload: {message: "let me in"}}.to_json)
        end

        MembersOnlyChannel.list_of_errors.should eq ["Unauthorized"]
        JoiningSocket.list_of_error_contexts.should eq ["channel_join"]
        MembersOnlyChannel.after_join_count.should eq 0
        MembersOnlyChannel.list_of_messages.should be_empty
        Amber::WebSockets::Channel.presence_list("members").should be_empty
      end

      it "is not among the topic's subscribers while the connection is open" do
        request = HTTP::Request.new("GET", "/")
        socket = JoiningSocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(request))
        Amber::WebSockets::ClientSockets.add_client_socket(socket)
        JoiningSocket.list_of_error_contexts.clear

        socket.on_text_bytes({event: "join", topic: "members:1"}.to_json.to_slice)

        Amber::WebSockets::ClientSockets.get_subscribers_for_topic("members:1").size.should eq 0
        JoiningSocket.list_of_error_contexts.should eq ["channel_join"]
      ensure
        Amber::WebSockets::ClientSockets.remove_client_socket(socket) if socket
      end

      it "reports false from subscribe_to_channel" do
        request = HTTP::Request.new("GET", "/")
        socket = JoiningSocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(request))

        MembersOnlyChannel.new("members").subscribe_to_channel(socket, "{}").should be_false
      end
    end

    describe "a join whose after_join raises" do
      it "stays joined: handle_joined accepted it" do
        request = HTTP::Request.new("GET", "/")
        socket = JoiningSocket.new(HTTP::WebSocket.new(IO::Memory.new), create_context(request))
        Amber::WebSockets::ClientSockets.add_client_socket(socket)

        socket.on_text_bytes({event: "join", topic: "lobby:1"}.to_json.to_slice)

        Amber::WebSockets::ClientSockets.get_subscribers_for_topic("lobby:1").size.should eq 1
      ensure
        Amber::WebSockets::ClientSockets.remove_client_socket(socket) if socket
      end
    end
  end
end
