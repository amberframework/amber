# Round 28 idle-connection holder (card AC1, PLAN section 4 "memory per connection").
# Runs on the load generator. Opens keep-alive connections to the target, sends one GET on
# each so every connection has finished its handshake and served a request, then holds them
# open and idle. It opens in batches: after each batch it writes `BATCH <count>` and waits for
# the harness, which reads the target's free memory first, to answer SIGUSR2 (open the next
# batch) or SIGUSR1 (stop opening). So the target can pass its memory floor by one batch at most.
# It pauses at each level so the harness can read the target's memory.
#
#   hold_idle_connections --host=10.x --port=41019 --path=/bench/filler/0/1 --levels=1000,10000,50000 \
#     --pause=30 --batch=250 --status=/tmp/idle.status [--tls]
#
# Status lines (appended): `BATCH <count>` after each batch, `AT <level> <count>` when a level
# is reached, `STOPPED <count>` after SIGUSR1, `HELD <count>` when it is done opening; it then
# holds until SIGTERM and writes `CLOSED <count>`. SIGTERM at any point closes everything and exits.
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
    @next_batch = Channel(Nil).new(1)

    def initialize(@host : String, @port : Int32, @path : String, @list_of_levels : Array(Int32),
                   @pause_seconds : Int32, @batch_size : Int32, @status_path : String, @uses_tls : Bool,
                   @concurrency : Int32)
    end

    def perform : Nil
      Signal::USR1.trap do
        @stop_requested = true
        wake_opener
      end
      Signal::USR2.trap { wake_opener }
      Signal::TERM.trap do
        @closing_requested = true
        @stop_requested = true
        wake_opener
      end
      @list_of_levels.each do |level|
        open_until(level)
        break if @stop_requested
        write_status("AT #{level} #{list_of_clients.size}")
        pause_at_level
      end
      write_status("STOPPED #{list_of_clients.size}") if @stop_requested && !@closing_requested
      write_status("HELD #{list_of_clients.size}")
      until @closing_requested
        sleep 200.milliseconds
      end
      list_of_clients.each(&.close)
      write_status("CLOSED #{list_of_clients.size}")
    end

    # Wakes the opener waiting between batches; a second wake before it reads is dropped.
    private def wake_opener : Nil
      select
      when @next_batch.send(nil)
      else
      end
    end

    private def pause_at_level : Nil
      deadline = Time.instant + @pause_seconds.seconds
      while Time.instant < deadline && !@closing_requested
        sleep 200.milliseconds
      end
    end

    # Opens connections in batches of `@batch_size`, each batch with `@concurrency` fibers, until
    # *level* are open or a stop arrives; waits for the harness's answer between batches.
    private def open_until(level : Int32) : Nil
      until list_of_clients.size >= level || @stop_requested
        batch_target = Math.min(level, list_of_clients.size + @batch_size)
        open_batch(batch_target)
        break if @stop_requested || list_of_clients.size >= level
        write_status("BATCH #{list_of_clients.size}")
        @next_batch.receive
      end
    end

    private def open_batch(batch_target : Int32) : Nil
      done = Channel(Nil).new
      @concurrency.times do
        spawn do
          begin
            until list_of_clients.size + @in_flight >= batch_target || @stop_requested
              @in_flight += 1
              begin
                client = open_one
              ensure
                @in_flight -= 1
              end
              list_of_clients << client if client
            end
          ensure
            # Whatever ends this fiber, open_batch still gets its reply and the holder never waits for good.
            done.send(nil)
          end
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
batch_size = 250
status_path = "idle.status"
uses_tls = false
concurrency = 32

OptionParser.parse do |parser|
  parser.on("--host=HOST", "Target address") { |value| host = value }
  parser.on("--port=PORT", "Target port") { |value| port = value.to_i }
  parser.on("--path=PATH", "Path of the one GET each connection sends") { |value| path = value }
  parser.on("--levels=LIST", "Comma-separated connection counts to pause at") { |value| list_of_levels = value.split(',').map(&.to_i) }
  parser.on("--pause=SECONDS", "Seconds to hold at each level") { |value| pause_seconds = value.to_i }
  parser.on("--batch=COUNT", "Connections per batch; the harness approves each next batch") { |value| batch_size = value.to_i }
  parser.on("--status=PATH", "Status file the harness polls") { |value| status_path = value }
  parser.on("--concurrency=N", "Connections opened at once") { |value| concurrency = value.to_i }
  parser.on("--tls", "Connect over TLS 1.3") { uses_tls = true }
end

Round28::HoldIdleConnections.new(host, port, path, list_of_levels, pause_seconds, batch_size, status_path, uses_tls, concurrency).perform
