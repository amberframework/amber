# An Amber app that serves a fixed "hello" page over HTTP/2 and HTTP/1.1 on
# one listener, for h2load and h2spec runs (H2.4).
#
# Over TLS (`--cert` and `--key`) it offers `h2` and `http/1.1` in ALPN, so
# `h2load` measures HTTP/2 and `h2load --h1` HTTP/1.1 against the same
# process. Without them it listens in plaintext, serving prior-knowledge
# h2c and HTTP/1.1. `--h2c-port` adds a listener that speaks only HTTP/2
# with prior knowledge (no HTTP/1.1 fallback), as a proxy sending h2c
# expects.
#
#   crystal-alpha build --release benchmarks/http2_hello_server.cr -o bin/http2_hello_server
#   bin/http2_hello_server --port 8443 --cert cert.pem --key key.pem
#   h2load -n 200000 -c 10 -m 100 https://127.0.0.1:8443/
#
# The request runs the full Amber path: the `:web` pipeline, the router and
# a controller. It prints `READY <address> transport=<http|https>` once it
# listens; SIGINT or SIGTERM drains it (GOAWAY, open requests finish).
require "option_parser"
require "../src/amber"
require "../src/amber/tls"

module Amber::Benchmarks::HTTP2Hello
  class HelloController < Amber::Controller::Base
    def index : String
      response.content_type = "text/plain"
      "hello"
    end
  end

  def self.run(host : String, port : Int32, cert_file : String?, key_file : String?, serves_http2 : Bool, h2c_port : Int32?, max_streams_per_connection : Int32) : Nil
    http2_settings = Amber.settings.server.http2
    http2_settings.enabled = serves_http2
    # h2load does not reconnect after the graceful GOAWAY that ends a
    # connection's lifetime (10,000 streams by default), so a long run
    # raises the limit.
    http2_settings.max_streams_per_connection = max_streams_per_connection
    Amber::Server.router.draw :web do
      get "/", HelloController, :index
    end
    pipeline = Amber::Pipe::Pipeline.new
    pipeline.build :web { }
    pipeline.prepare_pipelines

    server = Amber::HTTP2::DualProtocolServer.new(pipeline, Amber.settings.server.http2)
    transport = "http"
    address = if cert_file && key_file
                transport = "https"
                list_of_alpn_protocols = serves_http2 ? Amber::TLS::LIST_OF_ALPN_PROTOCOLS : Amber::TLS::LIST_OF_HTTP1_ALPN_PROTOCOLS
                Amber::TLS::Backend.bind_listener(server, host, port, key_file, cert_file, false, true, list_of_alpn_protocols)
              else
                Amber::Server.bind_tcp_listener(server, host, port, false, true)
              end
    if h2c_port
      h2c_address = server.bind_http2_only_tcp(host, h2c_port)
      STDOUT.puts "READY #{h2c_address} transport=h2c"
    end
    Signal::INT.trap { server.close }
    Signal::TERM.trap { server.close }
    STDOUT.puts "READY #{address} transport=#{transport} http2=#{serves_http2}"
    STDOUT.flush
    server.listen
  end
end

host = "127.0.0.1"
port = 8443
cert_file = nil.as(String?)
key_file = nil.as(String?)
serves_http2 = true
h2c_port = nil.as(Int32?)
max_streams_per_connection = 10_000_000

OptionParser.parse do |parser|
  parser.banner = "Usage: http2_hello_server [--host HOST] [--port PORT] [--cert FILE --key FILE] [--h2c-port PORT] [--http1-only]"
  parser.on("--host=HOST", "Address to listen on (default 127.0.0.1)") { |value| host = value }
  parser.on("--port=PORT", "Port to listen on (default 8443)") { |value| port = value.to_i }
  parser.on("--cert=FILE", "PEM certificate chain; with --key, serve TLS 1.3") { |value| cert_file = value }
  parser.on("--key=FILE", "PEM private key") { |value| key_file = value }
  parser.on("--h2c-port=PORT", "Also listen on PORT for HTTP/2 only (prior-knowledge h2c)") { |value| h2c_port = value.to_i }
  parser.on("--max-streams-per-connection=COUNT", "Streams one connection may open (default 10000000)") { |value| max_streams_per_connection = value.to_i }
  parser.on("--http1-only", "Serve HTTP/1.1 only (no h2 in ALPN, no h2c)") { serves_http2 = false }
  parser.on("-h", "--help", "Show this help") do
    STDOUT.puts parser
    exit
  end
end

Amber::Benchmarks::HTTP2Hello.run(host, port, cert_file, key_file, serves_http2, h2c_port, max_streams_per_connection)
