# Compiled and run by spec/amber/http2/tls_protocol_shutdown_spec.cr. It
# serves `Amber::HTTP2::DualProtocolServer` on Amber's TLS 1.3 listener
# (Beryl) with a one-connection limit, connects a client that is still
# choosing its protocol, closes the server, and prints what it observed
# (decision 0068, #1942):
#
# - `no_hello`: TCP connected, no ClientHello sent (the server's first read
#   waits inside the handshake);
# - `http1_silent`: handshake done offering only `http/1.1`, no HTTP bytes;
# - `h2_silent`: handshake done choosing `h2`, no preface.
#
# - `http1_request`: one step past the choice, a GET over `http/1.1`
#   whose handler is running when `close` starts; it must finish.
#
# Each runs with deadlines off and on. Then `h2_silent` runs
# `REPEATED_CLOSES` times on fresh servers, to show that descriptors and
# heap stay bounded across repeated close.
#
# Only the files these need are required, so the build stays small. Each
# result is printed as `key=value`.
require "../../../src/amber/exceptions/configuration_error"
require "../../../src/amber/configuration/http2_config"
require "../../../src/amber/http2"
require "../../../src/amber/server/ssl"
require "../../../src/amber/tls"
require "../../support/fixture_cleanup"
require "http/client/response"

# The directory make_spec_chain.sh wrote the chain into.
chain_directory = ARGV[0]
ca_file = File.join(chain_directory, "ca.pem")
chain_file = File.join(chain_directory, "localhost_chain.pem")
key_file = File.join(chain_directory, "localhost_private_key.pem")

# Fresh servers in the repeated-close run. The first `WARM_UP_CLOSES` let
# the collector and the TLS caches reach their working size; the growth is
# measured over the rest.
REPEATED_CLOSES = 90_u8
WARM_UP_CLOSES  = 10_u8

private class CountingHandler
  include HTTP::Handler

  getter calls = Atomic(UInt32).new(0_u32)

  def call(context : HTTP::Server::Context)
    calls.add(1_u32)
    context.response.print "unexpected"
  end
end

# Holds its request until the fixture releases it, so `close` can start
# while a handed-off request runs.
private class GatedHandler
  include HTTP::Handler

  getter entered = Channel(Nil).new(1)
  getter release = Channel(Nil).new(1)

  def call(context : HTTP::Server::Context)
    entered.send(nil)
    release.receive
    context.response.print "finished"
  end
end

# The open descriptor numbers. Listing /dev/fd opens a descriptor of its
# own, closed by the time its entry is checked, so an entry that no longer
# stats is left out.
def list_of_open_descriptors : Array(String)
  Dir.children("/dev/fd").select { |number| descriptor_type(number) != "closed" }.sort
end

def open_descriptor_count : UInt32
  list_of_open_descriptors.size.to_u32
end

# Each descriptor in *list_of_numbers* with its file type, for a failure
# report.
def describe_descriptors(list_of_numbers : Array(String)) : String
  list_of_numbers.map { |number| "#{number}:#{descriptor_type(number)}" }.join(',')
end

# The file type behind descriptor *number*, or why it could not be read.
def descriptor_type(number : String) : String
  info = File.info?("/dev/fd/#{number}")
  info ? info.type.to_s : "closed"
rescue error : File::Error
  error.os_error == Errno::EBADF ? "closed" : "#{error.class}: #{error.message}"
end

# Waits up to 5 s for *condition*, then reports whether it holds.
def eventually(&condition : -> Bool) : Bool
  deadline = Time.instant + 5.seconds
  until condition.call
    return false if Time.instant > deadline
    sleep 5.milliseconds
  end
  true
end

# How the client side ended once the server closed: `eof`, `reset`, or the
# error class and message for anything else (a read timeout included).
def client_outcome(client : IO) : String
  byte = client.read_byte
  byte ? "byte" : "eof"
rescue IO::EOFError
  # Beryl reports a TCP end of stream that came with no close_notify as
  # `IO::EOFError`; for a server that closed its transport that is EOF.
  "eof"
rescue error : IO::Error
  error.message.to_s.includes?("Connection reset by peer") ? "reset" : "#{error.class}: #{error.message}"
rescue error : ::Beryl::TLS::Error
  "#{error.class}: #{error.message}"
