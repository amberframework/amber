# Compiled and run by spec/amber/http2/tls_http2_spec.cr. It serves a
# handler with `Amber::HTTP2::DualProtocolServer` on Amber's TLS 1.3
# listener (Beryl), offering `h2` and `http/1.1` in ALPN, then reaches it as
# three clients: one that picks h2 and sends a GET and a POST as HTTP/2
# frames, one that offers only http/1.1, and one that offers no ALPN.
# A fourth picks h2, asks for a large body and stops reading; the time the
# server takes to close that connection is printed.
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

# Answers /huge with 64 MiB, for a client that stops reading.
private class StalledReaderSpecHandler
  include HTTP::Handler

  getter huge_started = Atomic(Int32).new(0)

  def call(context : HTTP::Server::Context)
    huge_started.add(1)
    chunk = Bytes.new(16_384, 'a'.ord.to_u8)
    4096.times { context.response.write(chunk) }
  end
end

server = Amber::HTTP2::DualProtocolServer.new(TLSSpecHandler.new, Amber::Configuration::HTTP2Config.new)
address = Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 0, key_file, chain_file, false)
spawn(name: "tls http2 fixture server") { server.listen }

def tls_client(port : Int32, ca_file : String, list_of_alpn_protocols : Array(String), recv_buffer_size : Int32? = nil) : Amber::Beryl::TLS::Socket::Client
  context = Amber::Beryl::TLS::Context::Client.new
  context.ca_certificates = ca_file
  context.alpn_protocols = list_of_alpn_protocols unless list_of_alpn_protocols.empty?
  tcp_socket = TCPSocket.new("127.0.0.1", port)
  tcp_socket.recv_buffer_size = recv_buffer_size if recv_buffer_size
  Amber::Beryl::TLS::Socket::Client.new(tcp_socket, context, sync_close: true, hostname: "localhost")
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

# A client that picks h2, opens its windows to the maximum, asks for 64 MiB
# and then never reads again: the server must close it within the PING
# timeout plus the close grace period.
stalled_config = Amber::Configuration::HTTP2Config.new
stalled_config.ping_timeout_seconds = 0.5
stalled_handler = StalledReaderSpecHandler.new
stalled_server = Amber::HTTP2::DualProtocolServer.new(stalled_handler, stalled_config)
stalled_address = Amber::TLS::Backend.bind_listener(stalled_server, "127.0.0.1", 0, key_file, chain_file, false)
spawn(name: "tls http2 fixture stalled server") { stalled_server.listen }
stalled_socket = tls_client(stalled_address.port, ca_file, ["h2"], recv_buffer_size: 4096)
list_of_settings = [Amber::Mica::HTTP2::Setting.new(Amber::Mica::HTTP2::SettingId::InitialWindowSize, 2_147_483_647_u32)]
stalled_socket.write(Amber::Mica::HTTP2::PREFACE)
stalled_socket.write(Amber::Mica::HTTP2::SettingsFrame.new(list_of_settings).to_slice(max_frame_size: 16_384))
stalled_socket.write(Amber::Mica::HTTP2::WindowUpdateFrame.new(0_u32, (2_147_483_647 - 65_535).to_u32).to_slice(max_frame_size: 16_384))
list_of_headers = [Amber::Mica::HPACK::Header.new(":method", "GET"), Amber::Mica::HPACK::Header.new(":scheme", "https"),
                   Amber::Mica::HPACK::Header.new(":authority", "localhost"), Amber::Mica::HPACK::Header.new(":path", "/huge")]
block = Amber::Mica::HPACK::Encoder.new.encode(list_of_headers)
stalled_socket.write(Amber::Mica::HTTP2::HeadersFrame.new(1_u32, block, end_stream: true, end_headers: true).to_slice(max_frame_size: 16_384))
stalled_socket.flush
deadline = Time.instant + 5.seconds
until stalled_handler.huge_started.get == 1 || Time.instant > deadline
  sleep 5.milliseconds
end
stalled_since = Time.instant
deadline = stalled_since + 10.seconds
until stalled_server.http2_connection_count == 0 || Time.instant > deadline
  sleep 10.milliseconds
end
STDOUT.puts "stalled_connection_count=#{stalled_server.http2_connection_count}"
STDOUT.puts "stalled_closed_after_ms=#{(Time.instant - stalled_since).total_milliseconds.to_i}"
stalled_server.close
stalled_socket.close rescue IO::Error

server.close
