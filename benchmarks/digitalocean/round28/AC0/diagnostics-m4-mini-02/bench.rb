#!/usr/bin/ruby
# Diagnostic A/B for card AC0: build the Round 27 workload server at each commit with the same
# stock compiler, then measure requests per second and server CPU per request at 16 connections.
require "json"
require "open3"
ROOT = Dir.pwd
OHA = File.join(ROOT, "oha")
commits = ARGV
results = {}
commits.each do |commit|
  src = File.join(ROOT, "src-#{commit}")
  bin = File.join(ROOT, "server-#{commit}-#{File.basename(File.dirname(File.dirname(ENV.fetch("CRYSTAL_BIN", "/x/crystal/bin/crystal"))))}")
  t0 = Time.now
  out, st = Open3.capture2e(ENV.fetch("CRYSTAL_BIN", "crystal"), "build", "benchmarks/schema_contract_http_server.cr", "--release", "-o", bin, chdir: src)
  abort "build failed #{commit}\n#{out}" unless st.success?
  build_s = (Time.now - t0).round
  payloads = File.join(ROOT, "payloads")
  port = 41500 + results.size
  pid = spawn(bin, "--host=127.0.0.1", "--port=#{port}", "--emit-payloads=#{payloads}", out: File::NULL, err: File::NULL)
  sleep 2
  cells = {"P1" => ["request.json", "application/json"], "P2" => ["request.cbor", "application/cbor"]}
  row = {"build_seconds" => build_s}
  cells.each do |name, (body, type)|
    base = ["-c", "16", "-m", "POST", "-D", File.join(payloads, body), "-T", type, "-A", type, "--no-tui", "--output-format", "json"]
    system(OHA, "-z", "3s", *base, "-o", "/dev/null", "http://127.0.0.1:#{port}/bench/validated")
    runs = 3.times.map do
      cpu_before = `ps -o time= -p #{pid}`.strip
      out = `#{OHA} -z 10s #{base.join(" ")} http://127.0.0.1:#{port}/bench/validated`
      cpu_after = `ps -o time= -p #{pid}`.strip
      j = JSON.parse(out)
      secs = ->(t) { m, s = t.split(":"); m.to_i * 60 + s.to_f }
      reqs = j["statusCodeDistribution"].values.sum
      {"rps" => j["summary"]["requestsPerSec"].round, "cpu_us_per_request" => ((secs.(cpu_after) - secs.(cpu_before)) * 1e6 / reqs).round(1), "statuses" => j["statusCodeDistribution"]}
    end
    row[name] = runs
  end
  Process.kill("TERM", pid)
  Process.wait(pid)
  results["#{commit}@#{ENV["CRYSTAL_BIN"] || "crystal"}"] = row
  puts "#{commit}: #{row.to_json}"
end
File.write(File.join(ROOT, ENV.fetch("AB_OUT", "ab.json")), JSON.pretty_generate(results))
