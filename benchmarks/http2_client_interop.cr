# One interop check of `Amber::HTTP2::Client` against a peer server, for the
# N2 harness (`run_interop.rb`). Prints one JSON line and exits 0 when the
# check passed, 1 when it failed.
#
#   crystal-alpha build --release benchmarks/http2_client_interop.cr -o bin/http2_client_interop
#   bin/http2_client_interop --url https://localhost:8443/hello --check hello --ca server.crt
#
# An `https://` URL offers ALPN `h2` and `http/1.1` over Beryl TLS 1.3,
# verifying the server against `--ca`; an `http://` URL speaks
# prior-knowledge h2c.
require "json"
require "option_parser"
require "../src/amber"
require "../src/amber/tls"

module Amber::Benchmarks::HTTP2ClientInterop
  GZIP_PAYLOAD = "n2 gzip payload line\n" * 512

  # What one check prints.
  struct CheckResult
    include JSON::Serializable

    getter check : String
    getter? ok : Bool
    getter protocol : String
    getter elapsed_ms : Int64
    getter detail : String

    def initialize(@check : String, @ok : Bool, @protocol : String, @elapsed_ms : Int64, @detail : String)
    end
  end

  # Raised when a response is not what the check expects.
  class CheckFailed < Exception
  end

  def self.build_client(uri : URI, ca_file : String?) : Amber::HTTP2::Client
    if uri.scheme == "https"
      context = Amber::Beryl::TLS::Context::Client.new
      context.ca_certificates = ca_file if ca_file
      Amber::HTTP2::Client.new(uri, context)
    else
      Amber::HTTP2::Client.new(uri, h2c: true)
    end
  end

  def self.protocol_name(client : Amber::HTTP2::Client) : String
    protocol = client.protocol
    if protocol.nil?
      "none"
    elsif protocol.http2?
      "h2"
    else
      "http/1.1"
    end
  end

  def self.expected_bytes(size : Int32) : Bytes
    Bytes.new(size) { |index| (index % 256).to_u8 }
  end

  def self.expect_ok(response : ::HTTP::Client::Response) : Nil
    raise CheckFailed.new("status #{response.status_code}") unless response.status_code == 200
  end

  def self.run_check(client : Amber::HTTP2::Client, uri : URI, check : String) : String
    path = uri.request_target
    case check
    when "hello", "alpn_fallback"
      response = client.get(path)
      expect_ok(response)
      raise CheckFailed.new("body #{response.body.inspect}") unless response.body == "hello"
      "body hello"
    when "echo_64k"
      payload = Bytes.new(65_536) { |index| ((index * 7) % 251).to_u8 }
      response = client.post(path, body: payload)
      expect_ok(response)
      raise CheckFailed.new("echo of #{response.body.bytesize} bytes differs") unless response.body.to_slice == payload
      "echoed 65536 bytes"
    when "bytes_1mb"
      response = client.get(path)
      expect_ok(response)
      raise CheckFailed.new("1 MiB body differs (#{response.body.bytesize} bytes)") unless response.body.to_slice == expected_bytes(1_048_576)
      "1048576 bytes match"
    when "concurrent_100"
      list_of_failures = Channel(String?).new(100)
      100.times do
        spawn do
          response = client.get(path)
          list_of_failures.send(response.status_code == 200 && response.body == "hello" ? nil : "status #{response.status_code} body #{response.body.inspect}")
        rescue error
          list_of_failures.send(error.message || error.class.name)
        end
      end
      failures = Array(String).new
      100.times do
        failure = list_of_failures.receive
        failures << failure if failure
      end
      raise CheckFailed.new("#{failures.size} of 100 failed: #{failures.first}") unless failures.empty?
      "100 of 100 hello"
    when "gzip"
      # The client asks for gzip, deflate and br itself and decodes the reply.
      response = client.get(path)
      expect_ok(response)
      raise CheckFailed.new("decoded body differs (#{response.body.bytesize} bytes)") unless response.body == GZIP_PAYLOAD
      "decoded #{response.body.bytesize} bytes from a gzip response (Accept-Encoding #{Amber::HTTP2::Client::ACCEPT_ENCODING})"
    when "trailers"
      response = client.get(path)
      expect_ok(response)
      raise CheckFailed.new("body #{response.body.inspect}") unless response.body == "trailers"
      trailer = response.headers["X-Checksum"]?
      raise CheckFailed.new("trailer X-Checksum = #{trailer.inspect}") unless trailer == "n2-trailer-ok"
      "body trailers, X-Checksum n2-trailer-ok"
    else
      raise CheckFailed.new("unknown check #{check}")
    end
  end

  def self.run(url : String, check : String, ca_file : String?) : Bool
    uri = URI.parse(url)
    started = Time.instant
    client = build_client(uri, ca_file)
    begin
      detail = run_check(client, uri, check)
      ok = true
    rescue error
      detail = "#{error.class.name}: #{error.message}"
      ok = false
    end
    protocol = protocol_name(client)
    client.close
    elapsed_ms = (Time.instant - started).total_milliseconds.to_i64
    STDOUT.puts CheckResult.new(check, ok, protocol, elapsed_ms, detail).to_json
    ok
  end
end

url = ""
check = ""
ca_file = nil.as(String?)
OptionParser.parse do |parser|
  parser.on("--url URL", "Target URL") { |value| url = value }
  parser.on("--check NAME", "Check name") { |value| check = value }
  parser.on("--ca FILE", "CA certificate (PEM)") { |value| ca_file = value }
end
exit(Amber::Benchmarks::HTTP2ClientInterop.run(url, check, ca_file) ? 0 : 1)