end

def tls_client(tcp_socket : TCPSocket, ca_file : String, list_of_alpn_protocols : Array(String)) : ::Beryl::TLS::Socket::Client
  context = ::Beryl::TLS::Context::Client.new
  context.ca_certificates = ca_file
  context.alpn_protocols = list_of_alpn_protocols
  ::Beryl::TLS::Socket::Client.new(tcp_socket, context, sync_close: true, hostname: "localhost")
end

# Waits until the server's first post-handshake record (its session
# ticket) reaches *tcp_socket*, without consuming it. Beryl sends the
# ticket only after it has verified the client's Finished, so its arrival
# proves the server finished the handshake and now waits for HTTP bytes.
def server_handshake_finished?(tcp_socket : TCPSocket) : Bool
  !tcp_socket.peek.empty?
rescue IO::TimeoutError
  false
end

# Runs one case on a fresh server and returns its results, keyed by name.
def run_case(name : String, deadlines : Bool, ca_file : String, chain_file : String, key_file : String,
             descriptors_before : UInt32) : Hash(String, String)
  results = {} of String => String
  timeouts = deadlines ? Amber::Server::ConnectionTimeouts.new(request_head: 1.hour) : Amber::Server::ConnectionTimeouts.new
  limit = Amber::Server::ConnectionLimit.new(1_u32)
  handler = CountingHandler.new
  server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new,
    connection_limit: limit, timeouts: timeouts)
  pending = server.@pending_protocol_reads
  address = Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 0, key_file, chain_file, reuse_port: false)
  listen_done = Channel(Nil).new(1)
  spawn(name: "tls protocol shutdown listener") do
    server.listen
  ensure
    listen_done.send(nil)
  end

  tcp_socket = TCPSocket.new("127.0.0.1", address.port)
  # A client the server never closes fails with a read timeout.
  tcp_socket.read_timeout = 3.seconds
  client = case name
           when "no_hello"     then tcp_socket
           when "http1_silent" then tls_client(tcp_socket, ca_file, ["http/1.1"])
           when "h2_silent"    then tls_client(tcp_socket, ca_file, ["h2", "http/1.1"])
           else                     raise ArgumentError.new("Unknown case #{name}")
           end
  begin
    if client.is_a?(::Beryl::TLS::Socket::Client)
      results["alpn"] = client.alpn_protocol.to_s
      results["server_handshake_finished"] = server_handshake_finished?(tcp_socket).to_s
    end
    eventually { pending.size == 1_u32 && limit.open_connection_count == 1 }
    results["pending_before_close"] = pending.size.to_s
    results["slots_before_close"] = limit.open_connection_count.to_s
    server.close
    results["pending_after_close"] = eventually { pending.size == 0_u32 } ? "0" : pending.size.to_s
    results["slots_after_close"] = eventually { limit.open_connection_count == 0 } ? "0" : limit.open_connection_count.to_s
    results["client"] = client_outcome(client)
    # Read before the client hangs up, so only `close` can have released the
    # server's transport: what is open beyond the start is the client's own.
    eventually { open_descriptor_count <= descriptors_before + 1 }
    results["descriptors_open_beside_client"] = (open_descriptor_count.to_i64 - descriptors_before.to_i64).to_s
    results["handler_calls"] = handler.calls.get.to_s
    results["http2_connections"] = server.http2_connection_count.to_s
    select
    when listen_done.receive
      results["listen_returned"] = "true"
    when timeout(5.seconds)
      results["listen_returned"] = "false"
    end
  ensure
    FixtureCleanup.close(client)
    server.close unless server.closed?
  end
  results
end

