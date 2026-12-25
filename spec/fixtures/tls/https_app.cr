# Compiled and run by spec/amber/ssl/tls_opt_in_spec.cr, once as built and
# once with -Duse_openssl, which was removed and must change nothing.
#
# What `require "amber/tls"` adds: `Amber::TLS.compiled_in?` turns true,
# `Amber::SSL#generate_tls` builds the server context from the key and
# certificate files, `Amber::TLS::Backend.bind_listener` (what
# `Amber::Server#start` calls for `server.ssl`) serves HTTPS, and the SMTP
# mailer speaks TLS 1.3 with STARTTLS or implicit TLS, verifying the mail
# server's chain and name. Only the files these need are required, so the
# build stays small enough for CI machines that also hold the suite's own
# compiler in memory; the full app path is proved by the generated-app check
# in the release evidence.
#
# Each result is printed as `key=value`.
require "../../../src/amber/server/ssl"
require "../../../src/amber/tls"
require "../../../src/amber/server/http_server_with_connection_limits"
require "../../../src/amber/mailer"
require "../../../src/amber/configuration/mailer_config"
require "json"
require "http/client/response"
require "../../support/http_server_that_records_listener"
require "../../support/listen_backlog_reader"
require "./recording_mail_server"

private alias BerylTLS = ::Beryl::TLS

# The directory make_spec_chain.sh wrote the chain into.
chain_directory = ARGV[0]
ca_file = File.join(chain_directory, "ca.pem")
chain_file = File.join(chain_directory, "localhost_chain.pem")
key_file = File.join(chain_directory, "localhost_private_key.pem")

STDOUT.puts "compiled_in=#{Amber::TLS.compiled_in?}"
STDOUT.puts "context=#{Amber::SSL.new(key_file, chain_file).generate_tls.class}"

# The HTTPS listener, reached by a client that verifies the chain to the spec
# root and the name localhost.
server = HTTPServerThatRecordsListener.new(&.response.print("served over TLS"))
address = Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 0, key_file, chain_file, false, listen_backlog: 77)
spawn(name: "tls probe server") { server.listen }
tls_listener = server.listener
raise "Expected the bound TLS listener" unless tls_listener.is_a?(BerylTLS::Server)
tcp_listener = tls_listener.wrapped
raise "Expected TLS over TCP" unless tcp_listener.is_a?(TCPServer)
raise "TLS listener port changed" unless tcp_listener.local_address.port == address.port
STDOUT.puts "listen_backlog=#{ListenBacklogReader.backlog_of(tcp_listener) || "unreported"}"

# The server context's TLS settings: the defaults, and `server.ssl` values.
default_context = Amber::TLS::Backend.server_context(key_file, chain_file)
STDOUT.puts "default_cipher_suites=#{default_context.list_of_cipher_suites.join(",")}"
STDOUT.puts "default_groups=#{default_context.list_of_groups.join(",")}"
STDOUT.puts "default_session_ticket_count=#{default_context.session_ticket_count}"
STDOUT.puts "default_alpn=#{default_context.list_of_alpn_protocols.join(",")}"
ssl_settings = Amber::Configuration::SSLConfig.new
ssl_settings.list_of_cipher_suites = ["TLS_CHACHA20_POLY1305_SHA256"]
ssl_settings.list_of_key_exchange_groups = ["secp256r1"]
ssl_settings.session_ticket_count = 0
configured_context = Amber::TLS::Backend.server_context(key_file, chain_file, ssl_settings: ssl_settings)
# The earlier positional call, ALPN third, still compiles and still sets ALPN.
positional_alpn_context = Amber::TLS::Backend.server_context(key_file, chain_file, ["http/1.1"])
STDOUT.puts "positional_alpn=#{positional_alpn_context.list_of_alpn_protocols.join(",")}"
STDOUT.puts "configured_cipher_suites=#{configured_context.list_of_cipher_suites.join(",")}"
STDOUT.puts "configured_groups=#{configured_context.list_of_groups.join(",")}"
STDOUT.puts "configured_session_ticket_count=#{configured_context.session_ticket_count}"

