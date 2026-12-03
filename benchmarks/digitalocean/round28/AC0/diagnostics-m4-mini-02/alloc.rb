#!/usr/bin/ruby
# Allocation probe: build ./src with today's benchmark server file (diagnostics hook) laid over it,
# then measure collector bytes allocated per request for JSON and CBOR. Allocation is a count, so
# it does not depend on the host's load.
require "json"
require "open3"
root = Dir.pwd
File.write("#{root}/src/benchmarks/schema_contract_http_server.cr", File.read("#{root}/overlay_server.cr"))
out, st = Open3.capture2e("crystal", "build", "benchmarks/schema_contract_http_server.cr", "--release", "-Dbenchmark_diagnostics", "-o", "#{root}/server", chdir: "#{root}/src")
unless st.success?
  puts "BUILD_FAILED #{out.lines.last(3).join(" ").strip}"
  exit 0
end
gc = "#{root}/gc.tsv"
File.delete(gc) if File.exist?(gc)
pid = spawn("#{root}/server", "--host=127.0.0.1", "--port=41800", "--emit-payloads=#{root}/payloads", "--gc-stats=#{gc}", out: File::NULL, err: File::NULL)
sleep 2
total = lambda do
  Process.kill("USR1", pid)
  sleep 0.3
  File.readlines(gc).last.split("\t")[5].to_i
end
result = {}
{"json" => ["request.json", "application/json"], "cbor" => ["request.cbor", "application/cbor"]}.each do |name, (body, type)|
  args = ["-c", "16", "-m", "POST", "-D", "#{root}/payloads/#{body}", "-T", type, "-A", type, "--no-tui", "--output-format", "json"]
  system("#{root}/oha", "-n", "5000", *args, "-o", "/dev/null", "http://127.0.0.1:41800/bench/validated")
  before = total.call
  j = JSON.parse(`#{root}/oha -n 20000 #{args.join(" ")} http://127.0.0.1:41800/bench/validated`)
  after = total.call
  result[name] = ((after - before).to_f / j["statusCodeDistribution"].values.sum).round
end
Process.kill("TERM", pid)
puts "ALLOC json=#{result["json"]} cbor=#{result["cbor"]}"
