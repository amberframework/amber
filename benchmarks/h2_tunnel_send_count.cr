# Counts, per outbound WebSocket message over an HTTP/2 tunnel (RFC 8441)
# on a loopback TLS 1.3 connection (Beryl), the mutex lock takes and the
# payload copies the server's send makes, from `HTTP::WebSocket#send`
# through `Amber::WebSockets::BoundedProtocol` to the socket write. Card
# H2F-3.
#
# The client sends one small text message per round and the server answers
# it with one binary message of 36 or 2,508 bytes, so flow-control windows
# and the outbound queue never hold the answer back (the common case).
# Only the answering `send` is measured, in its own fiber
# (`benchmarks/h2_tunnel_send_count/h2_tunnel_send_probe.cr`). A copy counts when the
# bytes it moves hold the whole payload (copies of ciphertext, keys and
# headers do not); Beryl's socket mutexes are counted apart: an HTTP/1.1
# WebSocket takes them too.
#
#   crystal-alpha run --release benchmarks/h2_tunnel_send_count.cr
#
# Prints one `key=value` line per payload size and quantity.
require "./h2_tunnel_send_count/h2_tunnel_send_probe"
require "file_utils"
require "http/web_socket"
require "../src/amber/exceptions/configuration_error"
require "../src/amber/configuration/http2_config"
require "../src/amber/http2"
require "../src/amber/server/ssl"
require "../src/amber/tls"
require "../src/amber/websockets/bounded_protocol"

MESSAGE_COUNT    = 1_000
WARM_UP_COUNT    =    50
LIST_OF_PAYLOADS = [36, 2_508]
CHAIN_SCRIPT     = File.expand_path("../spec/fixtures/tls/make_spec_chain.sh", __DIR__)

# Records the connection each served WebSocket runs on, so its socket's
# mutexes can be told apart.
class Amber::HTTP2::ServeConnection
  class_property last_served_connection : Amber::HTTP2::ServeConnection? = nil

  def perform : Nil
    self.class.last_served_connection = self
    previous_def
  end

  def list_of_socket_mutexes : Array(Sync::Mutex)
    socket = @socket
    return [] of Sync::Mutex unless socket.is_a?(::Beryl::TLS::Socket)
    [socket.@write_mutex, socket.@handshake_mutex]
  end
end

# Answers "w<size>" (warm-up) and "c<size>" (counted) with a binary
# message of <size> bytes.
private class CountedAnswerHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    request = context.request
    response = context.response
    unless request.opens_websocket_over_http2?
      response.status = :not_found
      return
    end
    response.status = :ok
    response.upgrade do |io|
      if connection = Amber::HTTP2::ServeConnection.last_served_connection
        H2TunnelSendProbe.list_of_socket_mutexes = connection.list_of_socket_mutexes
      end
      protocol = Amber::WebSockets::BoundedProtocol.new(io, 1_048_576, sync_close: false)
      websocket = HTTP::WebSocket.new(protocol)
      list_of_answers = LIST_OF_PAYLOADS.to_h { |size| {size, Bytes.new(size) { |index| index.to_u8! }} }
      websocket.on_message do |message|
        answer = list_of_answers[message[1..].to_i]
        if message.starts_with?('c')
          H2TunnelSendProbe.measure { websocket.send(answer) }
        else
          websocket.send(answer)
        end
      end
      websocket.run
    end
  end
end

work_directory = File.tempname("h2-tunnel-send-count")
Dir.mkdir_p(work_directory)
begin
  made = Process.run("/bin/bash", [CHAIN_SCRIPT, work_directory], output: Process::Redirect::Close, error: STDERR)
  abort "make_spec_chain.sh failed" unless made.success?
  server = Amber::HTTP2::DualProtocolServer.new(CountedAnswerHandler.new, Amber::Configuration::HTTP2Config.new)
  address = Amber::TLS::BerylBackend.bind_listener(server, "127.0.0.1", 0,
    File.join(work_directory, "localhost_private_key.pem"), File.join(work_directory, "localhost_chain.pem"), false)
  spawn(name: "h2 tunnel send count server") { server.listen }

  client_context = ::Beryl::TLS::Context::Client.new
  client_context.ca_certificates = File.join(work_directory, "ca.pem")
  client = Amber::HTTP2::Client.new("localhost", address.port, client_context)
  session = client.open_websocket("/count")
  LIST_OF_PAYLOADS.each do |payload_bytesize|
    WARM_UP_COUNT.times do
      session.send("w#{payload_bytesize}")
      session.receive
    end
    H2TunnelSendProbe.payload = Bytes.new(payload_bytesize) { |index| index.to_u8! }
    H2TunnelSendProbe.reset
    MESSAGE_COUNT.times do
      session.send("c#{payload_bytesize}")
      answer = session.receive
      abort "wrong answer" unless answer.is_a?(Bytes) && answer.size == payload_bytesize
    end
    STDOUT.puts "payload_#{payload_bytesize}_lock_takes_per_message=#{(H2TunnelSendProbe.lock_count / MESSAGE_COUNT).round(3)}"
    STDOUT.puts "payload_#{payload_bytesize}_socket_lock_takes_per_message=#{(H2TunnelSendProbe.socket_lock_count / MESSAGE_COUNT).round(3)}"
    STDOUT.puts "payload_#{payload_bytesize}_payload_copies_per_message=#{(H2TunnelSendProbe.payload_copy_count / MESSAGE_COUNT).round(3)}"
  end
  session.close
  client.close
  server.close
ensure
  FileUtils.rm_rf(work_directory)
end
