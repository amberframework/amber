# Card AC10 local check: opens COUNT keep-alive connections to a benchmark server (plain or
# TLS 1.3 with Beryl's client, X25519 only, as AC1's clients negotiated), sends one GET on
# each, reads the response, and holds them until it reads a line on stdin.
#
#   ac10_local_holder HOST PORT COUNT tls|plain
require "socket"
require "beryl"

host, port, count, transport = ARGV[0], ARGV[1].to_i, ARGV[2].to_i, ARGV[3]
context = Beryl::TLS::Context::Client.insecure
context.list_of_groups = [Beryl::TLS::NamedGroup::X25519]
context.list_of_key_share_groups = [Beryl::TLS::NamedGroup::X25519]
list_of_connections = [] of IO
request = "GET /bench/filler/0/1 HTTP/1.1\r\nHost: #{host}\r\n\r\n"
count.times do
  tcp = TCPSocket.new(host, port)
  io = transport == "tls" ? Beryl::TLS::Socket::Client.new(tcp, context, sync_close: true, hostname: host).as(IO) : tcp.as(IO)
  io << request
  io.flush
  while line = io.gets
    break if line.empty?
  end
  list_of_connections << io
end
# The response bodies of the filler route are small; their headers say how long.
STDOUT.puts "HELD #{list_of_connections.size}"
STDOUT.flush
STDIN.gets
list_of_connections.each(&.close)
