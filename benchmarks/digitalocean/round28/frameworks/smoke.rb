#!/usr/bin/env ruby
# frozen_string_literal: true

# Round 28 AC6 smoke check for one framework server (INTERFACE.md, "The workload").
#
#   ruby smoke.rb --host HOST --port PORT [--scheme https|http] [--name NAME]
#                 [--reference FILE] [--json-out FILE]
#   ruby smoke.rb --host HOST --port PORT --capture FILE [--scheme https|http]
#
# Check mode (the default) passes when every check below holds and exits 0; any failure exits 1.
#   P0: GET /bench/filler/0/1 (and /bench/filler/999/42, the last filler route) replies with
#       Amber's status, Content-Type and body bytes, and keeps the connection alive.
#   P1: POST /bench/validated with Amber's 257-byte request.json replies with Amber's status,
#       Content-Type and body bytes.
#   Bad P1: each RequestContract rule broken once (extra property, lengths, uuid, email,
#       1..100, enum 1/2/3, a missing field) replies 422.
#   TLS (https only): a TLS 1.2-only client is refused; a default TLS 1.3 client negotiates
#       TLS_AES_128_GCM_SHA256 with X25519.
# "Byte for byte" covers the status code, the exact Content-Type value and the body bytes;
# the other headers (Date, Server, X-Powered-By) differ by framework and are not part of the
# workload.
#
# Capture mode runs against Amber's reference server (upstream v2-dev
# benchmarks/schema_contract_http_server.cr) and writes the reference file that check mode
# reads; it also requires every bad P1 to get 422 from Amber, so the cases are Amber's rules.
# Runs on Ruby 2.6 and later with the standard library only.

require "base64"
require "digest"
require "json"
require "net/http"
require "openssl"
require "optparse"
require "socket"
require "time"

