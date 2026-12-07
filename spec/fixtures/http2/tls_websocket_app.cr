# Compiled and run by spec/amber/http2/client/tls_websocket_spec.cr. It
# serves a WebSocket echo with `Amber::HTTP2::DualProtocolServer` on
# Amber's TLS 1.3 listener (Beryl, ALPN h2), and opens WebSockets over
# HTTP/2 (RFC 8441) with `Amber::HTTP2::Client#open_websocket`.
#
# Only the files these need are required, so the build stays small. Each
# result is printed as `key=value`.
require "http/web_socket"
require "../../../src/amber/exceptions/configuration_error"
require "../../../src/amber/configuration/http2_config"
require "../../../src/amber/http2"
require "../../../src/amber/server/ssl"
require "../../../src/amber/tls"

# The directory make_spec_chain.sh wrote the chain into.
chain_directory = ARGV[0]
ca_file = File.join(chain_directory, "ca.pem")
chain_file = File.join(chain_directory, "localhost_chain.pem")
key_file = File.join(chain_directory, "localhost_private_key.pem")

# Accepts an extended CONNECT with `:protocol websocket` and echoes each
# message; answers "hello" to anything else.
private class TLSWebSocketEchoHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    request = context.request
    response = context.response
    unless request.opens_websocket_over_http2?
      response.print "hello"
      return
    end
    response.status = :ok
    response.upgrade do |io|
      websocket = HTTP::WebSocket.new(io, sync_close: false)
      websocket.on_message { |message| websocket.send("echo #{message}") }
      websocket.on_binary { |bytes| websocket.send(bytes) }
      websocket.run
    end
  end
end

# Records each connection the server serves, so the fixture can look at
# what a connection holds between messages.
class Amber::HTTP2::ServeConnection
  class_getter list_of_served_connections = [] of Amber::HTTP2::ServeConnection

  def perform : Nil
    self.class.list_of_served_connections << self
    previous_def
  end

  # The bytes of each buffer the connection holds now.
  def held_buffer_report : String
    tunnel_bytesize = 0
    @streams.each_value do |stream|
      if tunnel = stream.tunnel
        tunnel_bytesize += tunnel.@write_buffer.size
      end
    end
    core_outbound = @core.@outbound
    core_outbound_bytesize = core_outbound ? core_outbound.@capacity : 0
    # The kept `ReadBuffer` (h2c) and a borrowed read buffer still held.
    read_bytesize = @read_buffer.@bytes.size + (@lent_read_buffer.try(&.size) || 0)
    "read=#{read_bytesize} outbound_copy=#{@outbound_copy.size} core_outbound=#{core_outbound_bytesize} " \
    "parser=#{@core.@parser.retained_bytesize} tunnel=#{tunnel_bytesize} streams=#{@streams.size}"
  end
end

def client_context(ca_file : String) : ::Beryl::TLS::Context::Client
  context = ::Beryl::TLS::Context::Client.new
  context.ca_certificates = ca_file
  context
end

def report(key : String, & : -> _) : Nil
  value = begin
    yield
  rescue error : Exception
    "#{error.class}: #{error.message}"
  end
  STDOUT.puts "#{key}=#{value}"
end

server = Amber::HTTP2::DualProtocolServer.new(TLSWebSocketEchoHandler.new, Amber::Configuration::HTTP2Config.new)
address = Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 0, key_file, chain_file, false)
spawn(name: "tls websocket fixture server") { server.listen }

client = Amber::HTTP2::Client.new("localhost", address.port, client_context(ca_file))
report("ws_text") do
  session = client.open_websocket("/echo")
  session.send("over tls")
  reply = session.receive
  session.close
  "#{reply} #{session.receive?.inspect} #{client.protocol}"
end
report("ws_large") do
  session = client.open_websocket("/echo")
  message = Bytes.new(1_048_576) { |index| (index % 251).to_u8 }
  session.send(message)
  matches = session.receive == message
  session.close
  matches
end
report("ws_with_gets") do
  list_of_sessions = Array.new(3) { client.open_websocket("/echo") }
  list_of_sessions.each_with_index { |session, index| session.send("n#{index}") }
  replies = list_of_sessions.map(&.receive)
  hello = client.get("/").body
  list_of_sessions.each(&.close)
  "#{replies.join(",")} #{hello} #{server.http2_connection_count}"
end
client.close

# A lone WebSocket between messages: the connection waits on Beryl's
# plaintext and holds no read, outbound or tunnel buffer.
rest_client = Amber::HTTP2::Client.new("localhost", address.port, client_context(ca_file))
report("ws_at_rest") do
  session = rest_client.open_websocket("/echo")
  session.send("rest " + "x" * 3_000)
  session.receive
  # The server's handler goes back to waiting for the next message.
  sleep 100.milliseconds
  report = Amber::HTTP2::ServeConnection.list_of_served_connections.last.held_buffer_report
  session.close
  report
end
rest_client.close
server.close
