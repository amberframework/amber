# Compiled and run by spec/amber/http2/client/tls_client_spec.cr. It serves
# a handler with `Amber::HTTP2::DualProtocolServer` on Amber's TLS 1.3
# listener (Beryl), offering `h2` and `http/1.1` in ALPN, and reaches it
# with `Amber::HTTP2::Client`, which picks h2. A second TLS listener offers
# only `http/1.1`; the same client API carries on there over HTTP/1.1.
#
# Only the files these need are required, so the build stays small. Each
# result is printed as `key=value`.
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

PLAIN_TEXT = "Amber speaks HTTP/2 over TLS. " * 300

private class TLSClientSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    request = context.request
    response = context.response
    case request.path
    when "/hello"
      response.print "hello #{request.version}"
    when "/stray"
      # More than the declared length, in the same TLS record: what follows
      # "ok" looks like a whole second response.
      response.content_length = 2
      response.print "okHTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nSTRAY!"
    when "/remote_port"
      response.print request.remote_address.as?(Socket::IPAddress).try(&.port)
    when "/echo"
      body = request.body.try(&.gets_to_end) || ""
      response.headers["X-Body-Bytesize"] = body.bytesize.to_s
      response.print body
    when "/large"
      bytesize = request.query_params["bytesize"].to_i
      written = 0
      while written < bytesize
        offset = written
        count = Math.min(16_384, bytesize - written)
        response.write(Bytes.new(count) { |index| ((offset + index) % 251).to_u8 })
        written += count
      end
    when "/stall"
      # Reads none of the request body, so a large upload blocks.
      sleep 3.seconds
    when "/empty"
      response.status_code = 204
    when "/gzip"
      response.headers["Content-Encoding"] = "gzip"
      response.write(::Mica::Gzip.encode(PLAIN_TEXT.to_slice))
    when "/br"
      response.headers["Content-Encoding"] = "br"
      response.write(::Mica::Brotli.encode(PLAIN_TEXT.to_slice))
    else
      response.status_code = 404
    end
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

# HTTP/2 chosen through ALPN.
server = Amber::HTTP2::DualProtocolServer.new(TLSClientSpecHandler.new, Amber::Configuration::HTTP2Config.new)
address = Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 0, key_file, chain_file, false)
spawn(name: "tls http2 client fixture server") { server.listen }

client = Amber::HTTP2::Client.new("localhost", address.port, client_context(ca_file))
report("h2_get") { response = client.get("/hello"); "#{response.status_code} #{response.body} #{response.version}" }
report("h2_protocol") { client.protocol }
report("h2_post") do
  body = "p" * 200_000
  response = client.post("/echo", body: body)
  "#{response.status_code} #{response.headers["X-Body-Bytesize"]} #{response.body == body}"
end
report("h2_head") { response = client.head("/hello"); "#{response.status_code} #{response.body.inspect}" }
report("h2_empty") { response = client.get("/empty"); "#{response.status_code} #{response.body?.inspect}" }
report("h2_large") do
  bytesize = 3 * 1_048_576
  body = client.get("/large?bytesize=#{bytesize}").body.to_slice
  "#{body.size} #{body == Bytes.new(bytesize) { |index| (index % 251).to_u8 }}"
end
report("h2_gzip") { client.get("/gzip").body == PLAIN_TEXT }
report("h2_br") { client.get("/br").body == PLAIN_TEXT }
report("h2_concurrent") do
  results = Channel(Bool).new(100)
  100.times do |index|
    spawn do
      ok = begin
        client.post("/echo", body: "n#{index}").body == "n#{index}"
      rescue Amber::HTTP2::Client::Error
        false
      end
      results.send(ok)
    end
  end
  list_of_results = Array.new(100) { results.receive }
  "#{list_of_results.count(true)} #{server.http2_connection_count}"
end
client.close

# A client whose context trusts nothing the server presents.
report("untrusted") do
  untrusted_client = Amber::HTTP2::Client.new("localhost", address.port, tls: true)
  untrusted_client.get("/hello").status_code
