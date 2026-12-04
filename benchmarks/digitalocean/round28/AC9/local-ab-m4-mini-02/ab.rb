#!/usr/bin/ruby
# AC9 local same-machine A/B: Round 27 (r27), v2-dev before the change (base) and with it (ac9).
# Each binary is a release build of benchmarks/schema_contract_http_server.cr with the diagnostics hook.
# Runs alternate binary order every round; CPU per request is the ps CPU-time delta over completed
# requests, allocation per request the collector total_bytes delta. Ratios are what this measures;
# loopback on a shared mini is not the droplet.
require "json"
require "open3"
require "digest"
root = Dir.pwd
abort "oha hash mismatch" unless Digest::SHA256.file("#{root}/oha").hexdigest == "f36ac794c1d7c8211c7bccc22670020d2ff4a7d6a69f5225d4ab107b0036c096"
labels = (ENV["LABELS"] || "r27 base ac9").split
rounds = (ENV["ROUNDS"] || "6").to_i
seconds = (ENV["SECONDS_PER_RUN"] || "8").to_i
threads = labels.map do |label|
  Thread.new do
    out, st = Open3.capture2e("crystal", "build", "benchmarks/schema_contract_http_server.cr", "--release", "-Dbenchmark_diagnostics", *(ENV["TLS"] ? ["-Dbenchmark_tls_openssl"] : []), "-o", "#{root}/server-#{label}", chdir: "#{root}/#{label}")
    abort "BUILD_FAILED #{label}\n#{out}" unless st.success?
  end
end
threads.each(&:join)
servers = {}
labels.each_with_index do |label, i|
  port = 41900 + i
  gc = "#{root}/gc-#{label}.tsv"
  File.delete(gc) if File.exist?(gc)
  pid = spawn("#{root}/server-#{label}", "--host=127.0.0.1", "--port=#{port}", "--emit-payloads=#{root}/payloads", "--gc-stats=#{gc}", *(ENV["TLS"] ? ["--tls-key=#{root}/key.pem", "--tls-cert=#{root}/cert.pem"] : []), out: File::NULL, err: File::NULL)
  servers[label] = {pid: pid, port: port, gc: gc}
end
sleep 3
secs = ->(t) { parts = t.split(":").map(&:to_f); parts.reverse.each_with_index.sum { |v, i| v * 60**i } }
gc_total = lambda do |label|
  s = servers[label]
  before = File.exist?(s[:gc]) ? File.readlines(s[:gc]).size : 0
  Process.kill("USR1", s[:pid])
  20.times { break if File.exist?(s[:gc]) && File.readlines(s[:gc]).size > before; sleep 0.05 }
  File.readlines(s[:gc]).last.split("\t")[5].to_i
end
payloads = {
  "P0" => ["-m", "GET"], "path0" => "/bench/filler/0/1",
}
cells = []
(ENV["PAYLOADS"] || "P0 P1 P2").split.each { |p| [16, 256].each { |c| cells << [p, c] } }
oha_args = lambda do |payload, conns|
  base = ["-c", conns.to_s, "--no-tui", "--output-format", "json"] + (ENV["TLS"] ? ["--insecure"] : [])
  case payload
  when "P0" then [base, "/bench/filler/0/1"]
  when "P1" then [base + ["-m", "POST", "-D", "#{root}/payloads/request.json", "-T", "application/json", "-A", "application/json"], "/bench/validated"]
  else           [base + ["-m", "POST", "-D", "#{root}/payloads/request.cbor", "-T", "application/cbor", "-A", "application/cbor"], "/bench/validated"]
  end
end
measure = lambda do |label, payload, conns, secs_run|
  s = servers[label]
  args, path = oha_args.(payload, conns)
  cpu0 = secs.(`ps -o time= -p #{s[:pid]}`.strip)
  alloc0 = gc_total.(label)
  out = `#{root}/oha -z #{secs_run}s #{args.join(" ")} #{ENV["TLS"] ? "https" : "http"}://127.0.0.1:#{s[:port]}#{path}`
  cpu1 = secs.(`ps -o time= -p #{s[:pid]}`.strip)
  alloc1 = gc_total.(label)
  j = JSON.parse(out)
  ok = j["statusCodeDistribution"].select { |k, _| k.start_with?("2") }.values.sum
  total = j["statusCodeDistribution"].values.sum
  raise "non-2xx #{label} #{payload}: #{j["statusCodeDistribution"]}" unless ok == total && total > 0
  {"label" => label, "payload" => payload, "connections" => conns, "requests" => total, "rps" => j["summary"]["requestsPerSec"],
   "cpu_us_per_request" => (cpu1 - cpu0) * 1e6 / total, "alloc_bytes_per_request" => (alloc1 - alloc0).to_f / total}
end
results = []
cells.each do |payload, conns|
  labels.each { |l| measure.(l, payload, conns, 3) }
  rounds.times do |r|
    labels.rotate(r).each { |l| results << measure.(l, payload, conns, seconds).merge("round" => r) }
  end
end
servers.each_value { |s| Process.kill("TERM", s[:pid]) }
File.write("#{root}/ab-results#{ENV["TLS"] ? "-tls" : ""}.json", JSON.pretty_generate(results))
median = ->(xs) { s = xs.sort; s.size.odd? ? s[s.size / 2] : (s[s.size / 2 - 1] + s[s.size / 2]) / 2.0 }
cells.each do |payload, conns|
  row = labels.to_h { |l| rs = results.select { |x| x["label"] == l && x["payload"] == payload && x["connections"] == conns }; [l, [median.(rs.map { |x| x["cpu_us_per_request"] }), median.(rs.map { |x| x["alloc_bytes_per_request"] })]] }
  puts "#{payload} C#{conns} " + labels.map { |l| format("%s %.2f us (x%.3f) %d B", l, row[l][0], row[l][0] / row[labels.first][0], row[l][1]) }.join(" | ")
end
