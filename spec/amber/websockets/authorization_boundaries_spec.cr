require "../../spec_helper"
include SessionHelper

# The authorization boundaries of a socket endpoint: a handshake from
# another site's page is refused before the upgrade, a connection that
# `on_connect` refuses does nothing further, an earlier connection is
# recovered only by an accepted connection of the same owner (the same
# session, unless the socket names another owner), and a join that
# `handle_joined` refuses leaves the socket unsubscribed.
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

  def handle_joined(client_socket, message) : Nil
    raise Amber::WebSockets::JoinRefused.new("Unauthorized")
  end

  def after_join(client_socket)
    @@after_join_count += 1
  end

  def handle_message(client_socket, msg) : Nil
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

  def handle_message(client_socket, msg) : Nil; end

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
  headers["Host"] ||= "localhost"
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

# A socket that names no owner of its own: recovery is bound to the
# session, the default. It records the ids each connection had.
private struct SessionBoundSocket < Amber::WebSockets::ClientSocket
  class_property list_of_connection_ids = [] of String
  class_property list_of_reconnected_connection_ids = [] of String

  def on_connect : Bool
    @@list_of_connection_ids << connection_id
    true
  end

  def on_reconnect
    @@list_of_reconnected_connection_ids << connection_id
  end
end

# Runs one HTTP request through the Session pipe, as an action that does
# what the block does to its context, and returns the `Cookie` header the
# visitor's browser sends afterward.
private def cookie_after_request(cookie : String? = nil, &block : HTTP::Server::Context ->) : String?
  session_pipe = Amber::Pipe::Session.new
  session_pipe.next = ->(context : HTTP::Server::Context) do
    block.call(context)
    nil
  end
  headers = HTTP::Headers.new
  headers["Cookie"] = cookie if cookie
  response = create_request_and_return_io(session_pipe, HTTP::Request.new("GET", "/", headers))
  return cookie if response.cookies.empty?

  response.cookies.add_request_headers(HTTP::Headers.new)["Cookie"]
end

# Connects to *handler* with *cookie*, disconnects, buffers one message for
# the connection it leaves behind, and returns that connection's id.
private def disconnected_session_connection(handler : HTTP::Handler, resource : String, cookie : String?) : String
  SessionBoundSocket.list_of_connection_ids.clear
  headers = HTTP::Headers.new
  headers["Cookie"] = cookie if cookie
  frames_sent_to_client(handler, resource, headers) { }
  connection_id = SessionBoundSocket.list_of_connection_ids.last
  Amber::WebSockets::ClientSockets.buffer_message(connection_id, "missed")
  connection_id
end

# Every socket an example registered by hand. No request closes such a
# socket for the example, so `close_sockets_opened_by_the_example` does,
# and the files that run after this one find an empty registry.
private LIST_OF_SOCKETS_OPENED_BY_AN_EXAMPLE = [] of SessionBoundSocket

private def close_sockets_opened_by_the_example : Nil
  LIST_OF_SOCKETS_OPENED_BY_AN_EXAMPLE.each do |socket|
    socket.socket.close unless socket.socket.closed?
    Amber::WebSockets::ClientSockets.remove_client_socket(socket)
  end
  LIST_OF_SOCKETS_OPENED_BY_AN_EXAMPLE.clear
end

# A `SessionBoundSocket` that is connected and stays open, as the browser
# tab of the visitor who sends *cookie* holds it. Returns the socket and the
# wire the server writes to.
private def open_session_socket(cookie : String?) : {SessionBoundSocket, IO::Memory}
  headers = HTTP::Headers.new
  headers["Cookie"] = cookie if cookie
  wire = IO::Memory.new
  socket = SessionBoundSocket.new(HTTP::WebSocket.new(wire), create_context(HTTP::Request.new("GET", "/", headers)))
  Amber::WebSockets::ClientSockets.add_client_socket(socket)
  LIST_OF_SOCKETS_OPENED_BY_AN_EXAMPLE << socket
  {socket, wire}
end

# The fibers that close an ended session's sockets run when this one yields.
private def let_spawned_closes_run : Nil
  5.times { Fiber.yield }
