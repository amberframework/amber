# Round 28 full-handshake client for HTTP/2 over TLS 1.3 (card AC3). Runs on the load generator.
# One process is one client, as one `openssl s_time -new` is for HTTP/1.1 (s_time offers no
# ALPN): until the time is up it opens a new connection, completes a full TLS 1.3 handshake with
# ALPN h2 (no session is resumed), sends the HTTP/2 preface, exchanges SETTINGS, reads one GET on
# stream 1 to its end and closes. The harness runs 16 at once.
#
#   run_full_handshakes --host=10.x --port=41019 --path=/bench/filler/0/1 --seconds=10 [--groups=LIST]
#
# Prints one line: `CONNECTIONS <n> SECONDS <wall> FAILURES <n>`, and the first failures on stderr.
require "option_parser"
require "./tls_h2_client"

module Round28
  # Opens, uses and closes one HTTP/2 connection after another for a fixed time.
  class RunFullHandshakes
    getter connection_count = 0
    getter failure_count = 0

    def initialize(@client : TLSH2Client, @seconds : Int32)
    end

    def perform : Nil
      started = Time.instant
      deadline = started + @seconds.seconds
      while Time.instant < deadline
        open_and_close
      end
      wall_seconds = (Time.instant - started).total_seconds
      STDOUT.puts "CONNECTIONS #{connection_count} SECONDS #{wall_seconds.round(3)} FAILURES #{failure_count}"
    end

    private def open_and_close : Nil
      connection = @client.open
      @connection_count += 1
      connection.close
    rescue error : IO::Error | Socket::Error | OpenSSL::Error | ClientConnectionError
      @failure_count += 1
      STDERR.puts "connection failed: #{error.message}" if @failure_count <= 20
    end
  end
end

host = "127.0.0.1"
port = 41019
path = "/bench/filler/0/1"
seconds = 10
groups = Round28::DEFAULT_CLIENT_GROUPS

OptionParser.parse do |parser|
  parser.on("--host=HOST", "Target address") { |value| host = value }
  parser.on("--port=PORT", "Target port") { |value| port = value.to_i }
  parser.on("--path=PATH", "Path of the one GET each connection sends") { |value| path = value }
  parser.on("--seconds=N", "How long to keep opening connections") { |value| seconds = value.to_i }
  parser.on("--groups=LIST", "OpenSSL groups list the client offers (default: #{groups})") { |value| groups = value }
end

client = Round28::TLSH2Client.new(host, port, path, uses_tls: true, uses_http2: true, groups: groups)
Round28::RunFullHandshakes.new(client, seconds).perform