# A client offering only TLS 1.2 (a ClientHello with no supported_versions
# extension and one TLS 1.2 cipher suite) gets an alert, not a ServerHello.
tls_1_2_client_hello_body = Bytes[3, 3] + Bytes.new(32, 9) + Bytes[0, 0, 2, 0xC0, 0x2F, 1, 0, 0, 0]
tls_1_2_client_hello = Bytes[1, 0, 0, tls_1_2_client_hello_body.size.to_u8] + tls_1_2_client_hello_body
tls_1_2_client = TCPSocket.new("127.0.0.1", address.port)
tls_1_2_client.write(Bytes[22, 3, 1, 0, tls_1_2_client_hello.size.to_u8] + tls_1_2_client_hello)
tls_1_2_client.flush
tls_1_2_client.read_timeout = 5.seconds
first_reply_byte = tls_1_2_client.read_byte
STDOUT.puts "tls_1_2_client=#{first_reply_byte == 21 ? "alert" : first_reply_byte.inspect}"
tls_1_2_client.close

client_context = BerylTLS::Context::Client.new
client_context.ca_certificates = ca_file
client_context.alpn_protocols = ["http/1.1"]

# A client whose handshake fails first: the listener keeps serving.
plain_client = TCPSocket.new("127.0.0.1", address.port)
plain_client << "GET / HTTP/1.1\r\n\r\n"
plain_client.flush
plain_client.close

tls_socket = BerylTLS::Socket::Client.new(TCPSocket.new("127.0.0.1", address.port), client_context, sync_close: true, hostname: "localhost")
STDOUT.puts "tls_version=#{tls_socket.tls_version}"
STDOUT.puts "alpn=#{tls_socket.alpn_protocol}"
STDOUT.puts "cipher_suite=#{tls_socket.cipher_suite}"
STDOUT.puts "group=#{tls_socket.group}"
tls_socket << "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
tls_socket.flush
response = HTTP::Client::Response.from_io(tls_socket)
tls_socket.close
STDOUT.puts "status=#{response.status_code}"
STDOUT.puts "body=#{response.body}"

# A server limited to one connection: a client whose handshake fails gives its
# slot back, so the next client is served.
class AnswerAfterFailedHandshake
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.print "served after a failed handshake"
  end
end

limited_server = Amber::Server::HTTPServerWithConnectionLimits.new(AnswerAfterFailedHandshake.new,
  Amber::Configuration::HTTP2Config.new, Amber::Server::ConnectionLimit.new(1))
limited_address = Amber::TLS::Backend.bind_listener(limited_server, "127.0.0.1", 0, key_file, chain_file, false)
spawn(name: "tls limited server") { limited_server.listen }
failed_client = TCPSocket.new("127.0.0.1", limited_address.port)
failed_client << "GET / HTTP/1.1\r\n\r\n"
failed_client.flush
failed_client.read_timeout = 5.seconds
begin
  failed_client.gets_to_end
rescue IO::Error
end
failed_client.close
next_socket = BerylTLS::Socket::Client.new(TCPSocket.new("127.0.0.1", limited_address.port), client_context, sync_close: true, hostname: "localhost")
next_socket.read_timeout = 5.seconds
next_socket << "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
next_socket.flush
begin
  next_response = HTTP::Client::Response.from_io(next_socket)
  STDOUT.puts "after_failed_handshake=#{next_response.body}"
rescue error : IO::Error
  STDOUT.puts "after_failed_handshake=#{error.class}"
end
next_socket.close
limited_server.close

# A client that finishes its handshake and then sends its one request record
# a byte every 250 ms: the head deadline (1 s) is wall-clock, so the reaper
# closes the TCP socket under the TLS layer at about 1 s, however the record
# layer reads, and the only slot comes back.
class AnswerSlowHead
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.print "served after a slow head"
  end
end

# Writes through to *io*; once `slow?` is set, a byte at a time with a pause.
class TrickleIO < IO
  property? slow = false

  def initialize(@io : IO, @interval : Time::Span)
  end

  def read(slice : Bytes) : Int32
    @io.read(slice)
  end

  def write(slice : Bytes) : Nil
    unless slow?
      @io.write(slice)
      return
    end
    slice.each do |byte|
      @io.write_byte(byte)
      @io.flush
      sleep @interval
    end
  end

  def flush : Nil
    @io.flush
  end

  def close : Nil
    @io.close
  end

  def closed? : Bool
    @io.closed?
  end