end

# A wire whose reader has stopped reading: a write to it waits until the
# spec releases it.
private class StalledWire < IO
  getter release = Channel(Nil).new

  def read(slice : Bytes) : Int32
    0
  end

  def write(slice : Bytes) : Nil
    @release.receive?
  end
end

# A session socket whose `on_connect` waits until the spec lets it finish,
# as one that looks the user up in a database does.
private struct SlowConnectSocket < Amber::WebSockets::ClientSocket
  class_property connect_started = Channel(Nil).new
  class_property connect_may_finish = Channel(Nil).new
  class_property list_of_connection_ids = [] of String

  def on_connect : Bool
    @@list_of_connection_ids << connection_id
    @@connect_started.send(nil)
    @@connect_may_finish.receive
    true
  end
end

# A session socket that records each message it handles and then runs
# `after_message`.
private struct RecordingSessionSocket < Amber::WebSockets::ClientSocket
  class_property list_of_messages = [] of String
  class_property after_message : Proc(Nil) = -> { }

  def on_text_bytes(payload : Bytes) : Nil
    @@list_of_messages << String.new(payload)
    @@after_message.call
  end
end

# Ends the adapter session *cookie* names the way another server process
# that shares the session adapter does: the stored session is destroyed and
# this process is told nothing.
private def end_adapter_session_in_another_process(cookie : String?) : Nil
  cookie_after_request(cookie) do |context|
    store = context.session.as(Amber::Router::Session::AdapterSessionStore)
    store.adapter.destroy(store.session_id)
  end
end

private def session_id_in(cookie : String?) : String
  session_id = nil
  cookie_after_request(cookie) { |context| session_id = context.session.id_from_request }
  session_id.should_not be_nil
  session_id.to_s
end

private def with_heartbeat_interval(seconds : Int32, &)
  config = Amber.settings.websockets
  earlier_seconds = config.heartbeat_interval_seconds
  config.heartbeat_interval_seconds = seconds
  begin
    yield
  ensure
    config.heartbeat_interval_seconds = earlier_seconds
  end
end

private def with_shared_pubsub_adapter(&)
  server = Amber::Server.instance
  earlier_adapter = server.adapter_based_pubsub
  pubsub_adapter = Amber::Adapters::MemoryPubSubAdapter.new
  server.adapter_based_pubsub = pubsub_adapter
  begin
    yield pubsub_adapter
  ensure
    server.adapter_based_pubsub = earlier_adapter
  end
end

# The close codes the server wrote to *wire*.
private def close_codes_written_to(wire : IO::Memory) : Array(Int32)
  reader = HTTP::WebSocket::Protocol.new(IO::Memory.new(wire.to_slice.dup), masked: true, sync_close: false)
  list_of_codes = [] of Int32
  buffer = Bytes.new(4096)
  loop do
    received_packet = reader.receive(buffer)
    next unless received_packet.opcode.close?
    list_of_codes << IO::ByteFormat::NetworkEndian.decode(UInt16, buffer[0, 2]).to_i
  rescue IO::Error
    break
  end
  list_of_codes
end

private def text_frames_on_reconnect(handler : HTTP::Handler, resource : String, connection_id : String, cookie : String?) : Array(String)
  headers = HTTP::Headers.new
  headers["Cookie"] = cookie if cookie
  frames_sent_to_client(handler, "#{resource}?connection_id=#{connection_id}", headers) { }.select(&.opcode.text?).map(&.text)
end

# The status a handshake from *origin* gets at *handler*, sent to *host*.
# With *is_over_https* it arrives as a TLS-terminating proxy on loopback
# (which the default `server.trusted_proxies` trusts) forwards it.
private def handshake_status(handler : HTTP::Handler, resource : String, origin : String?, host : String = "app.example",
                             is_over_https : Bool = false) : Int32
  headers = HTTP::Headers{"Host" => host}
  headers["Origin"] = origin if origin
  headers["X-Forwarded-Proto"] = "https" if is_over_https
  headers["Upgrade"] = "websocket"
  headers["Connection"] = "Upgrade"
  headers["Sec-WebSocket-Version"] = HTTP::WebSocket::Protocol::VERSION
  headers["Sec-WebSocket-Key"] = SAMPLE_KEY
  request = HTTP::Request.new("GET", resource, headers)
  request.remote_address = Socket::IPAddress.new("127.0.0.1", 54_321) if is_over_https
  context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
  handler.call(context)
  context.response.upgrade_handler.should be_nil unless context.response.status_code == 101
  context.response.status_code
