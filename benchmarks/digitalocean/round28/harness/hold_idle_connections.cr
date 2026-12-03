# Round 28 idle-connection holder (card AC1, PLAN section 4 "memory per connection").
# Runs on the load generator. Opens keep-alive connections to the target, sends one GET on
# each so every connection has finished its handshake and served a request, then holds them
# open and idle. It pauses at each level so the harness can read the target's memory, and
# stops opening early on SIGUSR1 (the harness sends it when the 512 MB target runs short).
#
#   hold_idle_connections --host=10.x --port=41019 --path=/bench/filler/0/1 --levels=1000,10000,50000 \
#     --pause=30 --status=/tmp/idle.status [--tls]
#
# Status lines (one per event, appended): `OPENED <count> <unix_s>` each second while
# opening, `AT <level> <count> <unix_s>` when a level is reached, `STOPPED <count> <unix_s>`
# after SIGUSR1, `HELD <count> <unix_s>` when every level is done; it then holds until
# SIGTERM and writes `CLOSED <count> <unix_s>`.
require "http/client"
require "openssl"
require "option_parser"

module Round28
  class HoldIdleConnections
    getter list_of_clients = [] of HTTP::Client
    getter failure_count = 0
    @in_flight = 0
    @stop_requested = false
    @closing_requested = false

    def initialize(@host : String, @port : Int32, @path : String, @list_of_levels : Array(Int32),
                   @pause_seconds : Int32, @status_path : String, @uses_tls : Bool, @concurrency : Int32)
    end

    def perform : Nil
      Signal::USR1.trap { @stop_requested = true }
      Signal::TERM.trap { @closing_requested = true }
      @list_of_levels.each do |level|
        open_until(level)
        if @stop_requested
          write_status("STOPPED #{list_of_clients.size}")
          break
        end
        write_status("AT #{level} #{list_of_clients.size}")
        sleep @pause_seconds.seconds
      end
      write_status("HELD #{list_of_clients.size}")
      until @closing_requested
        sleep 1.second
      end
      list_of_clients.each(&.close)
      write_status("CLOSED #{list_of_clients.size}")
    end

    # Opens connections with `@concurrency` fibers until *level* are open or a stop arrives.
    private def open_until(level : Int32) : Nil
      done = Channel(Nil).new
      last_report = Time.instant
      @concurrency.times do
        spawn do
          until list_of_clients.size + @in_flight >= level || @stop_requested
            @in_flight += 1
            client = open_one
            @in_flight -= 1
            list_of_clients << client if client
            if Time.instant - last_report >= 1.second
              last_report = Time.instant
              write_status("OPENED #{list_of_clients.size}")
            end
          end
          done.send(nil)
        end
      end
      @concurrency.times { done.receive }
    end

    # One connection: TCP (and TLS 1.3), one GET answered 200, then left open by the client.
    private def open_one : HTTP::Client?
      client = HTTP::Client.new(@host, @port, tls: tls_context)
      client.connect_timeout = 10.seconds
      client.read_timeout = 30.seconds
      response = client.get(@path, headers: HTTP::Headers{"Connection" => "keep-alive"})
      if response.status_code == 200
        client
      else
        @failure_count += 1
        client.close
        nil
      end
    rescue error : IO::Error | Socket::Error | OpenSSL::Error
      @failure_count += 1
      STDERR.puts "connect failed: #{error.message}" if @failure_count <= 20
      nil
    end

    @tls_context : OpenSSL::SSL::Context::Client?

    private def tls_context : OpenSSL::SSL::Context::Client?
      return nil unless @uses_tls
      @tls_context ||= begin
        context = OpenSSL::SSL::Context::Client.insecure # self-signed benchmark certificate
        context.add_options(OpenSSL::SSL::Options::NO_TLS_V1_2)
        context
      end
    end

    private def write_status(line : String) : Nil
      File.open(@status_path, "a") do |file|
        file << line << ' ' << Time.utc.to_unix << " failures=" << failure_count << '\n'
      end
    end
  end
end

host = "127.0.0.1"
port = 41019
path = "/bench/filler/0/1"
list_of_levels = [1_000, 10_000, 50_000]
pause_seconds = 30
status_path = "idle.status"
uses_tls = false
concurrency = 64

OptionParser.parse do |parser|
  parser.on("--host=HOST", "Target address") { |value| host = value }
  parser.on("--port=PORT", "Target port") { |value| port = value.to_i }
  parser.on("--path=PATH", "Path of the one GET each connection sends") { |value| path = value }
  parser.on("--levels=LIST", "Comma-separated connection counts to pause at") { |value| list_of_levels = value.split(',').map(&.to_i) }
  parser.on("--pause=SECONDS", "Seconds to hold at each level") { |value| pause_seconds = value.to_i }
  parser.on("--status=PATH", "Status file the harness polls") { |value| status_path = value }
  parser.on("--concurrency=N", "Connections opened at once") { |value| concurrency = value.to_i }
  parser.on("--tls", "Connect over TLS 1.3") { uses_tls = true }
end

Round28::HoldIdleConnections.new(host, port, path, list_of_levels, pause_seconds, status_path, uses_tls, concurrency).perform
