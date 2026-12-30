# Compiled and run by spec/amber/websockets/heartbeat_tls_error_spec.cr.
#
# The wire fails on every flush, first on the heartbeat ping, then on
# the close frame `disconnect!` writes. The socket is wrapped as the server
# wraps a connection (a `BoundedProtocol` that leaves the wire to the
# server). Each result is printed as `key=value`.
require "../../../src/amber"
require "../../../src/amber/tls"

# A TLS wire whose peer is gone: reads see end of stream and every flush
# raises the selected backend's error.
class ClosedTLSWire < IO
  getter? closed = false

  def read(slice : Bytes) : Int32
    0
  end

  def write(slice : Bytes) : Nil
  end

  def flush
    {% if flag?(:use_openssl) %}
      # Get the library's own exception from a connection at EOF.
      begin
        ::OpenSSL::SSL::Socket::Server.new(IO::Memory.new)
      rescue error : ::OpenSSL::SSL::Error
        STDOUT.puts "wire_failure=#{error.class}"
        raise error
      end
      raise "expected the closed TLS wire to fail"
    {% else %}
      raise ::Beryl::TLS::ConnectionClosed.new("the peer closed the connection")
    {% end %}
  end

  def close
    @closed = true
  end
end

class HeartbeatProbeChannel < Amber::WebSockets::Channel
  def handle_message(client_socket, msg) : Nil; end
end

struct HeartbeatProbeSocket < Amber::WebSockets::ClientSocket
  property list_of_disconnects = Array(String).new

  # Built from a request with no session; it names an owner so its
  # disconnect leaves a reconnection entry.
  def recovery_identity : String?
    "spec-user"
  end

  channel "probe_room:*", HeartbeatProbeChannel

  def on_disconnect
    list_of_disconnects.push(id)
    if context.request.path.starts_with?("/replay_")
      STDOUT.puts "#{context.request.path}_disconnect=#{state},#{list_of_disconnects.size}"
    end
  end

  def beat_once
    beat
  end

  def join(topic : String)
    on_message({event: "join", topic: topic}.to_json)
  end

  def registered? : Bool
    Amber::WebSockets::ClientSockets.client_sockets.has_key?(id)
  end

  def present? : Bool
    Amber::WebSockets::Presence.has_socket?("probe_room", id)
  end
end

wire = ClosedTLSWire.new
web_socket = HTTP::WebSocket.new(Amber::WebSockets::BoundedProtocol.new(wire, 1024, sync_close: false))
context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), HTTP::Server::Response.new(IO::Memory.new))
client_socket = HeartbeatProbeSocket.new(web_socket, context)
Amber::WebSockets::ClientSockets.add_client_socket(client_socket)
client_socket.join("probe_room:lobby")
STDOUT.puts "registered_before=#{client_socket.registered?}"
STDOUT.puts "present_before=#{client_socket.present?}"

HeartbeatProbeChannel.broadcast_to("probe_room:lobby", "notice", {"text" => "still here"})
STDOUT.puts "after_broadcast=#{client_socket.registered?}"

begin
  client_socket.beat_once
  STDOUT.puts "escaped=none"
rescue error
  STDOUT.puts "escaped=#{error.class}"
end
STDOUT.puts "registered_after=#{client_socket.registered?}"
STDOUT.puts "closed=#{web_socket.closed?}"
STDOUT.puts "wire_closed=#{wire.closed?}"
STDOUT.puts "disconnects=#{client_socket.list_of_disconnects.size}"
STDOUT.puts "present_after=#{client_socket.present?}"
STDOUT.puts "reconnection_entry=#{Amber::WebSockets::ClientSockets.has_disconnected_connection?(client_socket.connection_id)}"

# Exposes a real masked peer frame followed by a failed TLS close write.
class RejectedFrameWire < ClosedTLSWire
  getter flush_count = 0_u8

  def initialize(frame : Bytes)
    @incoming = IO::Memory.new(frame)
  end

  def read(slice : Bytes) : Int32
    @incoming.read(slice)
  end

  def flush : Nil
    @flush_count += 1_u8
    super
  end
end

struct HeartbeatProbeSocket
  # Records the selected protocol code before releasing the socket's state.
  def observe_rejected_frame(label : String) : Nil
    @socket.on_close do |code, _reason|
      STDOUT.puts "#{label}_code=#{code.value}"
      clean_up_after_disconnect
    end
  end
end