end

deadline_server = Amber::Server::HTTPServerWithConnectionLimits.new(AnswerSlowHead.new,
  Amber::Configuration::HTTP2Config.new, Amber::Server::ConnectionLimit.new(1),
  Amber::Server::ConnectionTimeouts.new(keep_alive: 3.seconds, request_head: 1.second))
deadline_address = Amber::TLS::Backend.bind_listener(deadline_server, "127.0.0.1", 0, key_file, chain_file, false)
spawn(name: "tls deadline server") { deadline_server.listen }
trickle = TrickleIO.new(TCPSocket.new("127.0.0.1", deadline_address.port), 250.milliseconds)
slow_client = BerylTLS::Socket::Client.new(trickle, client_context, sync_close: true, hostname: "localhost")
slow_client.tls_version # finishes the handshake at full speed
trickle.slow = true
slow_started_at = Time.instant
slow_outcome = begin
  slow_client << "GET / HTTP/1.1\r\nHost: localhost\r\nX-Pad: #{"a" * 40}\r\n\r\n"
  slow_client.flush
  trickle.slow = false
  slow_client.gets ? "answered" : "closed"
rescue IO::Error
  "closed"
end
STDOUT.puts "tls_slow_head=#{slow_outcome}"
STDOUT.puts "tls_slow_head_seconds=#{(Time.instant - slow_started_at).total_seconds.round(1)}"
begin
  slow_client.close
rescue IO::Error
end
after_slow_socket = BerylTLS::Socket::Client.new(TCPSocket.new("127.0.0.1", deadline_address.port), client_context, sync_close: true, hostname: "localhost")
after_slow_socket.read_timeout = 5.seconds
after_slow_socket << "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
after_slow_socket.flush
begin
  STDOUT.puts "after_tls_slow_head=#{HTTP::Client::Response.from_io(after_slow_socket).body}"
rescue error : IO::Error
  STDOUT.puts "after_tls_slow_head=#{error.class}"
end
after_slow_socket.close
deadline_server.close

# A client that sends 9 of its 20 body bytes and stalls past the body
# deadline (1 s): what the app's handler sees when the deadline ends the
# read. It must raise, never take the 9 bytes for the whole body.
class RecordingTruncatedBody
  include HTTP::Handler

  getter list_of_outcomes = Channel(String).new(1)

  def call(context : HTTP::Server::Context) : Nil
    body = context.request.body
    text = body ? body.gets_to_end : ""
    @list_of_outcomes.send "read #{text.bytesize} bytes"
    context.response.print "ok"
  rescue error
    @list_of_outcomes.send "raised #{error.class}"
    raise error
  end
end

body_handler = RecordingTruncatedBody.new
body_server = Amber::Server::HTTPServerWithConnectionLimits.new(body_handler,
  Amber::Configuration::HTTP2Config.new, Amber::Server::ConnectionLimit.new(1),
  Amber::Server::ConnectionTimeouts.new(keep_alive: 3.seconds, request_head: 3.seconds, request_body: 1.second, write: 3.seconds))
body_address = Amber::TLS::Backend.bind_listener(body_server, "127.0.0.1", 0, key_file, chain_file, false)
spawn(name: "tls body deadline server") { body_server.listen }
stalled_client = BerylTLS::Socket::Client.new(TCPSocket.new("127.0.0.1", body_address.port), client_context, sync_close: true, hostname: "localhost")
stalled_client << "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 20\r\n\r\namount=10"
stalled_client.flush
truncated_body_outcome = select
when outcome = body_handler.list_of_outcomes.receive
  outcome
when timeout(5.seconds)
  "nothing within 5 s"
end
STDOUT.puts "tls_truncated_body=#{truncated_body_outcome}"
begin
  stalled_client.close
rescue IO::Error
end
body_server.close

