# Compiled and run by spec/amber/http2/tls_http2_spec.cr. It serves a
# handler with `Amber::HTTP2::DualProtocolServer` on Amber's TLS 1.3
# listener (Beryl), offering `h2` and `http/1.1` in ALPN, then tests ALPN
# selection with several clients: one that offers `h2, http/1.1` and sends a
# GET and a POST as HTTP/2 frames, one that offers `http/1.1, h2` (the
# reversed order), one that offers only `h3` and must receive alert 120,
# then, after that refusal, one that offers only http/1.1 and one that
# offers no ALPN.
# Another picks h2, asks for a large body and stops reading; the time the
# server takes to close that connection is printed. One reads a 1 MiB
# body slowly during a drain while it keeps sending PINGs; what it received
# is printed.
# Last, it binds three HTTP/1.1-only TLS listeners: a plain `HTTP::Server`,
# a `DualProtocolServer` with HTTP/2 disabled, and one whose ALPN list is
# restricted to http/1.1. On each it prints the bytes binding allocated, the
# alert an h2-only offer receives, and the ALPN result and response for a
# request with no ALPN and for a mixed `h2, http/1.1` offer.
#
# Only the files these need are required, so the build stays small. Each
# result is printed as `key=value`.
require "../../../src/amber/exceptions/configuration_error"
require "../../../src/amber/configuration/http2_config"
require "../../../src/amber/http2"
require "../../../src/amber/server/ssl"
require "../../../src/amber/tls"
require "../../support/http2_test_client"
require "../../support/fixture_cleanup"
require "http/client/response"

private alias BerylTLS = ::Beryl::TLS

# Every buffer given back to the pool is filled with a marker byte, so a
# connection that gave back a read buffer its request bodies still view
# (see /echo_late) serves the marker instead of the body.
Amber::HTTP2::BufferPool::INSTANCE.poisons_returned_buffers = true

# The directory make_spec_chain.sh wrote the chain into.
chain_directory = ARGV[0]
ca_file = File.join(chain_directory, "ca.pem")
chain_file = File.join(chain_directory, "localhost_chain.pem")
key_file = File.join(chain_directory, "localhost_private_key.pem")

private class TLSSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    request = context.request
    # /echo_late reads its body only after the client sent all of it in
    # separate TLS records: the connection must keep each DATA payload
    # past the later socket reads, whose buffers come from BufferPool.
    sleep 150.milliseconds if request.path == "/echo_late"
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

# Keeps the HTTP/2 server's log lines while the slow-drain client runs, so
# the fixture can print what the server saw.
private class DrainLogBackend < Log::Backend
  @lock = Mutex.new
  @list_of_lines = [] of String

  # Each line is stamped with the milliseconds since this instant.
  property started_at = Time.instant

  def initialize
    super(:direct)
  end

  def write(entry : Log::Entry) : Nil
    elapsed = (Time.instant - started_at).total_milliseconds.to_i
    @lock.synchronize { @list_of_lines << "#{elapsed} ms #{entry.source}: #{entry.message}" }
  end

  def list_of_lines : Array(String)
    @lock.synchronize { @list_of_lines.dup }
  end
end

# Answers every request with 1 MiB, for the slow-drain client.
private class MebibyteSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    chunk = Bytes.new(16_384, 'a'.ord.to_u8)
    64.times { context.response.write(chunk) }
  end
end

server = Amber::HTTP2::DualProtocolServer.new(TLSSpecHandler.new, Amber::Configuration::HTTP2Config.new)
address = Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 0, key_file, chain_file, false)
spawn(name: "tls http2 fixture server") { server.listen }

def tls_client(port : Int32, ca_file : String, list_of_alpn_protocols : Array(String), recv_buffer_size : Int32? = nil) : ::Beryl::TLS::Socket::Client
  context = ::Beryl::TLS::Context::Client.new
  context.ca_certificates = ca_file
  context.alpn_protocols = list_of_alpn_protocols unless list_of_alpn_protocols.empty?
  tcp_socket = TCPSocket.new("127.0.0.1", port)
  tcp_socket.recv_buffer_size = recv_buffer_size if recv_buffer_size
  ::Beryl::TLS::Socket::Client.new(tcp_socket, context, sync_close: true, hostname: "localhost")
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
late_stream_id = client.send_request("POST", "/echo_late", scheme: "https", sends_body_later: true)
list_of_late_parts = ["first ", "second ", "third"]
list_of_late_parts.each_with_index do |part, index|
  sleep 30.milliseconds
  client.write_frame(::Mica::HTTP2::DataFrame.new(late_stream_id.to_u32, part.to_slice, end_stream: index == list_of_late_parts.size - 1))