end

# A TLS listener that offers only http/1.1: the same client carries on over
# HTTP/1.1 on the connection the handshake opened.
http1_server = HTTP::Server.new(TLSClientSpecHandler.new)
http1_address = Amber::TLS::Backend.bind_listener(http1_server, "127.0.0.1", 0, key_file, chain_file, false,
  list_of_alpn_protocols: ["http/1.1"])
spawn(name: "tls http1 client fixture server") { http1_server.listen }
http1_client = Amber::HTTP2::Client.new("localhost", http1_address.port, client_context(ca_file))
report("http1_get") { response = http1_client.get("/hello"); "#{response.status_code} #{response.body} #{response.version}" }
report("http1_protocol") { http1_client.protocol }
report("http1_post") { response = http1_client.post("/echo", body: "ping"); "#{response.status_code} #{response.body}" }
report("http1_gzip") { http1_client.get("/gzip").body == PLAIN_TEXT }
report("http1_empty") { http1_client.get("/empty").status_code }
report("http1_stream") do
  http1_client.get("/large?bytesize=100000") { |response| response.body_io.gets_to_end.bytesize }
end
report("http1_after_stream") { http1_client.get("/hello").body }
http1_client.close

# A clean TLS session is kept (reuses_a_clean_tls_session): two requests in
# a row arrive from the same client port. Then a response with decrypted
# bytes past its end (closes_a_tls_session_holding_unread_plaintext_before_reuse)
# on that same session: the next request must get its own response, on a
# new connection, never the stray bytes.
stray_client = Amber::HTTP2::Client.new("localhost", http1_address.port, client_context(ca_file))
clean_port = stray_client.get("/remote_port").body
report("http1_clean_ports") { "#{clean_port} #{stray_client.get("/remote_port").body}" }
report("http1_stray_first") { stray_client.get("/stray").body }
report("http1_stray_second") { stray_client.get("/hello").body }
report("http1_stray_new_connection") { stray_client.get("/remote_port").body != clean_port }
stray_client.close

# The TCP socket under a TLS session counts the bytes Beryl writes through
# it: the handshake, then each record, below the TLS layer.
counted_tcp_socket = Amber::HTTP2::Client::UpstreamSocket.new("127.0.0.1", http1_address.port)
counted_tcp_socket.sync = false
counted_tls_context = client_context(ca_file)
counted_tls_context.alpn_protocols = ["http/1.1"]
counted_tls_socket = ::Beryl::TLS::Socket::Client.new(counted_tcp_socket, counted_tls_context, sync_close: true, hostname: "localhost")
report("tls_counted_bytes") do
  after_handshake = counted_tcp_socket.count_of_bytes_written
  counted_tls_socket << "GET /hello HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
  counted_tls_socket.flush
  after_request = counted_tcp_socket.count_of_bytes_written
  HTTP::Client::Response.from_io(counted_tls_socket)
  after_handshake > 0 && after_request - after_handshake > 50
end
counted_tls_socket.close

# A request blocked writing a large body over TLS (the server reads none of
# it): `close` must return at once, without waiting on the TLS socket's
# write lock, and the request must fail.
stalled_client = Amber::HTTP2::Client.new("localhost", http1_address.port, client_context(ca_file))
stalled_outcome = Channel(String).new(1)
spawn do
  stalled_client.post("/stall", body: "u" * 64_000_000)
  stalled_outcome.send("finished")
rescue error : Amber::HTTP2::Client::Error
  stalled_outcome.send(error.class.name)
end
sleep 500.milliseconds
close_started_at = Time.instant
stalled_client.close
STDOUT.puts "http1_close_while_writing_ms=#{(Time.instant - close_started_at).total_milliseconds.to_i}"
report("http1_close_while_writing_outcome") do
  select
  when outcome = stalled_outcome.receive
    outcome
  when timeout(2.seconds)
    "still blocked"
  end
end

server.close
http1_server.close