# A mail server on Beryl's TLS 1.3 server with the spec chain. With
# *is_implicit* TLS starts at once; otherwise after STARTTLS. Returns its
# port and a channel that receives the message data.
def start_mail_server(chain_file : String, key_file : String, is_implicit : Bool, offer : String = "", expected_user : String = "u", expected_password : String = "agentc-placeholder:local-dev-only") : {Int32, Channel(String)}
  tcp_server = TCPServer.new("127.0.0.1", 0)
  context = BerylTLS::Context::Server.new
  context.certificate_chain = chain_file
  context.private_key = key_file
  received = Channel(String).new(1)
  spawn(name: "spec mail server") do
    if connection = tcp_server.accept?
      io = is_implicit ? BerylTLS::Socket::Server.new(connection, context, sync_close: true) : connection
      io << "220 spec ESMTP\r\n"
      io.flush
      message_data = String::Builder.new
      while line = io.gets
        command = line.upcase
        if command.starts_with?("EHLO")
          if io.is_a?(TCPSocket)
            io << "250-spec\r\n250-AUTH LOGIN\r\n250 STARTTLS\r\n"
          elsif offer.empty?
            io << "250 spec\r\n"
          else
            io << "250-spec\r\n250 " << offer << "\r\n"
          end
        elsif command == "AUTH LOGIN"
          io << "334 VXNlcm5hbWU6\r\n"
          io.flush
          user = io.gets
          io << "334 UGFzc3dvcmQ6\r\n"
          io.flush
          password = io.gets
          if user == Base64.strict_encode(expected_user) && password == Base64.strict_encode(expected_password)
            message_data << "LOGIN verified\n"
            io << "235 accepted\r\n"
          else
            io << "535 mismatch\r\n"
          end
        elsif command == "AUTH PLAIN"
          io << "334 \r\n"
          io.flush
          if io.gets == Base64.strict_encode("\0#{expected_user}\0#{expected_password}")
            message_data << "PLAIN verified\n"
            io << "235 accepted\r\n"
          else
            io << "535 mismatch\r\n"
          end
        elsif command.starts_with?("STARTTLS")
          io << "220 ready\r\n"
          io.flush
          io = BerylTLS::Socket::Server.new(connection, context, sync_close: true)
          next
        elsif command.starts_with?("DATA")
          io << "354 go on\r\n"
          io.flush
          while body_line = io.gets
            break if body_line == "."
            message_data << body_line << "\n"
          end
          io << "250 queued\r\n"
        elsif command.starts_with?("QUIT")
          io << "221 bye\r\n"
          io.flush
          break
        else
          io << "250 ok\r\n"
        end
        io.flush
      end
      io.close
      received.send(message_data.to_s)
    end
  rescue error
    STDOUT.puts "mail_server_error=#{error.message}"
    received.send("")
  ensure
    tcp_server.close
  end
  {tcp_server.local_address.port, received}
end

# A mail server that offers STARTTLS but answers the ClientHello as a TLS 1.2
# server would: with *reply*, a TLS 1.2 ServerHello or a handshake_failure
# alert.
def start_tls_1_2_mail_server(reply : Bytes) : Int32
  tcp_server = TCPServer.new("127.0.0.1", 0)
  spawn(name: "spec TLS 1.2 mail server") do
    if connection = tcp_server.accept?
      connection << "220 spec ESMTP\r\n"
      connection.flush
      connection.gets
      connection << "250-spec\r\n250 STARTTLS\r\n"
      connection.flush
      connection.gets
      connection << "220 ready\r\n"
      connection.flush
      header = Bytes.new(5)
      connection.read_fully(header)
      connection.skip((header[3].to_i << 8) | header[4].to_i)
      connection.write(reply)
      connection.flush
      connection.gets
      connection.close
    end
  rescue IO::Error
  ensure
    tcp_server.close
  end
  tcp_server.local_address.port
end

email = Amber::Mailer::Email.new(to: ["recipient@example.com"], from: "sender@example.com", subject: "TLS 1.3 spec", text_body: "sent over TLS 1.3")