end
STDOUT.puts "h2_late_body=#{client.response(late_stream_id).body_text}"
client.close

# The allocation of one ALPN handshake (decision 0067): `GC.stats.total_bytes`
# around connecting, the handshake on both sides (client and server run in
# this process), closing, and a 20 ms pause in which the server fiber
# finishes with the connection. Nothing else is connected to `server` while
# it runs: the HTTP/2 client above has closed and the server has dropped
# its connection. The collector's count covers the whole process and noise
# only adds bytes, so each handshake is sampled `HANDSHAKE_SAMPLES` times
# and the smallest sample is reported, with every sample for a failure
# report.
HANDSHAKE_SAMPLES = 5_u8

def handshake_bytes(&) : UInt64
  before = GC.stats.total_bytes
  yield
  sleep 20.milliseconds
  GC.stats.total_bytes - before
end

handshake_deadline = Time.instant + 5.seconds
until server.http2_connection_count == 0 || Time.instant > handshake_deadline
  sleep 5.milliseconds
end
# Printed so a sample taken with the earlier connection still open fails the
# allocation example instead of passing as an isolated reading.
STDOUT.puts "handshake_connections_at_start=#{server.http2_connection_count}"

# RFC 7301 §3.2. Only opposite preference orders distinguish which
# endpoint chooses. The first client above exercises the agreed order.
list_of_reversed_alpn = [] of String
list_of_reversed_bytes = Array(UInt64).new(HANDSHAKE_SAMPLES) do
  handshake_bytes do
    reversed_socket = tls_client(address.port, ca_file, ["http/1.1", "h2"])
    list_of_reversed_alpn << (reversed_socket.alpn_protocol || "none")
    reversed_socket.close
  end
end
STDOUT.puts "reversed_alpn=#{list_of_reversed_alpn.uniq.join(',')}"
STDOUT.puts "reversed_handshake_bytes=#{list_of_reversed_bytes.min}"
STDOUT.puts "reversed_handshake_samples=#{list_of_reversed_bytes.join(',')}"

# Read the alert received by the client. An unrelated handshake failure
# must fail the fixture, as must a successful handshake followed by EOF.
list_of_unsupported_alerts = [] of String
list_of_unsupported_messages = [] of String
list_of_unsupported_bytes = Array(UInt64).new(HANDSHAKE_SAMPLES) do
  handshake_bytes do
    unsupported_socket = tls_client(address.port, ca_file, ["h3"])
    STDOUT.puts "unsupported_alpn=#{unsupported_socket.alpn_protocol}"
    unsupported_socket.close
  rescue h3_alert : BerylTLS::PeerAlert
    list_of_unsupported_alerts << h3_alert.alert_description.value.to_s
    list_of_unsupported_messages << h3_alert.message.to_s
  end
end
h3_was_refused = list_of_unsupported_alerts.size == HANDSHAKE_SAMPLES
STDOUT.puts "unsupported_alert=#{list_of_unsupported_alerts.uniq.join(',')}"
STDOUT.puts "unsupported_message=#{list_of_unsupported_messages.uniq.join(',')}"
STDOUT.puts "unsupported_handshake_bytes=#{list_of_unsupported_bytes.min}"
STDOUT.puts "unsupported_handshake_samples=#{list_of_unsupported_bytes.join(',')}"

# HTTP/1.1 on the same listener, chosen through ALPN, then with no ALPN.
# Both connect after the h3 refusal, so they show the listener still serves.
{"http1" => ["http/1.1"], "no_alpn" => [] of String}.each do |label, list_of_protocols|
  socket = tls_client(address.port, ca_file, list_of_protocols)
  STDOUT.puts "#{label}_after_h3_refusal=#{h3_was_refused}"
  STDOUT.puts "#{label}_alpn=#{socket.alpn_protocol || "none"}"
  socket << "GET /plain HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
  socket.flush
  response = HTTP::Client::Response.from_io(socket)
  socket.close
  STDOUT.puts "#{label}_version=#{response.version}"
  STDOUT.puts "#{label}_status=#{response.status_code}"
  STDOUT.puts "#{label}_body=#{response.body}"
end

# RFC 7301 §3.2. Exercise each HTTP/1.1-only listener after a rejected
# handshake, first without ALPN and then with a mixed offer.
disabled_config = Amber::Configuration::HTTP2Config.new
disabled_config.enabled = false
plain_server = HTTP::Server.new(TLSSpecHandler.new)
disabled_server = Amber::HTTP2::DualProtocolServer.new(TLSSpecHandler.new, disabled_config)
restricted_server = Amber::HTTP2::DualProtocolServer.new(TLSSpecHandler.new, Amber::Configuration::HTTP2Config.new)

