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
