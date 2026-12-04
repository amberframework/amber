# The N2 reuse bench (`run_reuse_bench.rb`): a batch of requests sent at once
# through `Amber::HTTP2::Client`, over one HTTP/2 connection (`--mode h2`) or
# over HTTP/1.1 with one connection per request in flight (`--mode http1`,
# ALPN `http/1.1` only, the same Beryl TLS stack). Every run starts from new
# clients, so connection setup counts. Prints one JSON line.
#
#   crystal-alpha build --release benchmarks/http2_client_reuse_bench.cr -o bin/http2_client_reuse_bench
#   bin/http2_client_reuse_bench --url https://localhost:8443/hello --mode h2 --requests 100 --concurrency 100 --ca server.crt
require "json"
require "option_parser"
require "../src/amber"
require "../src/amber/tls"

module Amber::Benchmarks::HTTP2ClientReuseBench
  # What one run prints.
  struct RunResult
    include JSON::Serializable

    getter mode : String
    getter requests : Int32
    getter ok : Int32
    getter failed : Int32
    getter elapsed_ms : Float64
    getter connections_opened : Int32
    getter protocol : String
    getter first_error : String?

    def initialize(@mode : String, @requests : Int32, @ok : Int32, @failed : Int32, @elapsed_ms : Float64,
                   @connections_opened : Int32, @protocol : String, @first_error : String?)
    end
  end

  def self.build_client(uri : URI, ca_file : String?, list_of_alpn_protocols : Array(String)) : Amber::HTTP2::Client
    context = Amber::Beryl::TLS::Context::Client.new
    context.ca_certificates = ca_file if ca_file
    context.list_of_alpn_protocols = list_of_alpn_protocols
    Amber::HTTP2::Client.new(uri, context)
  end

  def self.run(url : String, mode : String, request_count : Int32, concurrency : Int32, ca_file : String?) : Bool
    uri = URI.parse(url)
    path = uri.request_target
    uses_http2 = mode == "h2"
    client_count = uses_http2 ? 1 : concurrency
    alpn = uses_http2 ? ["h2"] : ["http/1.1"]
    outcomes = Channel(String?).new(request_count)
    started = Time.instant
    list_of_clients = Array(Amber::HTTP2::Client).new(client_count) { build_client(uri, ca_file, alpn) }
    next_request = Atomic(Int32).new(0)
    concurrency.times do |worker|
      client = list_of_clients[worker % client_count]
      spawn do
        while next_request.add(1) < request_count
          begin
            response = client.get(path)
            outcomes.send(response.status_code == 200 ? nil : "status #{response.status_code}")
          rescue error
            outcomes.send("#{error.class.name}: #{error.message}")
          end
        end
      end
    end
    list_of_errors = Array(String).new
    request_count.times do
      error = outcomes.receive
      list_of_errors << error if error
    end
    elapsed_ms = (Time.instant - started).total_milliseconds
    protocol = list_of_clients.first.protocol.try(&.to_s) || "none"
    list_of_clients.each(&.close)
    result = RunResult.new(mode, request_count, request_count - list_of_errors.size, list_of_errors.size,
      elapsed_ms, client_count, protocol, list_of_errors.first?)
    STDOUT.puts result.to_json
    list_of_errors.empty?
  end
end

url = ""
mode = "h2"
request_count = 100
concurrency = 100
ca_file = nil.as(String?)
OptionParser.parse do |parser|
  parser.on("--url URL", "Target URL") { |value| url = value }
  parser.on("--mode MODE", "h2 or http1") { |value| mode = value }
  parser.on("--requests N", "Requests in the batch") { |value| request_count = value.to_i }
  parser.on("--concurrency N", "Requests in flight at once") { |value| concurrency = value.to_i }
  parser.on("--ca FILE", "CA certificate (PEM)") { |value| ca_file = value }
end
exit(Amber::Benchmarks::HTTP2ClientReuseBench.run(url, mode, request_count, concurrency, ca_file) ? 0 : 1)