{"plain" => plain_server, "disabled" => disabled_server, "restricted" => restricted_server}.each do |label, listener|
  before_binding = GC.stats.total_bytes
  endpoint = if listener.same?(restricted_server)
               Amber::TLS::Backend.bind_listener(listener, "127.0.0.1", 0, key_file, chain_file, false,
                 list_of_alpn_protocols: ["http/1.1"])
             else
               Amber::TLS::Backend.bind_listener(listener, "127.0.0.1", 0, key_file, chain_file, false)
             end
  binding_bytes = GC.stats.total_bytes - before_binding
  STDOUT.puts "#{label}_binding_bytes=#{binding_bytes}"
  spawn(name: "tls #{label} server") { listener.listen }
  begin
    h2_only = tls_client(endpoint.port, ca_file, ["h2"])
    STDOUT.puts "#{label}_unexpected_alpn=#{h2_only.alpn_protocol}"
    h2_only.close
  rescue error : BerylTLS::PeerAlert
    STDOUT.puts "#{label}_alert=#{error.alert_description.value}"
    STDOUT.puts "#{label}_message=#{error.message}"
  end

  {"omitted" => [] of String, "listener" => ["h2", "http/1.1"]}.each do |offer, protocols|
    socket = tls_client(endpoint.port, ca_file, protocols)
    STDOUT.puts "#{label}_#{offer}_alpn=#{socket.alpn_protocol || "none"}"
    socket << "GET /listener HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
    socket.flush
    response = HTTP::Client::Response.from_io(socket)
    STDOUT.puts "#{label}_#{offer}_response=#{response.version} #{response.status_code} #{response.body}"
    socket.close
  end
  listener.close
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
list_of_settings = [::Mica::HTTP2::Setting.new(::Mica::HTTP2::SettingId::InitialWindowSize, 2_147_483_647_u32)]
stalled_socket.write(::Mica::HTTP2::PREFACE)
stalled_socket.write(::Mica::HTTP2::SettingsFrame.new(list_of_settings).to_slice(max_frame_size: 16_384))
stalled_socket.write(::Mica::HTTP2::WindowUpdateFrame.new(0_u32, (2_147_483_647 - 65_535).to_u32).to_slice(max_frame_size: 16_384))
list_of_headers = [::Mica::HPACK::Header.new(":method", "GET"), ::Mica::HPACK::Header.new(":scheme", "https"),
                   ::Mica::HPACK::Header.new(":authority", "localhost"), ::Mica::HPACK::Header.new(":path", "/huge")]
block = ::Mica::HPACK::Encoder.new.encode(list_of_headers)
stalled_socket.write(::Mica::HTTP2::HeadersFrame.new(1_u32, block, end_stream: true, end_headers: true).to_slice(max_frame_size: 16_384))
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
FixtureCleanup.close(stalled_socket)

# A client that reads a 1 MiB body at about 320 KB/s while the server
# drains, sending a PING every 20 ms as browsers send WINDOW_UPDATEs: the
# server's close must not turn into a reset that discards the body's end.
# The client paces itself by bytes, 50 ms per 16 KiB read, and reads small
# records at once: the server answers each PING with its own small record,
# and a client paced per read would fall further behind those answers with
# every PING, so the close_notify behind them would arrive late.
drain_log = DrainLogBackend.new
Log.builder.bind("amber.http2.*", :debug, drain_log)
drain_server = Amber::HTTP2::DualProtocolServer.new(MebibyteSpecHandler.new, Amber::Configuration::HTTP2Config.new)
drain_address = Amber::TLS::Backend.bind_listener(drain_server, "127.0.0.1", 0, key_file, chain_file, false)
drain_listen_returned = Channel(Nil).new(1)
spawn(name: "tls http2 fixture drain server") do
  drain_server.listen
  drain_listen_returned.send(nil)
end
drain_socket = tls_client(drain_address.port, ca_file, ["h2"], recv_buffer_size: 16_384)
drain_write_lock = Mutex.new
drain_send = ->(bytes : Bytes) { drain_write_lock.synchronize { drain_socket.write(bytes); drain_socket.flush } }
list_of_drain_settings = [::Mica::HTTP2::Setting.new(::Mica::HTTP2::SettingId::InitialWindowSize, 16_777_216_u32)]
drain_send.call(::Mica::HTTP2::PREFACE)
drain_send.call(::Mica::HTTP2::SettingsFrame.new(list_of_drain_settings).to_slice(max_frame_size: 16_384))
drain_send.call(::Mica::HTTP2::WindowUpdateFrame.new(0_u32, 16_777_216_u32).to_slice(max_frame_size: 16_384))
list_of_drain_headers = [::Mica::HPACK::Header.new(":method", "GET"), ::Mica::HPACK::Header.new(":scheme", "https"),
                         ::Mica::HPACK::Header.new(":authority", "localhost"), ::Mica::HPACK::Header.new(":path", "/mebibyte")]