end

private def with_websocket_origins(allowed_origins : Array(String) = [] of String, origin_required : Bool = false, &)
  config = Amber.settings.websockets
  earlier_allowed_origins = config.allowed_origins
  earlier_origin_required = config.origin_required?
  config.allowed_origins = allowed_origins
  config.origin_required = origin_required
  begin
    yield
  ensure
    config.allowed_origins = earlier_allowed_origins
    config.origin_required = earlier_origin_required
  end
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
        Amber::WebSockets::ClientSockets.has_disconnected_connection?(connection_id).should be_true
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

    describe "recovery bound to the session, the default" do
      after_each { close_sockets_opened_by_the_example }

      it "gives a connection of the same session its buffered messages, under the id the client knows" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/session_same", SessionBoundSocket)
        cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
        connection_id = disconnected_session_connection(handler, "/authz/session_same", cookie)
        SessionBoundSocket.list_of_reconnected_connection_ids.clear

        text_frames_on_reconnect(handler, "/authz/session_same", connection_id, cookie).should eq ["missed"]
        SessionBoundSocket.list_of_reconnected_connection_ids.should eq [connection_id]
      end

      it "records nothing to recover for a connection that brought no session" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/session_none", SessionBoundSocket)
        connection_id = disconnected_session_connection(handler, "/authz/session_none", nil)

        Amber::WebSockets::ClientSockets.has_disconnected_connection?(connection_id).should be_false
        text_frames_on_reconnect(handler, "/authz/session_none", connection_id, nil).should be_empty
      end

      it "gives nothing to a visitor with no session who names a session's connection" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/session_stolen_id", SessionBoundSocket)
        cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
        connection_id = disconnected_session_connection(handler, "/authz/session_stolen_id", cookie)

        text_frames_on_reconnect(handler, "/authz/session_stolen_id", connection_id, nil).should be_empty
        text_frames_on_reconnect(handler, "/authz/session_stolen_id", connection_id, cookie).should eq ["missed"]
      end

      it "gives nothing to another session, and keeps the entry for its own" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/session_other", SessionBoundSocket)
        cookie_of_alice = cookie_after_request { |context| context.session["user_id"] = "7" }
        cookie_of_bob = cookie_after_request { |context| context.session["user_id"] = "8" }
        connection_id = disconnected_session_connection(handler, "/authz/session_other", cookie_of_alice)

        text_frames_on_reconnect(handler, "/authz/session_other", connection_id, cookie_of_bob).should be_empty
        text_frames_on_reconnect(handler, "/authz/session_other", connection_id, cookie_of_alice).should eq ["missed"]
      end

      it "gives nothing between two signed-out visitors whose sessions hold the same data" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/session_anonymous", SessionBoundSocket)
        cookie_of_first = cookie_after_request { |context| context.session["locale"] = "en" }
        cookie_of_second = cookie_after_request { |context| context.session["locale"] = "en" }
        connection_id = disconnected_session_connection(handler, "/authz/session_anonymous", cookie_of_first)

        text_frames_on_reconnect(handler, "/authz/session_anonymous", connection_id, cookie_of_second).should be_empty
      end

      it "is refused after the session is destroyed at sign-out, and after the next sign-in" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/session_destroyed", SessionBoundSocket)
        cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
        connection_id = disconnected_session_connection(handler, "/authz/session_destroyed", cookie)

        cookie_after_sign_out = cookie_after_request(cookie, &.session.destroy)
        text_frames_on_reconnect(handler, "/authz/session_destroyed", connection_id, cookie_after_sign_out).should be_empty

        cookie_after_next_sign_in = cookie_after_request(cookie_after_sign_out) { |context| context.session["user_id"] = "8" }
        text_frames_on_reconnect(handler, "/authz/session_destroyed", connection_id, cookie_after_next_sign_in).should be_empty
      end

      it "is refused after the session is given a new id" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/session_rotated", SessionBoundSocket)
        cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
        connection_id = disconnected_session_connection(handler, "/authz/session_rotated", cookie)

        cookie_after_rotation = cookie_after_request(cookie) do |context|
          context.session["user_id"].should eq "7"
          context.regenerate_session!
        end

        cookie_after_rotation.should_not eq cookie
        text_frames_on_reconnect(handler, "/authz/session_rotated", connection_id, cookie_after_rotation).should be_empty
      end

      %w(signed_cookie adapter).each do |store|
        it "is refused at once for a copy of the cookie held before sign-out (#{store} sessions)" do
          with_session_store(store) do
            handler = Amber::WebSockets::Server.create_endpoint("/authz/copy_before_sign_out_#{store}", SessionBoundSocket)
            cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
            connection_id = disconnected_session_connection(handler, "/authz/copy_before_sign_out_#{store}", cookie)

            cookie_after_request(cookie, &.session.destroy)

            text_frames_on_reconnect(handler, "/authz/copy_before_sign_out_#{store}", connection_id, cookie).should be_empty
            Amber::WebSockets::ClientSockets.has_disconnected_connection?(connection_id).should be_false
          end
        end

        it "is refused at once for a copy of the cookie held before the session got a new id (#{store} sessions)" do
          with_session_store(store) do
            handler = Amber::WebSockets::Server.create_endpoint("/authz/copy_before_rotation_#{store}", SessionBoundSocket)
            cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
            connection_id = disconnected_session_connection(handler, "/authz/copy_before_rotation_#{store}", cookie)

            cookie_after_request(cookie, &.regenerate_session!)

            text_frames_on_reconnect(handler, "/authz/copy_before_rotation_#{store}", connection_id, cookie).should be_empty
            Amber::WebSockets::ClientSockets.has_disconnected_connection?(connection_id).should be_false
          end
        end
      end

      %w(signed_cookie adapter).each do |store|
        it "closes a socket that is open at sign-out with code 1008, and the cookie from before recovers nothing (#{store} sessions)" do
          with_session_store(store) do
            handler = Amber::WebSockets::Server.create_endpoint("/authz/open_at_sign_out_#{store}", SessionBoundSocket)
            cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
            socket, wire = open_session_socket(cookie)

            cookie_after_request(cookie, &.session.destroy)
            let_spawned_closes_run

            socket.socket.closed?.should be_true
            close_codes_written_to(wire).should eq [1008]
            Amber::WebSockets::ClientSockets.has_disconnected_connection?(socket.connection_id).should be_false
            text_frames_on_reconnect(handler, "/authz/open_at_sign_out_#{store}", socket.connection_id, cookie).should be_empty
          end
        end

        it "closes a socket that is open when the session gets a new id (#{store} sessions)" do
          with_session_store(store) do
            cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
            socket, wire = open_session_socket(cookie)

            cookie_after_request(cookie, &.regenerate_session!)
            let_spawned_closes_run

            close_codes_written_to(wire).should eq [1008]
            Amber::WebSockets::ClientSockets.has_disconnected_connection?(socket.connection_id).should be_false
          end
        end

        it "records nothing for a connection of the ended session that closes after sign-out (#{store} sessions)" do
          with_session_store(store) do
            handler = Amber::WebSockets::Server.create_endpoint("/authz/closes_after_sign_out_#{store}", SessionBoundSocket)
            cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
            cookie_after_request(cookie, &.session.destroy)

            # A connection made with the old cookie after sign-out, closing later.
            connection_id = disconnected_session_connection(handler, "/authz/closes_after_sign_out_#{store}", cookie)

            Amber::WebSockets::ClientSockets.has_disconnected_connection?(connection_id).should be_false
            text_frames_on_reconnect(handler, "/authz/closes_after_sign_out_#{store}", connection_id, cookie).should be_empty
          end
        end

        it "recovers a connection of the session a fresh sign-in starts (#{store} sessions)" do
          with_session_store(store) do
            handler = Amber::WebSockets::Server.create_endpoint("/authz/fresh_sign_in_#{store}", SessionBoundSocket)
            cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
            cookie_after_sign_out = cookie_after_request(cookie, &.session.destroy)
            cookie_after_sign_in = cookie_after_request(cookie_after_sign_out) { |context| context.session["user_id"] = "7" }
            cookie_after_sign_in.should_not eq cookie

            connection_id = disconnected_session_connection(handler, "/authz/fresh_sign_in_#{store}", cookie_after_sign_in)

            text_frames_on_reconnect(handler, "/authz/fresh_sign_in_#{store}", connection_id, cookie_after_sign_in).should eq ["missed"]
          end
        end
      end

      %w(signed_cookie adapter).each do |store|
        it "closes every socket of the session and leaves another session's socket open (#{store} sessions)" do
          with_session_store(store) do
            cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
            cookie_of_another_device = cookie_after_request { |context| context.session["user_id"] = "7" }
            first_socket, first_wire = open_session_socket(cookie)
            second_socket, second_wire = open_session_socket(cookie)
            other_socket, other_wire = open_session_socket(cookie_of_another_device)

            cookie_after_request(cookie, &.session.destroy)
            let_spawned_closes_run

            close_codes_written_to(first_wire).should eq [1008]
            close_codes_written_to(second_wire).should eq [1008]
            first_socket.socket.closed?.should be_true
            second_socket.socket.closed?.should be_true
            other_socket.socket.closed?.should be_false
            close_codes_written_to(other_wire).should be_empty
            other_socket.socket.close
          end
        end

        it "answers the sign-out without waiting on a socket whose reader has stalled (#{store} sessions)" do
          with_session_store(store) do
            cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
            stalled_wire = StalledWire.new
            headers = HTTP::Headers{"Cookie" => cookie.to_s}
            stalled_socket = SessionBoundSocket.new(HTTP::WebSocket.new(stalled_wire), create_context(HTTP::Request.new("GET", "/", headers)))
            Amber::WebSockets::ClientSockets.add_client_socket(stalled_socket)
            LIST_OF_SOCKETS_OPENED_BY_AN_EXAMPLE << stalled_socket
            socket, wire = open_session_socket(cookie)

            # Returns while the stalled socket's close frame is still unwritten.
            cookie_after_sign_out = cookie_after_request(cookie, &.session.destroy)
            let_spawned_closes_run

            cookie_after_sign_out.should_not eq cookie
            close_codes_written_to(wire).should eq [1008]
            socket.socket.closed?.should be_true
            stalled_wire.release.close
            let_spawned_closes_run
          end
        end

        it "closes a handshake that was still in on_connect when its session ended (#{store} sessions)" do
          with_session_store(store) do
            handler = Amber::WebSockets::Server.create_endpoint("/authz/handshake_races_sign_out_#{store}", SlowConnectSocket)
            cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
            SlowConnectSocket.list_of_connection_ids.clear
            frames_of_handshake = Channel(Array(ServerFrame)).new(1)
            spawn do
              headers = HTTP::Headers{"Cookie" => cookie.to_s}
              frames_of_handshake.send(frames_sent_to_client(handler, "/authz/handshake_races_sign_out_#{store}", headers) { |client| send_text(client, "hello") })
            end
            SlowConnectSocket.connect_started.receive

            cookie_after_request(cookie, &.session.destroy)
            let_spawned_closes_run
            SlowConnectSocket.connect_may_finish.send(nil)
            list_of_frames = frames_of_handshake.receive

            list_of_frames.select(&.opcode.close?).map(&.close_code).first?.should eq 1008
            Amber::WebSockets::ClientSockets.has_disconnected_connection?(SlowConnectSocket.list_of_connection_ids.last).should be_false
            registered_count(SlowConnectSocket).should eq 0
          end
        end
      end

      describe "a session ended by another server process that shares the session adapter" do
        it "closes the connection with code 1008 at its next message, which is not handled" do
          with_session_store("adapter") do
            handler = Amber::WebSockets::Server.create_endpoint("/authz/ended_elsewhere_message", RecordingSessionSocket)
            cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
            RecordingSessionSocket.list_of_messages.clear
            RecordingSessionSocket.after_message = -> { end_adapter_session_in_another_process(cookie) }
            headers = HTTP::Headers{"Cookie" => cookie.to_s}

            list_of_frames = frames_sent_to_client(handler, "/authz/ended_elsewhere_message", headers) do |client|
              send_text(client, "before the session ended")
              send_text(client, "after the session ended")
            end

            RecordingSessionSocket.list_of_messages.should eq ["before the session ended"]
            list_of_frames.select(&.opcode.close?).map(&.close_code).first?.should eq 1008
          ensure
            RecordingSessionSocket.after_message = -> { }
          end
        end

        it "closes the connection with code 1008 within one heartbeat interval" do
          with_session_store("adapter") do
            with_heartbeat_interval(1) do
              cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
              socket, wire = open_session_socket(cookie)

              end_adapter_session_in_another_process(cookie)
              socket.socket.closed?.should be_false
              sleep 1.3.seconds

              socket.socket.closed?.should be_true
              close_codes_written_to(wire).should eq [1008]
              Amber::WebSockets::ClientSockets.has_disconnected_connection?(socket.connection_id).should be_false
            end
          end
        end

        it "recovers nothing with the cookie of the ended session, however long ago it ended" do
          with_session_store("adapter") do
            handler = Amber::WebSockets::Server.create_endpoint("/authz/ended_elsewhere_recovery", SessionBoundSocket)
            cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
            connection_id = disconnected_session_connection(handler, "/authz/ended_elsewhere_recovery", cookie)

            end_adapter_session_in_another_process(cookie)

            text_frames_on_reconnect(handler, "/authz/ended_elsewhere_recovery", connection_id, cookie).should be_empty
          end
        end

        it "keeps the connection of a session that still exists open across a heartbeat" do
          with_session_store("adapter") do
            with_heartbeat_interval(1) do
              cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
              socket, wire = open_session_socket(cookie)

              sleep 1.3.seconds

              socket.socket.closed?.should be_false
              close_codes_written_to(wire).should be_empty
              socket.socket.close
            end
          end
        end
      end

      describe "a cookie session ended by another server process" do
        it "leaves the connection open when no pub/sub adapter is shared: this process cannot know (the documented limit)" do
          with_session_store("signed_cookie") do
            with_heartbeat_interval(1) do
              cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
              socket, wire = open_session_socket(cookie)

              # The other process's sign-out leaves nothing here to find.
              sleep 1.3.seconds

              socket.socket.closed?.should be_false
              close_codes_written_to(wire).should be_empty
              socket.socket.close
            end
          end
        end

        it "closes the connection with code 1008 when the other process announces the end through the shared pub/sub adapter" do
          with_session_store("signed_cookie") do
            with_shared_pubsub_adapter do |pubsub_adapter|
              cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
              socket, wire = open_session_socket(cookie)
              digest = Amber::WebSockets::ClientSockets.session_digest(session_id_in(cookie))

              topic = Amber::WebSockets::ClientSockets::SESSION_ENDED_TOPIC
              pubsub_adapter.publish(topic, "another process", Amber::WebSockets::Message.new(Amber::WebSockets::ClientSockets::SESSION_ENDED_EVENT, topic, digest))
              let_spawned_closes_run

              socket.socket.closed?.should be_true
              close_codes_written_to(wire).should eq [1008]
            end
          end
        end

        it "keeps the connection open for an announcement with another event, a payload that is not a string, or no payload" do
          with_session_store("signed_cookie") do
            with_shared_pubsub_adapter do |pubsub_adapter|
              cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
              socket, wire = open_session_socket(cookie)
              digest = Amber::WebSockets::ClientSockets.session_digest(session_id_in(cookie))
              topic = Amber::WebSockets::ClientSockets::SESSION_ENDED_TOPIC
              event = Amber::WebSockets::ClientSockets::SESSION_ENDED_EVENT

              pubsub_adapter.publish(topic, "another process", Amber::WebSockets::Message.new("session_started", topic, digest))
              pubsub_adapter.publish(topic, "another process", Amber::WebSockets::Message.new(event, topic, {"digest" => digest}))
              pubsub_adapter.publish(topic, "another process", Amber::WebSockets::Message.new(event, topic))
              let_spawned_closes_run

              socket.socket.closed?.should be_false
              close_codes_written_to(wire).should be_empty
              socket.socket.close
            end
          end
        end

        it "announces a sign-out to the other processes as a digest of the session id" do
          with_session_store("signed_cookie") do
            with_shared_pubsub_adapter do |pubsub_adapter|
              cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
              session_id = session_id_in(cookie)
              list_of_announcements = [] of String
              pubsub_adapter.subscribe(Amber::WebSockets::ClientSockets::SESSION_ENDED_TOPIC) do |_sender_id, message|
                message.event.should eq Amber::WebSockets::ClientSockets::SESSION_ENDED_EVENT
                list_of_announcements << message.payload_as(String)
              end

              cookie_after_request(cookie, &.session.destroy)
              let_spawned_closes_run

              list_of_announcements.should contain(Amber::WebSockets::ClientSockets.session_digest(session_id))
              list_of_announcements.should_not contain(session_id)
              Amber::WebSockets::ClientSockets.session_digest("abc").should eq "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            end
          end
        end
      end

      it "runs on_connect under an id of the connection's own, never the one the client names" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/session_fresh_id", SessionBoundSocket)
        cookie = cookie_after_request { |context| context.session["user_id"] = "7" }
        connection_id = disconnected_session_connection(handler, "/authz/session_fresh_id", cookie)
        SessionBoundSocket.list_of_connection_ids.clear

        text_frames_on_reconnect(handler, "/authz/session_fresh_id", connection_id, cookie)

        SessionBoundSocket.list_of_connection_ids.size.should eq 1
        SessionBoundSocket.list_of_connection_ids.should_not contain(connection_id)
      end
    end

    describe "ClientSockets.recover_connection" do
      it "never matches a nil identity" do
        connection_id = disconnected_connection_of("alice")

        Amber::WebSockets::ClientSockets.recover_connection(connection_id, nil).should be_nil
        Amber::WebSockets::ClientSockets.recover_connection(connection_id, "alice").should_not be_nil
      end
    end

    describe "a session kept on the server" do
      it "names no id for a request that carried none, and a new one after destroy" do
        adapter = Amber::Adapters::MemorySessionAdapter.new
        cookies = Amber::Router::Cookies::Store.new(host: "localhost", secret: "s" * 64)
        store = Amber::Router::Session::AdapterSessionStore.new(adapter, cookies, "spec.session", 3600)
        store.id_from_request.should be_nil
        store["user_id"] = "7"
        session_id_before = store.session_id

        store.destroy

        store.session_id.should_not eq session_id_before
        store.empty?.should be_true
      end
    end

    describe "the Origin of a handshake" do
      it "is accepted when it is the application's own origin" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/origin_own", SessionBoundSocket)

        handshake_status(handler, "/authz/origin_own", "https://app.example").should eq 101
        handshake_status(handler, "/authz/origin_own", "http://app.example:3000", host: "app.example:3000").should eq 101
        handshake_status(handler, "/authz/origin_own", "https://app.example", host: "APP.example:443").should eq 101
      end

      {
        "another site"                           => "https://evil.example",
        "a sibling subdomain"                    => "https://uploads.app.example",
        "a parent domain"                        => "https://example",
        "the same host on another port"          => "https://app.example:8443",
        "a look-alike that continues past it"    => "https://app.example.evil.net",
        "a look-alike that carries it as a path" => "https://evil.net/app.example",
        "a look-alike with it as user info"      => "https://app.example@evil.net",
        "an opaque origin"                       => "null",
        "another scheme"                         => "file://app.example",
      }.each do |description, origin|
        it "is refused with 403 before the upgrade when it is #{description}" do
          handler = Amber::WebSockets::Server.create_endpoint("/authz/origin_cross", SessionBoundSocket)
          SessionBoundSocket.list_of_connection_ids.clear

          handshake_status(handler, "/authz/origin_cross", origin).should eq 403
          SessionBoundSocket.list_of_connection_ids.should be_empty
        end
      end

      it "drops the default port :80 from an http origin and from Host, and refuses another port or scheme" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/origin_port_80", SessionBoundSocket)

        handshake_status(handler, "/authz/origin_port_80", "http://app.example:80").should eq 101
        handshake_status(handler, "/authz/origin_port_80", "http://app.example", host: "app.example:80").should eq 101
        handshake_status(handler, "/authz/origin_port_80", "http://app.example:81").should eq 403
        handshake_status(handler, "/authz/origin_port_80", "ftp://app.example").should eq 403
      end

      it "is refused when a page loaded over plain HTTP opens a socket to the application reached over HTTPS" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/origin_downgrade", SessionBoundSocket)

        handshake_status(handler, "/authz/origin_downgrade", "http://app.example", is_over_https: true).should eq 403
        handshake_status(handler, "/authz/origin_downgrade", "https://app.example", is_over_https: true).should eq 101
      end

      it "is accepted when the settings list it, and only then" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/origin_listed", SessionBoundSocket)

        with_websocket_origins(allowed_origins: ["https://admin.example"]) do
          handshake_status(handler, "/authz/origin_listed", "https://admin.example").should eq 101
          handshake_status(handler, "/authz/origin_listed", "https://admin.example.evil.net").should eq 403
          handshake_status(handler, "/authz/origin_listed", "https://app.example").should eq 101
        end
        handshake_status(handler, "/authz/origin_listed", "https://admin.example").should eq 403
      end

      it "is accepted from anywhere under \"*\"" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/origin_any", SessionBoundSocket)

        with_websocket_origins(allowed_origins: ["*"]) do
          handshake_status(handler, "/authz/origin_any", "https://evil.example").should eq 101
        end
      end

      it "may be absent by default (a client that is not a browser), and is required when the settings say so" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/origin_absent", SessionBoundSocket)

        handshake_status(handler, "/authz/origin_absent", nil).should eq 101
        with_websocket_origins(origin_required: true) do
          handshake_status(handler, "/authz/origin_absent", nil).should eq 403
          handshake_status(handler, "/authz/origin_absent", "https://app.example").should eq 101
        end
      end

      it "refuses an entry in the settings that no browser could send" do
        config = Amber::Configuration::WebSocketsConfig.new
        {"app.example", "https://app.example/", "https://APP.example", "ftp://app.example", "https://"}.each do |entry|
          expect_raises(Amber::Exceptions::ConfigurationError, /not an origin/) { config.allowed_origins = [entry] }
        end
        config.allowed_origins = ["https://app.example", "http://localhost:3000", "*"]
        config.validate!
      end
    end

    describe "a join handle_joined refuses" do
      it "leaves the socket unsubscribed, tells handle_error, and delivers it no channel message" do
        handler = Amber::WebSockets::Server.create_endpoint("/authz/join", JoiningSocket)
        JoiningSocket.list_of_error_contexts.clear
        MembersOnlyChannel.list_of_errors.clear
        MembersOnlyChannel.list_of_messages.clear
        MembersOnlyChannel.after_join_count = 0

        list_of_frames = frames_sent_to_client(handler, "/authz/join") do |client|
          send_text(client, {event: "join", topic: "members:1"}.to_json)
          send_text(client, {event: "message", topic: "members:1", subject: "msg:new", payload: {message: "let me in"}}.to_json)
        end

        # The client is told the join was refused, and not why.
        list_of_frames.select(&.opcode.text?).map(&.text).should eq [%({"event":"join_refused","topic":"members:1"})]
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

        MembersOnlyChannel.new("members").subscribe_to_channel(socket, Amber::WebSockets::Message.new("join", "room:1")).should be_false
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
