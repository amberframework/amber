#!/usr/bin/ruby
# One bisect probe: build the workload server in ./src and report the worst JSON CPU per request.
require "json"
require "open3"
root = Dir.pwd
out, st = Open3.capture2e("crystal", "build", "benchmarks/schema_contract_http_server.cr", "--release", "-o", "#{root}/server", chdir: "#{root}/src")
unless st.success?
  puts "BUILD_FAILED"
  exit 0
end
pid = spawn("#{root}/server", "--host=127.0.0.1", "--port=41600", "--emit-payloads=#{root}/payloads", out: File::NULL, err: File::NULL)
sleep 2
base = ["-c", "16", "-m", "POST", "-D", "#{root}/payloads/request.json", "-T", "application/json", "-A", "application/json", "--no-tui", "--output-format", "json"]
system("#{root}/oha", "-z", "3s", *base, "-o", "/dev/null", "http://127.0.0.1:41600/bench/validated")
secs = ->(t) { m, s = t.split(":"); m.to_i * 60 + s.to_f }
values = 3.times.map do
  before = `ps -o time= -p #{pid}`.strip
  j = JSON.parse(`#{root}/oha -z 10s #{base.join(" ")} http://127.0.0.1:41600/bench/validated`)
  after = `ps -o time= -p #{pid}`.strip
  ((secs.(after) - secs.(before)) * 1e6 / j["statusCodeDistribution"].values.sum).round(1)
end
Process.kill("TERM", pid)
puts "CPU_US #{values.join(" ")}"