{
  {"fragmented_ping", Bytes[0x09, 0x80, 0, 0, 0, 0]},
  {"invalid_text", Bytes[0x81, 0x81, 0, 0, 0, 0, 0xff]},
}.each do |label, frame|
  failed_wire = RejectedFrameWire.new(frame)
  failed_connection = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(failed_wire, 125_u8, sync_close: false))
  failed_context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), HTTP::Server::Response.new(IO::Memory.new))
  failed_socket = HeartbeatProbeSocket.new(failed_connection, failed_context)
  Amber::WebSockets::ClientSockets.add_client_socket(failed_socket)
  failed_socket.join("probe_room:lobby")
  failed_socket.observe_rejected_frame(label)
  STDOUT.puts "#{label}_initial=#{failed_socket.registered?},#{failed_socket.present?},#{failed_socket.list_of_disconnects.size},#{failed_wire.flush_count}"
  failed_connection.run
  STDOUT.puts "#{label}_final=#{failed_socket.registered?},#{failed_socket.present?},#{failed_socket.list_of_disconnects.size},#{failed_wire.flush_count}"
  STDOUT.puts "#{label}_closed=#{failed_connection.closed?},#{failed_wire.closed?}"
end

# Captures the text frame even when its flush raises a TLS error.
class ReplyWire < ClosedTLSWire
  getter frame = IO::Memory.new
  getter flushes = 0_u8
  getter failure = "none"

  def initialize(@fail : Bool)
  end

  def write(slice : Bytes) : Nil
    @frame.write(slice)
  end

  def flush : Nil
    @flushes += 1_u8
    super if @fail
  rescue error : Amber::TLS::Backend::ProtocolError
    @failure = error.class.to_s
    raise error
  end

  def report(label : String) : Nil
    STDOUT.puts "#{label}_frame=#{String.new(frame.to_slice[2..])}"
    STDOUT.puts "#{label}_flush=#{flushes},#{failure}"
  end
end

class RefusingProbeChannel < Amber::WebSockets::Channel
  def handle_joined(client_socket, message) : Nil
    raise Amber::WebSockets::JoinRefused.new("Private room")
  end

  def handle_message(client_socket, msg) : Nil; end
end

struct HeartbeatProbeSocket
  channel "private_room:*", RefusingProbeChannel
  getter list_of_errors = [] of String

  def handle_error(ex : Exception, context : String = "unknown") : Nil
    list_of_errors << "#{context},#{ex.class},#{ex.message}"
  end

  def on_reconnect : Nil
    STDOUT.puts "#{context.request.path}_callback=#{state},#{Amber::WebSockets::ClientSockets.has_disconnected_connection?(connection_id)}"
  end

  def state : String
    "#{registered?},#{subscribed_to_topic?("probe_room:lobby")},#{subscribed_to_topic?("private_room:lobby")},#{present?}"
  end

  def finish : String
    disconnect!
    "none"
  rescue error : Amber::TLS::Backend::ProtocolError
    error.class.to_s
  end
end

{false, true}.each do |fail_send|
  # A refused join keeps the existing membership until disconnect.
  label = "refusal_#{fail_send}"
  reply = ReplyWire.new(fail_send)
  session = HTTP::WebSocket.new(Amber::WebSockets::BoundedProtocol.new(reply, 1024))
  owner = HeartbeatProbeSocket.new(session, context)
  Amber::WebSockets::ClientSockets.add_client_socket(owner)
  owner.join("probe_room:lobby")
  STDOUT.puts "#{label}_before=#{owner.state}"
  owner.join("private_room:lobby")
  reply.report(label)
  STDOUT.puts "#{label}_after=#{owner.state}"
  STDOUT.puts "#{label}_errors=#{owner.list_of_errors.join("|")}"
  close_result = owner.finish
  STDOUT.puts "#{label}_cleanup=#{owner.state},#{owner.list_of_disconnects.size},#{session.closed?},#{reply.closed?},#{close_result}"

  # The same owner reconnects. The endpoint reads EOF after the replay.
  label = "replay_#{fail_send}"
  Amber::WebSockets::ClientSockets.buffer_message(owner.connection_id, "missed")
  headers = HTTP::Headers{
    "Host" => "localhost", "Upgrade" => "websocket", "Connection" => "Upgrade",
    "Sec-WebSocket-Version" => "13", "Sec-WebSocket-Key" => "dGhlIHNhbXBsZSBub25jZQ==",
  }
  request = HTTP::Request.new("GET", "/#{label}?connection_id=#{owner.connection_id}", headers)
  upgrade = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
  Amber::WebSockets::Server.create_endpoint("/#{label}", HeartbeatProbeSocket).call(upgrade)
  handler = upgrade.response.upgrade_handler || raise "missing WebSocket upgrade"
  replay = ReplyWire.new(fail_send)
  handler.call(replay)
  replay.report(label)
  STDOUT.puts "#{label}_cleanup=#{Amber::WebSockets::ClientSockets.client_sockets.empty?},#{Amber::WebSockets::ClientSockets.has_disconnected_connection?(owner.connection_id)}"
end
