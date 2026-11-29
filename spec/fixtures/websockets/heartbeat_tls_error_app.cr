# Compiled and run by spec/amber/websockets/heartbeat_tls_error_spec.cr.
#
# The heartbeat (`ClientSocket#beat`) rescues `Amber::Beryl::TLS::Error` only
# in an app that requires "amber/tls", and the spec suite does not, so this
# program does. `ClientSocket` reaches the router, the validators and the
# server context, so it requires the whole framework, as an app does.
#
# The socket's wire raises `Amber::Beryl::TLS::ConnectionClosed` on every
# flush, as a TLS socket the peer has closed can: first on the ping, then on
# the close frame `disconnect!` writes. Each result is printed as `key=value`.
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
    raise Amber::Beryl::TLS::ConnectionClosed.new("the peer closed the connection")
  end

  def close
    @closed = true
  end
end

struct HeartbeatProbeSocket < Amber::WebSockets::ClientSocket
  def beat_once
    beat
  end

  def is_registered? : Bool
    Amber::WebSockets::ClientSockets.client_sockets.has_key?(id)
  end
end

web_socket = HTTP::WebSocket.new(ClosedTLSWire.new)
context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), HTTP::Server::Response.new(IO::Memory.new))
client_socket = HeartbeatProbeSocket.new(web_socket, context)
Amber::WebSockets::ClientSockets.add_client_socket(client_socket)
STDOUT.puts "registered_before=#{client_socket.is_registered?}"

begin
  client_socket.beat_once
  STDOUT.puts "escaped=none"
rescue error
  STDOUT.puts "escaped=#{error.class}"
end
STDOUT.puts "registered_after=#{client_socket.is_registered?}"
STDOUT.puts "closed=#{web_socket.closed?}"