{false, true}.each do |is_implicit|
  label = is_implicit ? "implicit_tls" : "starttls"
  port, received = start_mail_server(chain_file, key_file, is_implicit)
  adapter = Amber::Mailer::SMTPAdapter.new(host: "localhost", port: port, use_tls: !is_implicit,
    use_implicit_tls: is_implicit, ca_certificates_file: ca_file)
  result = adapter.deliver(email)
  STDOUT.puts "#{label}=#{result.is_successful ? "delivered" : result.error}"
  STDOUT.puts "#{label}_body_seen=#{received.receive.includes?("sent over TLS 1.3")}"
end

# The result contains only the mechanism and whether the fixture matched
# both values. Each server has a separate connection and EHLO response.
{
  {"login", "AUTH LOGIN", "testuser", "testpass", false},
  {"minimum", "AUTH LOGIN", "u", "p", true},
  {"maximum", "AUTH LOGIN", "u", "p" * 9213, false},
  {"plain", "auth pLaIn LOGIN", "u", "p", false},
  {"plain_maximum", "AUTH PLAIN", "u", "p" * 9210, false},
  {"plain_over", "AUTH PLAIN", "u", "p" * 9211, false},
  {"plain_over_login", "AUTH PLAIN LOGIN", "u", "p" * 9211, false},
  {"stale", "SIZE 1000", "u", "p", false},
  {"partial", "AUTH XLOGIN", "u", "p", true},
}.each do |label, offer, username, password, implicit|
  port, received = start_mail_server(chain_file, key_file, implicit, offer, username, password)
  adapter = Amber::Mailer::SMTPAdapter.new(host: "localhost", port: port, use_tls: !implicit,
    use_implicit_tls: implicit, ca_certificates_file: ca_file, username: username, password: password)
  result = adapter.deliver(email)
  data = received.receive
  STDOUT.puts "auth_#{label}=#{result.is_successful ? data.lines.first? : result.error}"
  STDOUT.puts "auth_#{label}_body=#{data.includes?("sent over TLS 1.3")}"
end

# The certificate names localhost and 127.0.0.1 and chains to the spec root,
# which the Mozilla roots do not hold: without ca_certificates_file it is refused.
port, _ = start_mail_server(chain_file, key_file, false)
adapter = Amber::Mailer::SMTPAdapter.new(host: "127.0.0.1", port: port, use_tls: true)
result = adapter.deliver(email)
STDOUT.puts "untrusted_root=#{result.is_successful ? "delivered" : result.error}"

# random: 32 bytes; session id: empty; TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256; no compression; no extensions.
server_hello_body = Bytes[3, 3] + Bytes.new(32, 7) + Bytes[0, 0xC0, 0x2F, 0, 0, 0]
server_hello = Bytes[2, 0, 0, server_hello_body.size.to_u8] + server_hello_body
tls_1_2_server_hello = Bytes[22, 3, 3, 0, server_hello.size.to_u8] + server_hello
handshake_failure_alert = Bytes[21, 3, 3, 0, 2, 2, 40]
{"tls_1_2_server_hello" => tls_1_2_server_hello, "tls_1_2_alert" => handshake_failure_alert}.each do |label, reply|
  adapter = Amber::Mailer::SMTPAdapter.new(host: "localhost", port: start_tls_1_2_mail_server(reply), use_tls: true, ca_certificates_file: ca_file)
  result = adapter.deliver(email)
  STDOUT.puts "#{label}=#{result.is_successful ? "delivered" : result.error}"
end

# The conversations below are written down line by line. Each prints
# `NAME=` with the delivery's result and `NAME_lines=` with the lines as JSON.
recorded_email = Amber::Mailer::Email.new(to: ["recipient@example.com"], from: "sender@example.com", subject: "Recorded", text_body: RecordingMailServer::BODY)

report_result = ->(name : String, result : Amber::Mailer::DeliveryResult) do
  STDOUT.puts "#{name}=#{result.is_successful ? "delivered" : result.error}"
end

