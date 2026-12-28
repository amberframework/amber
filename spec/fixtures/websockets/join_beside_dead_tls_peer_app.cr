# Compiled and run by spec/amber/websockets/join_beside_dead_tls_peer_spec.cr.
#
# A socket joins a room between two others: one whose TLS wire raises
# `Beryl::TLS::ConnectionClosed` on every flush, and a live one registered
# after it. Each result is printed as `key=value`.
require "../../../src/amber"
require "../../../src/amber/tls"

class ClosedTLSWire < IO
  def read(slice : Bytes) : Int32
    0
  end

  def write(slice : Bytes) : Nil
  end

  def flush
    raise ::Beryl::TLS::ConnectionClosed.new("the peer closed the connection")
  end
end

class NeighborChannel < Amber::WebSockets::Channel
  class_getter list_of_after_joins = [] of String

  def after_join(client_socket)
    @@list_of_after_joins << client_socket.id.to_s
  end

  def handle_message(client_socket, msg) : Nil; end
end

struct NeighborSocket < Amber::WebSockets::ClientSocket
  channel "neighbor_room:*", NeighborChannel

  def socket_id : String
    id.to_s
  end

  def join(topic : String)
    on_message({event: "join", topic: topic}.to_json)
  end
end

def join_room(wire : IO) : NeighborSocket
  web_socket = HTTP::WebSocket.new(Amber::WebSockets::BoundedProtocol.new(wire, 1024, sync_close: false))
  context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), HTTP::Server::Response.new(IO::Memory.new))
  client_socket = NeighborSocket.new(web_socket, context)
  Amber::WebSockets::ClientSockets.add_client_socket(client_socket)
  client_socket.join("neighbor_room:lobby")
  client_socket
end

join_room(ClosedTLSWire.new)
live_wire = IO::Memory.new
join_room(live_wire)
live_wire.clear
joiner = join_room(IO::Memory.new)

STDOUT.puts "after_join_ran=#{NeighborChannel.list_of_after_joins.includes?(joiner.socket_id)}"
STDOUT.puts "live_peer_got_diff=#{String.new(live_wire.to_slice).scrub.includes?(joiner.socket_id)}"
NeighborChannel.broadcast_to("neighbor_room:lobby", "note", {"text" => "to everyone"})
STDOUT.puts "live_peer_got_broadcast=#{String.new(live_wire.to_slice).scrub.includes?("to everyone")}"
