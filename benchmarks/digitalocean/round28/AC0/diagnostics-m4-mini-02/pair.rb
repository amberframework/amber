#!/usr/bin/ruby
# Paired bisect probe: build Round 27's commit (src-base) and the candidate (src), then alternate
# 8-second CBOR runs on each and print the ratio of median CPU per request (candidate / base).
require "json"
require "open3"
root = Dir.pwd
secs = ->(t) { m, s = t.split(":"); m.to_i * 60 + s.to_f }
servers = {}
%w[base src].each_with_index do |name, i|
  dir = name == "base" ? "src-base" : "src"
  out, st = Open3.capture2e("crystal", "build", "benchmarks/schema_contract_http_server.cr", "--release", "-o", "#{root}/server-#{name}", chdir: "#{root}/#{dir}")
  unless st.success?
    puts "BUILD_FAILED #{name}"
    exit 0
  end
  port = 41700 + i
  pid = spawn("#{root}/server-#{name}", "--host=127.0.0.1", "--port=#{port}", "--emit-payloads=#{root}/payloads-#{name}", out: File::NULL, err: File::NULL)
  servers[name] = [pid, port]
end
sleep 2
measure = lambda do |name, seconds|
  pid, port = servers[name]
  args = ["-c", "16", "-m", "POST", "-D", "#{root}/payloads-#{name}/#{ENV.fetch("BODY", "request.cbor")}", "-T", ENV.fetch("TYPE", "application/cbor"), "-A", ENV.fetch("TYPE", "application/cbor"), "--no-tui", "--output-format", "json"]
  before = `ps -o time= -p #{pid}`.strip
  result = JSON.parse(`#{root}/oha -z #{seconds}s #{args.join(" ")} http://127.0.0.1:#{port}/bench/validated`)
  after = `ps -o time= -p #{pid}`.strip
  (secs.(after) - secs.(before)) * 1e6 / result["statusCodeDistribution"].values.sum
end
%w[base src].each { |name| measure.(name, 3) }
values = {"base" => [], "src" => []}
4.times { %w[base src].each { |name| values[name] << measure.(name, 8).round(1) } }
servers.each_value { |pid, _| Process.kill("TERM", pid) }
median = ->(list) { list.sort[list.size / 2] }
puts "PAIR base=#{values["base"].join(",")} cand=#{values["src"].join(",")} ratio=#{(median.(values["src"]) / median.(values["base"])).round(3)}"