# STARTTLS that ends in five ways short of a verified session, each followed
# by a delivery to the same server with valid settings.
{
  {"starttls_refused", "localhost", ca_file, "454 TLS not available\r\n"},
  {"starttls_wrong_success", "localhost", ca_file, "250 ready\r\n"},
  {"starttls_closed", "localhost", ca_file, nil},
  {"starttls_untrusted_root", "localhost", nil, "220 ready\r\n"},
  {"starttls_mismatched_host", "0.0.0.0", ca_file, "220 ready\r\n"},
}.each do |name, host, trusted_file, starttls_reply|
  mail_server = RecordingMailServer.new(chain_file, key_file, [
    RecordingMailServer::Script.new(starttls_reply: starttls_reply),
    RecordingMailServer::Script.new,
  ])
  {
    {name, host, trusted_file},
    {"#{name}_then_valid", "localhost", ca_file},
  }.each do |step, step_host, step_trusted_file|
    adapter = Amber::Mailer::SMTPAdapter.new(host: step_host, port: mail_server.port, use_tls: true,
      ca_certificates_file: step_trusted_file, read_timeout: 5.seconds)
    report_result.call(step, adapter.deliver(recorded_email))
    STDOUT.puts "#{step}_lines=#{mail_server.next_transcript.to_json}"
  end
end

# Authentication responses, all on one server: the byte counts of the
# username and the password. The two values that are too long by themselves
# come before the last conversation: had one of them connected, it would hold
# that conversation in its place.
auth_cases = [
  {"recorded_login_minimum", "LOGIN", 1_u16, 1_u16},
  {"recorded_login_long_password", "LOGIN", 1_u16, 9213_u16},
  {"recorded_login_long_username", "LOGIN", 9213_u16, 1_u16},
  {"recorded_plain_minimum", "PLAIN", 1_u16, 1_u16},
  {"recorded_plain_maximum", "PLAIN", 1_u16, 9210_u16},
  {"recorded_plain_over", "PLAIN", 1_u16, 9211_u16},
  {"recorded_plain_over_with_login", "PLAIN LOGIN", 1_u16, 9211_u16},
  {"recorded_after_refusals", "PLAIN LOGIN", 1_u16, 1_u16},
]
list_of_auth_scripts = auth_cases.map do |auth_case|
  RecordingMailServer::Script.new(is_implicit_tls: true, list_of_extensions: ["AUTH #{auth_case[1]}"])
end
auth_server = RecordingMailServer.new(chain_file, key_file, list_of_auth_scripts)
deliver_with_sizes = ->(username_bytes : UInt16, password_bytes : UInt16) do
  Amber::Mailer::SMTPAdapter.new(host: "localhost", port: auth_server.port, use_implicit_tls: true,
    ca_certificates_file: ca_file, username: "u" * username_bytes, password: "p" * password_bytes,
    read_timeout: 5.seconds).deliver(recorded_email)
end
auth_cases.each do |name, _, username_bytes, password_bytes|
  if name == "recorded_after_refusals"
    report_result.call("recorded_username_over", deliver_with_sizes.call(9214_u16, 1_u16))
    report_result.call("recorded_password_over", deliver_with_sizes.call(1_u16, 9214_u16))
  end
  report_result.call(name, deliver_with_sizes.call(username_bytes, password_bytes))
  STDOUT.puts "#{name}_lines=#{auth_server.next_transcript.to_json}"
end

# The mailer settings with `use_implicit_tls` left out, false and true, each
# built into an adapter for the same configured port.
settings_server = RecordingMailServer.new(chain_file, key_file, [
  RecordingMailServer::Script.new,
  RecordingMailServer::Script.new,
  RecordingMailServer::Script.new(is_implicit_tls: true),
])
{
  "implicit_tls_omitted" => "",
  "implicit_tls_false"   => "  use_implicit_tls: false\n",
  "implicit_tls_true"    => "  use_implicit_tls: true\n",
}.each do |name, setting|
  mailer_settings = Amber::Configuration::MailerConfig.from_yaml(
    "adapter: smtp\nsmtp:\n  host: localhost\n  port: #{settings_server.port}\n  ca_certificates_file: #{ca_file.to_json}\n  read_timeout: 5\n#{setting}")
  configured_adapter = Amber::Mailer::Configuration.from_settings(mailer_settings).build_adapter
  report_result.call(name, configured_adapter.deliver(recorded_email))
  STDOUT.puts "#{name}_lines=#{settings_server.next_transcript.to_json}"
end