module RoundTwentyEightSmoke
  DEFAULT_REFERENCE = File.join(__dir__, "reference", "amber-reference.json")

  # Amber's request.json (benchmarks/schema_contract_http_server.cr PAYLOAD.to_json), 257 bytes.
  REQUEST_FIELDS = {
    "request_id" => "01J8Z3M5N70000000000421987",
    "account_id" => "018f1e2d-3c4b-7a69-8f01-000000004219",
    "email" => "performance@example.com",
    "quantity" => 7,
    "active" => true,
    "priority" => 3,
    "tags" => %w[mobile priority returning],
    "note" => "Created from the mobile checkout flow",
  }.freeze
  REQUEST_BODY = JSON.generate(REQUEST_FIELDS).freeze

  P0_PATHS = ["/bench/filler/0/1", "/bench/filler/999/42"].freeze
  P1_PATH = "/bench/validated"

  # Each entry breaks exactly one RequestContract rule.
  BAD_REQUESTS = {
    "additional property" => REQUEST_FIELDS.merge("extra" => 1),
    "request_id shorter than 20" => REQUEST_FIELDS.merge("request_id" => "short-id"),
    "request_id longer than 40" => REQUEST_FIELDS.merge("request_id" => "R" * 41),
    "account_id not a uuid" => REQUEST_FIELDS.merge("account_id" => "not-a-uuid-at-all"),
    "email without @" => REQUEST_FIELDS.merge("email" => "performance.example.com"),
    "quantity 0" => REQUEST_FIELDS.merge("quantity" => 0),
    "quantity 101" => REQUEST_FIELDS.merge("quantity" => 101),
    "priority 4" => REQUEST_FIELDS.merge("priority" => 4),
    "note longer than 200" => REQUEST_FIELDS.merge("note" => "n" * 201),
    "tags missing" => REQUEST_FIELDS.reject { |key, _| key == "tags" },
  }.freeze

  class Check
    attr_reader :results

    def initialize(host, port, scheme, name)
      @host = host
      @port = port
      @scheme = scheme
      @name = name
      @results = []
    end

    def record(label, passed, detail)
      @results << {"check" => label, "passed" => passed, "detail" => detail}
      puts "#{passed ? "PASS" : "FAIL"} #{label}: #{detail}"
    end

    def http
      connection = Net::HTTP.new(@host, @port)
      connection.open_timeout = 5
      connection.read_timeout = 10
      if @scheme == "https"
        connection.use_ssl = true
        connection.verify_mode = OpenSSL::SSL::VERIFY_NONE # the session certificate is self-signed
        connection.min_version = OpenSSL::SSL::TLS1_3_VERSION
      end
      connection
    end

    def reply_record(response)
      body = response.body.to_s.b
      {
        "status" => response.code.to_i,
        "content_type" => response["Content-Type"],
        "body_base64" => Base64.strict_encode64(body),
        "body_sha256" => Digest::SHA256.hexdigest(body),
        "body_bytes" => body.bytesize,
        "connection" => response["Connection"],
      }
    end

    def post(connection, path, body)
      request = Net::HTTP::Post.new(path)
      request["Content-Type"] = "application/json"
      request.body = body
      connection.request(request)
    end

    def replies
      list_of_replies = {}
      http.start do |connection|
        P0_PATHS.each { |path| list_of_replies["GET #{path}"] = reply_record(connection.request(Net::HTTP::Get.new(path))) }
        list_of_replies["POST #{P1_PATH}"] = reply_record(post(connection, P1_PATH, REQUEST_BODY))
      end
      bad = {}
      http.start do |connection|
        BAD_REQUESTS.each do |label, fields|
          bad[label] = post(connection, P1_PATH, JSON.generate(fields)).code.to_i
        end
      end
      [list_of_replies, bad]
    end

    def same_reply?(label, got, want)
      fields = %w[status content_type body_sha256]
      mismatched = fields.reject { |field| got[field] == want[field] }
      if mismatched.empty?
        record(label, true, "status #{got["status"]}, #{got["content_type"]}, #{got["body_bytes"]} body bytes identical to Amber's")
      else
        shown = mismatched.map { |field| "#{field} got #{got[field].inspect} want #{want[field].inspect}" }
        shown << "body got #{Base64.strict_decode64(got["body_base64"]).inspect}" if mismatched.include?("body_sha256")
        record(label, false, shown.join("; "))
      end
    end

    def tls_checks
      refused = begin
        handshake(OpenSSL::SSL::TLS1_2_VERSION, OpenSSL::SSL::TLS1_2_VERSION)
        false
      rescue OpenSSL::SSL::SSLError, Errno::ECONNRESET, EOFError
        true
      end
      record("TLS 1.2 refused", refused, refused ? "a TLS 1.2-only client failed its handshake" : "a TLS 1.2-only client completed a handshake")

      negotiated = handshake(OpenSSL::SSL::TLS1_3_VERSION, nil)
      wanted = negotiated[:version] == "TLSv1.3" && negotiated[:cipher] == "TLS_AES_128_GCM_SHA256" && negotiated[:group] == "X25519"
      record("TLS 1.3 negotiation", wanted, "#{negotiated[:version]} #{negotiated[:cipher]} group #{negotiated[:group]}")
    end

    # Connects with the client's default cipher order (AES-256-GCM first in OpenSSL), so AES-128-GCM
    # is chosen only when the server prefers it.
    def handshake(min_version, max_version)
      context = OpenSSL::SSL::SSLContext.new
      context.verify_mode = OpenSSL::SSL::VERIFY_NONE
      context.min_version = min_version
      context.max_version = max_version if max_version
      socket = TCPSocket.new(@host, @port)
      tls = OpenSSL::SSL::SSLSocket.new(socket, context)
      tls.hostname = @host if tls.respond_to?(:hostname=)
      tls.sync_close = true
      tls.connect
      {version: tls.ssl_version, cipher: tls.cipher.first, group: key_exchange_group(tls)}
    ensure
      tls&.close rescue nil
      socket&.close rescue nil
    end

    def key_exchange_group(tls)
      key = tls.respond_to?(:tmp_key) ? tls.tmp_key : nil
      return key.oid if key.respond_to?(:oid)

      output = IO.popen(["openssl", "s_client", "-connect", "#{@host}:#{@port}", "-tls1_3", "-brief"], err: [:child, :out], in: :close, &:read)
      output[/(?:Negotiated TLS1\.3 group|Server Temp Key): (\w+)/, 1] || "unknown"
    end

    def run(reference)
      list_of_replies, bad = replies
      reference.fetch("replies").each do |label, want|
        got = list_of_replies.fetch(label)
        same_reply?(label, got, want)
        if label.start_with?("GET")
          kept = got["connection"].to_s.downcase != "close"
          record("#{label} keep-alive", kept, "Connection header #{got["connection"].inspect}")
        end
      end
      bad.each { |label, status| record("bad P1 (#{label})", status == 422, "status #{status}") }
      tls_checks if @scheme == "https"
      @results.all? { |result| result["passed"] }
    end

    def capture(path)
      list_of_replies, bad = replies
      failures = bad.reject { |_, status| status == 422 }
      abort "the reference server did not reply 422 to: #{failures.keys.join(", ")}" unless failures.empty?
      abort "the reference P1 did not reply 200" unless list_of_replies["POST #{P1_PATH}"]["status"] == 200
      tls_checks if @scheme == "https"
      reference = {
        "comment" => "Amber's reference replies for the AC6 workload, captured by smoke.rb --capture from upstream v2-dev benchmarks/schema_contract_http_server.cr. Check mode compares status, Content-Type and body bytes.",
        "captured_at" => Time.now.utc.iso8601,
        "captured_from" => "#{@scheme}://#{@host}:#{@port} (#{@name})",
        "request_body_sha256" => Digest::SHA256.hexdigest(REQUEST_BODY),
        "request_body_bytes" => REQUEST_BODY.bytesize,
        "replies" => list_of_replies.transform_values { |reply| reply.reject { |key, _| key == "connection" } },
        "bad_request_statuses" => bad,
      }
      File.write(path, JSON.pretty_generate(reference) + "\n")
      puts "wrote #{path}"
    end
  end

  def self.main(argv)
    options = {scheme: "https", name: "server", reference: DEFAULT_REFERENCE}
    OptionParser.new do |parser|
      parser.banner = "Usage: smoke.rb --host HOST --port PORT [--scheme https|http] [--name NAME] [--reference FILE] [--json-out FILE] [--capture FILE]"
      parser.on("--host HOST") { |value| options[:host] = value }
      parser.on("--port PORT", Integer) { |value| options[:port] = value }
      parser.on("--scheme SCHEME", %w[https http]) { |value| options[:scheme] = value }
      parser.on("--name NAME", "label recorded in the output") { |value| options[:name] = value }
      parser.on("--reference FILE") { |value| options[:reference] = value }
      parser.on("--json-out FILE", "also write the results as JSON") { |value| options[:json_out] = value }
      parser.on("--capture FILE", "write Amber's reference replies to FILE instead of checking") { |value| options[:capture] = value }
    end.parse!(argv)
    abort "--host and --port are required" unless options[:host] && options[:port]

    check = Check.new(options[:host], options[:port], options[:scheme], options[:name])
    if options[:capture]
      check.capture(options[:capture])
      return 0
    end

    reference = JSON.parse(File.read(options[:reference]))
    unless reference["request_body_sha256"] == Digest::SHA256.hexdigest(REQUEST_BODY)
      abort "smoke.rb's request body differs from the one the reference was captured with"
    end
    puts "smoke #{options[:name]} at #{options[:scheme]}://#{options[:host]}:#{options[:port]} against #{options[:reference]}"
    passed = check.run(reference)
    summary = "#{passed ? "PASSED" : "FAILED"} #{options[:name]}: #{check.results.count { |result| result["passed"] }}/#{check.results.size} checks"
    puts summary
    if options[:json_out]
      File.write(options[:json_out], JSON.pretty_generate({
        "name" => options[:name], "target" => "#{options[:scheme]}://#{options[:host]}:#{options[:port]}",
        "checked_at" => Time.now.utc.iso8601, "passed" => passed, "results" => check.results,
      }) + "\n")
    end
    passed ? 0 : 1
  end
end

exit RoundTwentyEightSmoke.main(ARGV) if $PROGRAM_NAME == __FILE__