drain_block = ::Mica::HPACK::Encoder.new.encode(list_of_drain_headers)
drain_send.call(::Mica::HTTP2::HeadersFrame.new(1_u32, drain_block, end_stream: true, end_headers: true).to_slice(max_frame_size: 16_384))
drain_received_bytesize = 0
drain_has_ended = false
drain_read_error = "none"
drain_has_seen_end = false
drain_read_count = 0
drain_ping_ack_count = 0
drain_ping_count = 0
drain_unpaced_bytesize = 0
drain_close_started_at = Time.instant
drain_ended_after = "never"
drain_reader_done = Channel(Nil).new(1)
drain_pinger_stop = Channel(Nil).new(1)
spawn(name: "tls http2 fixture pinger") do
  loop do
    drain_send.call(::Mica::HTTP2::PingFrame.new(42_u64).to_slice(max_frame_size: 16_384))
    drain_ping_count += 1
    select
    when drain_pinger_stop.receive
      break
    when timeout(20.milliseconds)
    end
  end
rescue IO::Error | BerylTLS::Error
  # The server has closed; the reader reports what arrived.
end
spawn(name: "tls http2 fixture slow reader") do
  parser = ::Mica::HTTP2::FrameParser.new(limits: ::Mica::HTTP2::FrameLimits::CLIENT, expect_preface: false)
  buffer = Bytes.new(16_384)
  loop do
    count = drain_socket.read(buffer)
    if count == 0
      drain_has_seen_end = true
      drain_ended_after = "#{(Time.instant - drain_close_started_at).total_milliseconds.to_i} ms"
      break
    end
    drain_read_count += 1
    parser.feed(buffer[0, count]) do |frame|
      if frame.is_a?(::Mica::HTTP2::DataFrame) && frame.stream_id == 1
        drain_received_bytesize += frame.data.size
        drain_has_ended = true if frame.end_stream?
      elsif frame.is_a?(::Mica::HTTP2::PingFrame) && frame.ack?
        drain_ping_ack_count += 1
      elsif frame.is_a?(::Mica::HTTP2::PingFrame) && !frame.ack?
        begin
          drain_send.call(::Mica::HTTP2::PingFrame.new(frame.opaque_data, ack: true).to_slice(max_frame_size: 16_384))
        rescue IO::Error | BerylTLS::Error
          # The server has closed its side; reading goes on to the end.
        end
      end
    end
    drain_unpaced_bytesize += count
    while drain_unpaced_bytesize >= 16_384
      sleep 50.milliseconds
      drain_unpaced_bytesize -= 16_384
    end
  end
rescue error : IO::Error | BerylTLS::Error
  drain_read_error = "#{error.class}: #{error.message}"
ensure
  drain_reader_done.send(nil)
end
sleep 200.milliseconds
drain_close_started_at = Time.instant
drain_log.started_at = drain_close_started_at
drain_server.close
select
when drain_reader_done.receive
when timeout(30.seconds)
  drain_read_error = "the client did not see the connection end within 30 s"
end
FixtureCleanup.signal_stop(drain_pinger_stop)
FixtureCleanup.close(drain_socket)
STDOUT.puts "tls_drain_received=#{drain_received_bytesize}"
STDOUT.puts "tls_drain_ended=#{drain_has_ended}"
STDOUT.puts "tls_drain_read_error=#{drain_read_error}"
# What each side saw, for a failure report.
STDOUT.puts "tls_drain_client_seen_end=#{drain_has_seen_end}"
STDOUT.puts "tls_drain_client_ended_after_close=#{drain_ended_after}"
STDOUT.puts "tls_drain_client_reads=#{drain_read_count}"
STDOUT.puts "tls_drain_client_pings_sent=#{drain_ping_count}"
STDOUT.puts "tls_drain_client_ping_acks=#{drain_ping_ack_count}"
STDOUT.puts "tls_drain_server_connections=#{drain_server.http2_connection_count}"
Log.builder.unbind("amber.http2.*", :debug, drain_log)
drain_log.list_of_lines.each { |line| STDOUT.puts "tls_drain_server_log=#{line}" }

server.close