# Runs the handed-off case on a fresh server and returns its results.
def run_handoff_case(deadlines : Bool, ca_file : String, chain_file : String, key_file : String) : Hash(String, String)
  results = {} of String => String
  timeouts = deadlines ? Amber::Server::ConnectionTimeouts.new(request_head: 1.hour) : Amber::Server::ConnectionTimeouts.new
  limit = Amber::Server::ConnectionLimit.new(1_u32)
  handler = GatedHandler.new
  server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new,
    connection_limit: limit, timeouts: timeouts)
  pending = server.@pending_protocol_reads
  address = Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 0, key_file, chain_file, reuse_port: false)
  listen_done = Channel(Nil).new(1)
  spawn(name: "tls handoff listener") do
    server.listen
  ensure
    listen_done.send(nil)
  end

  tcp_socket = TCPSocket.new("127.0.0.1", address.port)
  tcp_socket.read_timeout = 3.seconds
  client = tls_client(tcp_socket, ca_file, ["http/1.1"])
  begin
    results["alpn"] = client.alpn_protocol.to_s
    client << "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
    client.flush
    select
    when handler.entered.receive
      results["handler_entered"] = "true"
    when timeout(5.seconds)
      results["handler_entered"] = "false"
    end
    results["pending_before_close"] = pending.size.to_s
    server.close
    handler.release.send(nil)
    begin
      response = HTTP::Client::Response.from_io(client)
      results["status"] = response.status_code.to_s
      results["body"] = response.body
    rescue error : IO::Error | ::Beryl::TLS::Error
      # A close that cut the handed-off connection: reported, not raised,
      # so the other cases still print.
      results["status"] = "#{error.class}: #{error.message}"
    end
    results["slots_after_close"] = eventually { limit.open_connection_count == 0 } ? "0" : limit.open_connection_count.to_s
    select
    when listen_done.receive
      results["listen_returned"] = "true"
    when timeout(5.seconds)
      results["listen_returned"] = "false"
    end
  ensure
    FixtureCleanup.close(client)
    server.close unless server.closed?
  end
  results
end

{false, true}.each do |deadlines|
  {"no_hello", "http1_silent", "h2_silent"}.each do |name|
    descriptors_before = open_descriptor_count
    results = run_case(name, deadlines, ca_file, chain_file, key_file, descriptors_before)
    # A descriptor the event loop releases a moment after close is not a leak.
    eventually { open_descriptor_count <= descriptors_before }
    results["descriptors_left"] = (open_descriptor_count.to_i64 - descriptors_before.to_i64).to_s
    results.each { |key, value| STDOUT.puts "#{name}_deadlines_#{deadlines}_#{key}=#{value}" }
  end
  descriptors_before = open_descriptor_count
  results = run_handoff_case(deadlines, ca_file, chain_file, key_file)
  eventually { open_descriptor_count <= descriptors_before }
  results["descriptors_left"] = (open_descriptor_count.to_i64 - descriptors_before.to_i64).to_s
  results.each { |key, value| STDOUT.puts "http1_request_deadlines_#{deadlines}_#{key}=#{value}" }
end

# The bytes the collector still holds as live after a full collection.
def live_heap_bytes : UInt64
  GC.collect
  stats = GC.stats
  stats.heap_size - stats.free_bytes
end

descriptors_at_warm_up = 0_u32
list_of_descriptors_at_warm_up = [] of String
live_at_warm_up = 0_u64
list_of_repeat_failures = [] of String
REPEATED_CLOSES.times do |index|
  results = run_case("h2_silent", false, ca_file, chain_file, key_file, open_descriptor_count)
  unless results["pending_after_close"] == "0" && results["slots_after_close"] == "0" && results["listen_returned"] == "true"
    # One failed close is the finding; the rest would only repeat its waits.
    list_of_repeat_failures << "#{index}: #{results}"
    break
  end
  if index + 1 == WARM_UP_CLOSES
    descriptors_at_warm_up = open_descriptor_count
    list_of_descriptors_at_warm_up = list_of_open_descriptors
    live_at_warm_up = live_heap_bytes
  end
end
STDOUT.puts "repeat_closes=#{REPEATED_CLOSES}"
STDOUT.puts "repeat_failures=#{list_of_repeat_failures.join(" | ")}"
eventually { open_descriptor_count <= descriptors_at_warm_up }
STDOUT.puts "repeat_descriptor_growth=#{open_descriptor_count.to_i64 - descriptors_at_warm_up.to_i64}"
STDOUT.puts "repeat_new_descriptors=#{describe_descriptors(list_of_open_descriptors - list_of_descriptors_at_warm_up)}"
# Signed: the collector may hold less at the end than after the warm-up.
STDOUT.puts "repeat_live_heap_growth_bytes=#{live_heap_bytes.to_i64 - live_at_warm_up.to_i64}"
STDOUT.puts "done=true"
