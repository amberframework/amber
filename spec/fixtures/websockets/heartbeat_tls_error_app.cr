# Compiled and run by spec/amber/websockets/heartbeat_tls_error_spec.cr.
#
# The heartbeat (`ClientSocket#beat`) rescues `Beryl::TLS::Error` only
# in an app that requires "amber/tls", and the spec suite does not, so this
# program does. `ClientSocket` reaches the router, the validators and the
# server context, so it requires the whole framework, as an app does.
#
# The socket's wire raises `Beryl::TLS::ConnectionClosed` on every
# flush, as a TLS socket the peer has closed can: first on the ping, then on
# the close frame `disconnect!` writes. The socket is wrapped as the server
# wraps a connection (a `BoundedProtocol` that leaves the wire to the
# server). Each result is printed as `key=value`.
require "../../../src/amber"
require "../../../src/amber/tls"

# A TLS wire whose peer is gone: reads see end of stream and every flush
# raises the Beryl error.
class ClosedTLSWire < IO
  getter? closed = false

  def read(slice : Bytes) : Int32
    0
  end

  def write(slice : Bytes) : Nil
  end

  def flush
    raise ::Beryl::TLS::ConnectionClosed.new("the peer closed the connection")
  end

  def close
    @closed = true
  end
end

# Feeds a masked PING with FIN clear, then fails the protocol close flush.
class ProtocolCloseWire < ClosedTLSWire
  @input = IO::Memory.new(Bytes[0x09, 0x80, 0, 0, 0, 0])
  getter flush_count = 0_u8

  def read(slice : Bytes) : Int32
    @input.read(slice)
  end

  def flush : Nil
    @flush_count += 1_u8
    super
  end
end

class HeartbeatProbeChannel < Amber::WebSockets::Channel
  def handle_message(client_socket, msg); end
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
  end

  # Installs the same disconnect callback as Server.create_endpoint.
  def track_protocol_close : Nil
    @socket.on_close do |code, reason|
      STDOUT.puts "protocol_code=#{code.value}"
      clean_up_after_disconnect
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

protocol_wire = ProtocolCloseWire.new
connection = Amber::WebSockets::Connection.new(Amber::WebSockets::BoundedProtocol.new(protocol_wire, 1024_u16, sync_close: false))
protocol_context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), HTTP::Server::Response.new(IO::Memory.new))
probe = HeartbeatProbeSocket.new(connection, protocol_context)
Amber::WebSockets::ClientSockets.add_client_socket(probe)
probe.join("probe_room:lobby")
probe.track_protocol_close
STDOUT.puts "protocol_registered_before=#{probe.registered?}"
STDOUT.puts "protocol_present_before=#{probe.present?}"
STDOUT.puts "protocol_disconnects_before=#{probe.list_of_disconnects.size}"
STDOUT.puts "protocol_flushes_before=#{protocol_wire.flush_count}"
begin
  connection.run
  STDOUT.puts "protocol_escaped=none"
rescue error : ::Beryl::TLS::Error
  STDOUT.puts "protocol_escaped=#{error.class}: #{error.message}"
end
STDOUT.puts "protocol_flushes_after=#{protocol_wire.flush_count}"
STDOUT.puts "protocol_registered_after=#{probe.registered?}"
STDOUT.puts "protocol_present_after=#{probe.present?}"
STDOUT.puts "protocol_closed=#{connection.closed?}"
STDOUT.puts "protocol_wire_closed=#{protocol_wire.closed?}"
STDOUT.puts "protocol_disconnects_after=#{probe.list_of_disconnects.size}"
