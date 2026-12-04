# Compiled and run by spec/amber/http2/tls_http2_spec.cr. It serves a
# handler with `Amber::HTTP2::DualProtocolServer` on Amber's TLS 1.3
# listener (Beryl), offering `h2` and `http/1.1` in ALPN, then reaches it as
# three clients: one that picks h2 and sends a GET and a POST as HTTP/2
# frames, one that offers only http/1.1, and one that offers no ALPN.
#
# Only the files these need are required, so the build stays small. Each
# result is printed as `key=value`.
require "../../../src/amber/exceptions/configuration_error"
require "../../../src/amber/configuration/http2_config"
require "../../../src/amber/http2"
require "../../../src/amber/server/ssl"
require "../../../src/amber/tls"
require "../../support/http2_test_client"
require "http/client/response"

private alias BerylTLS = Amber::Beryl::TLS

# The directory make_spec_chain.sh wrote the chain into.
chain_directory = ARGV[0]
ca_file = File.join(chain_directory, "ca.pem")
chain_file = File.join(chain_directory, "localhost_chain.pem")
key_file = File.join(chain_directory, "localhost_private_key.pem")

private class TLSSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    request = context.request
    body = request.body.try(&.gets_to_end) || ""
    context.response.headers["X-Handled"] = "yes"
    context.response.print "#{request.method} #{request.path} #{body}".strip
  end
end

server = Amber::HTTP2::DualProtocolServer.new(TLSSpecHandler.new, Amber::Configuration::HTTP2Config.new)
address = Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 0, key_file, chain_file, false)
spawn(name: "tls http2 fixture server") { server.listen }

def tls_client(port : Int32, ca_file : String, list_of_alpn_protocols : Array(String)) : Amber::Beryl::TLS::Socket::Client
  context = Amber::Beryl::TLS::Context::Client.new
  context.ca_certificates = ca_file
  context.alpn_protocols = list_of_alpn_protocols unless list_of_alpn_protocols.empty?
  Amber::Beryl::TLS::Socket::Client.new(TCPSocket.new("127.0.0.1", port), context, sync_close: true, hostname: "localhost")
end

# HTTP/2 chosen through ALPN.
h2_socket = tls_client(address.port, ca_file, ["h2", "http/1.1"])
STDOUT.puts "h2_alpn=#{h2_socket.alpn_protocol}"
STDOUT.puts "h2_tls_version=#{h2_socket.tls_version}"
client = HTTP2TestClient.new(h2_socket)
get_result = client.response(client.send_request("GET", "/hello", scheme: "https"))
STDOUT.puts "h2_get_status=#{get_result.status}"
STDOUT.puts "h2_get_body=#{get_result.body_text}"
STDOUT.puts "h2_get_handled=#{get_result.header("x-handled")}"
post_result = client.response(client.send_request("POST", "/echo", body: ("p" * 100_000).to_slice, scheme: "https"))
STDOUT.puts "h2_post_status=#{post_result.status}"
STDOUT.puts "h2_post_body_bytes=#{post_result.body.size}"
STDOUT.puts "h2_post_body_start=#{post_result.body_text[0, 12]}"
client.close

# HTTP/1.1 on the same listener, chosen through ALPN, then with no ALPN.
{"http1" => ["http/1.1"], "no_alpn" => [] of String}.each do |label, list_of_protocols|
  socket = tls_client(address.port, ca_file, list_of_protocols)
  STDOUT.puts "#{label}_alpn=#{socket.alpn_protocol || "none"}"
  socket << "GET /plain HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
  socket.flush
  response = HTTP::Client::Response.from_io(socket)
  socket.close
  STDOUT.puts "#{label}_version=#{response.version}"
  STDOUT.puts "#{label}_status=#{response.status_code}"
  STDOUT.puts "#{label}_body=#{response.body}"
end

server.close
