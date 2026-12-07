#!/usr/bin/ruby
# Runs on a load generator. Drives every cell of one pair against its target over the private
# network and writes PLAN section 4's files for every run.
#   ruby run_cells.rb CONFIG.json
# CONFIG holds: pair, target_private, port, loadgen_interface, cells (each with name, kind,
# transport, payload, connections, routes, binary), runs_per_cell, warmup_seconds,
# measured_seconds, handshake_seconds, profile_seconds, server_arguments, tls_arguments,
# idle_levels, idle_pause_seconds, out_dir, environment (the pair's base environment.json).
#
# Cell kinds: "throughput" (the default: runs_per_cell measured runs in rotating order, each
# followed by a new-connection run), "soak" (one long measured run, its own measured_seconds),
# and "idle" (memory per held connection at each of idle_levels; PLAN section 4).
#
# AC6 cells name a "framework" and a "front" ("own": the server terminates TLS itself; "caddy":
# Caddy terminates TLS 1.3 on PORT and proxies plain HTTP/1.1 to the server on
# 127.0.0.1:UPSTREAM_PORT). A framework cell with a "binary" is the Crystal workload server (the
# amber rows); any other framework runs from its tarball (CONFIG["frameworks"]) through its
# run.sh, with PORT, MODE (tls|plain), BIND, TLS_CERT and TLS_KEY. The server is the systemd
# unit amber-bench and Caddy the unit amber-bench-front; CPU and memory cover every process in
# those units' cgroups (Puma workers, the BEAM's helpers, Caddy), each unit reported apart and summed.
#
# Card AC3 adds transports T2 (HTTP/2 over TLS 1.3, ALPN h2) and T2c (prior-knowledge h2c), driven
# by h2load with `streams` (-m) per connection; its load.json is written from h2load's output
# (h2load.txt) and its per-request log, in oha's shape. Cell keys: "kx" (the key-exchange setting;
# "tls_groups" is the server's --tls-groups list for it), "http2_server" (serve with
# DualProtocolServer), "hpack_table_size", "trim_response_headers". The HTTP/2 tools come from
# /opt/amber-bench/h2tools (remote/build_h2tools.sh): h2load, nghttp, OpenSSL 3.5's s_time and
# s_client, and the holder and full-handshake client built against that OpenSSL.
require "json"
require "open3"
require "fileutils"
require "time"
require_relative "h2load_report"
require "shellwords"

CONFIG = JSON.parse(File.read(ARGV.fetch(0)))
TARGET = CONFIG.fetch("target_private")
PORT = CONFIG.fetch("port")
OUT = CONFIG.fetch("out_dir")
LOADGEN_INTERFACE = CONFIG.fetch("loadgen_interface")
TARGET_INTERFACE = CONFIG.fetch("target_interface")
SSH = ["ssh", "-i", "/root/.ssh/target_key", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=accept-new", "root@#{TARGET}"]
SCP = ["scp", "-q", "-i", "/root/.ssh/target_key", "-o", "BatchMode=yes"]
PAYLOADS = "/opt/amber-bench/payloads"
GC_FILE = "/var/lib/amber-bench/gc.tsv"
# AC10: the memory census a `-Dbenchmark_memory_census` server appends on SIGUSR2.
CENSUS_FILE = "/var/lib/amber-bench/census.jsonl"
UPSTREAM_PORT = CONFIG.fetch("upstream_port", PORT + 1)
SERVER_UNIT = "amber-bench"
FRONT_UNIT = "amber-bench-front"
TLS_CERT = "/opt/amber-bench/tls/cert.pem"
TLS_KEY = "/opt/amber-bench/tls/key.pem"
SMOKE = "/opt/amber-bench/frameworks/smoke.rb"
# The 512 MB target stops an idle cell when available memory falls below this (PLAN 11a.4).
IDLE_MEMORY_FLOOR_KB = 32 * 1024
H2TOOLS = "/opt/amber-bench/h2tools/bin"
USES_H2TOOLS = CONFIG.fetch("h2tools", false)
# OpenSSL 3.5 (s_time, s_client) when the session built the HTTP/2 tools, else Ubuntu's (AC0, AC1).
OPENSSL = USES_H2TOOLS ? File.join(H2TOOLS, "openssl") : "openssl"
HOLDER = USES_H2TOOLS ? File.join(H2TOOLS, "hold_idle_connections") : "/opt/amber-bench/bin/hold_idle_connections"

# P0 uses a filler route: an empty-body GET answered 200 from the existing table, so the
# measured route table stays at Round 27's 1,002 routes.
PAYLOAD_REQUESTS = {
  "P0" => {"method" => "GET", "path" => "/bench/filler/0/1"},
  "P1" => {"method" => "POST", "path" => "/bench/validated", "type" => "application/json", "body" => "request.json"},
  "P2" => {"method" => "POST", "path" => "/bench/validated", "type" => "application/cbor", "body" => "request.cbor"},
  "P3" => {"method" => "POST", "path" => "/bench/validated", "type" => "application/cose", "body" => "request.cose"},
}

# Route tables (PLAN section 3, R): filler routes and unreachable (shadowed) routes; each table
# also holds the two measured POST routes. R1002D1000 is R1002 plus 1,000 routes that
# `amber routes --check` reports as shadowed; R1002 is that table pruned.
ROUTE_TABLES = {
  "R1002" => {"filler" => 1_000, "shadowed" => 0},
  "R1002D1000" => {"filler" => 1_000, "shadowed" => 1_000},
  "R10k" => {"filler" => 10_000, "shadowed" => 0},
}

def run!(*cmd)
  out, status = Open3.capture2e(*cmd)
  raise "failed (#{status.exitstatus}): #{cmd.join(" ")}\n#{out}" unless status.success?
  out
end

def on_target(script)
  run!(*SSH, script)
end

def log(message)
  line = "#{Time.now.utc.iso8601} pair#{CONFIG["pair"]} #{message}"
  puts line
  $stdout.flush
  File.open(File.join(OUT, "run_cells-pair#{CONFIG["pair"]}.log"), "a") { |f| f.puts line }
end

def tls?(cell)
  %w[T1 T2].include?(cell["transport"])
end

# T2 and T2c speak HTTP/2 and are driven by h2load; T0 and T1 by oha.
def http2?(cell)
  %w[T2 T2c].include?(cell["transport"])
end

# An AC6 cell names a framework; AC0-AC5 cells do not, and keep their original behavior.
def framework_cell?(cell)
  !cell["framework"].nil?
end

# The Crystal workload server (schema_contract_http_server): the only server with the
# collector-statistics hook, so the only one whose allocation per request is measured.
def workload_binary?(cell)
  !cell["binary"].nil?
end

def caddy_front?(cell)
  cell["front"] == "caddy"
end

def server_units(cell)
  caddy_front?(cell) ? [SERVER_UNIT, FRONT_UNIT] : [SERVER_UNIT]
end

# One ssh round trip that returns the server's CPU ticks, memory, interface counters, socket
# summary, system memory, established connections and a fresh collector line, parsed into a hash.
# It also reads, for every unit of the cell's server (the framework and, in the Caddy row,
# Caddy), the cgroup's CPU counters and each process's name and Rss, Pss and Anonymous memory.
def snapshot_script(cell)
  <<~SH
    pid=$(systemctl show -p MainPID --value #{SERVER_UNIT})
    echo "@pid $pid"
    echo "@time $(date +%s.%N)"
    echo "@clk $(getconf CLK_TCK)"
    echo "@stat $(cat /proc/$pid/stat)"
    awk '/^(Rss|Pss|Anonymous):/ {print "@smaps " $1 " " $2}' /proc/$pid/smaps_rollup
    for unit in #{server_units(cell).join(" ")}; do
      cg=$(systemctl show -p ControlGroup --value $unit)
      [ -n "$cg" ] && [ -r /sys/fs/cgroup$cg/cpu.stat ] || continue
      echo "@unit $unit $(systemctl show -p MainPID --value $unit) $(awk '{printf "%s=%s ", $1, $2}' /sys/fs/cgroup$cg/cpu.stat)"
      for p in $(cat /sys/fs/cgroup$cg/cgroup.procs); do
        [ -r /proc/$p/smaps_rollup ] || continue
        awk -v u=$unit -v p=$p -v c="$(tr ' ' '_' < /proc/$p/comm)" '/^(Rss|Pss|Anonymous):/ {v[$1]=$2} END {print "@proc " u " " p " " c " " v["Rss:"]+0 " " v["Pss:"]+0 " " v["Anonymous:"]+0}' /proc/$p/smaps_rollup
      done
    done
    for f in rx_bytes tx_bytes rx_packets tx_packets; do echo "@net $f $(cat /sys/class/net/#{TARGET_INTERFACE}/statistics/$f)"; done
    awk '$1 == "TCP:" {print "@sockstat " $3 " " $5 " " $7 " " $9 " " $11}' /proc/net/sockstat
    awk '/^(MemTotal|MemFree|MemAvailable|Slab|SReclaimable|SUnreclaim|KernelStack|PageTables):/ {print "@meminfo " $1 " " $2}' /proc/meminfo
    echo "@established $(ss -Htn state established '( sport = :#{PORT} )' | wc -l)"
    #{workload_binary?(cell) ? "kill -USR1 $pid; sleep 0.3; echo \"@gc $(tail -1 #{GC_FILE})\"" : "true"}
  SH
end

def target_snapshot(cell)
  raw = on_target(snapshot_script(cell))
  snap = {"raw" => raw, "smaps_kb" => {}, "net" => {}, "meminfo_kb" => {}, "units" => {}}
  raw.each_line do |line|
    key, rest = line.chomp.split(" ", 2)
    case key
    when "@pid" then snap["pid"] = rest.to_i
    when "@time" then snap["time"] = rest.to_f
    when "@clk" then snap["clk_tck"] = rest.to_i
    when "@stat"
      fields = rest.sub(/\A.*\) /, "").split # fields after the command name; utime is index 11
      snap["utime_ticks"] = fields[11].to_i
      snap["stime_ticks"] = fields[12].to_i
    when "@smaps"
      name, kb = rest.split
      snap["smaps_kb"][name.delete(":").downcase] = kb.to_i
    when "@net"
      name, value = rest.split
      snap["net"][name] = value.to_i
    when "@sockstat"
      inuse, orphan, tw, alloc, mem = rest.split.map(&:to_i)
      snap["sockstat"] = {"inuse" => inuse, "orphan" => orphan, "tw" => tw, "alloc" => alloc, "mem_pages" => mem}
    when "@meminfo"
      name, kb = rest.split
      snap["meminfo_kb"][name.delete(":")] = kb.to_i
    when "@established" then snap["established"] = rest.to_i
    when "@unit"
      unit, main_pid, *counters = rest.split
      stat = counters.to_h { |pair| k, v = pair.split("=", 2); [k, v.to_i] }
      snap["units"][unit] = {"main_pid" => main_pid.to_i, "cpu_usage_usec" => stat["usage_usec"], "cpu_user_usec" => stat["user_usec"],
                             "cpu_system_usec" => stat["system_usec"], "processes" => []}
    when "@proc"
      unit, pid, comm, rss, pss, anon = rest.split
      (snap["units"][unit] ||= {"processes" => []})["processes"] << {"pid" => pid.to_i, "comm" => comm, "rss_kb" => rss.to_i, "pss_kb" => pss.to_i, "anonymous_kb" => anon.to_i}
    when "@gc"
      cols = rest.split("\t").map(&:to_i)
      snap["gc"] = {"unix_ms" => cols[0], "heap_size" => cols[1], "free_bytes" => cols[2], "unmapped_bytes" => cols[3],
                    "bytes_since_gc" => cols[4], "total_bytes" => cols[5], "gc_no" => cols[6],
                    # AC12: responses that found the request slot pool empty (servers before AC12 write 7 columns).
                    "slot_miss" => cols[7]}
    end
  end
  processes = snap["units"].values.flat_map { |u| u["processes"] }
  snap["tree"] = {"processes" => processes.size, "rss_kb" => processes.sum { |p| p["rss_kb"] }, "pss_kb" => processes.sum { |p| p["pss_kb"] },
                  "anonymous_kb" => processes.sum { |p| p["anonymous_kb"] }, "cpu_usage_usec" => snap["units"].values.sum { |u| u["cpu_usage_usec"].to_i }}
  snap
end

def slab_text
  on_target("slabtop -o -s c | head -40")
end

def loadgen_net
  %w[rx_bytes tx_bytes rx_packets tx_packets].to_h { |f| [f, File.read("/sys/class/net/#{LOADGEN_INTERFACE}/statistics/#{f}").to_i] }
end

# The oha command for CELL: its payload, connection count and transport. TLS cells use https
# with --insecure (the session's self-signed certificate; the server's work is the same).
def oha_command(cell, seconds, output, keepalive: true)
  spec = PAYLOAD_REQUESTS.fetch(cell["payload"])
  cmd = ["/usr/local/bin/oha", "-z", "#{seconds}s", "--wait-ongoing-requests-after-deadline", "-c", cell["connections"].to_s,
         "-m", spec["method"], "--no-tui", "--output-format", "json", "-o", output]
  cmd += ["-D", File.join(PAYLOADS, spec["body"]), "-T", spec["type"], "-A", spec["type"]] if spec["body"]
  cmd << "--disable-keepalive" unless keepalive
  cmd << "--insecure" if tls?(cell)
  cmd << "#{tls?(cell) ? "https" : "http"}://#{TARGET}:#{PORT}#{spec["path"]}"
  cmd
end

# The h2load command for an HTTP/2 CELL: its payload, connections, streams per connection (-m),
# the groups the client offers (Chrome's: X25519MLKEM768 and X25519 shares), the HPACK table it
# advertises for the server's encoder (--header-table-size, 0 in HPACK0 cells), and a per-request
# log for latency percentiles. h2load uses ALPN h2 over https and prior knowledge over http.
def h2load_command(cell, seconds, raw_path, log_path, threads: nil)
  spec = PAYLOAD_REQUESTS.fetch(cell["payload"])
  connections = cell["connections"]
  threads = [threads || CONFIG.fetch("h2load_threads"), connections].min
  cmd = [File.join(H2TOOLS, "h2load"), "-D", seconds.to_s, "-c", connections.to_s, "-m", cell.fetch("streams", 1).to_s,
         "-t", threads.to_s, "--groups=#{CONFIG.fetch("h2load_groups")}"]
  cmd << "--log-file=#{log_path}" if log_path
  cmd << "--header-table-size=#{cell["hpack_table_size"]}" if cell["hpack_table_size"]
  cmd += ["-d", File.join(PAYLOADS, spec["body"]), "-H", "content-type: #{spec["type"]}", "-H", "accept: #{spec["type"]}"] if spec["body"]
  cmd << "#{tls?(cell) ? "https" : "http"}://#{TARGET}:#{PORT}#{spec["path"]}"
  cmd
end

# Runs CELL's load tool for SECONDS and writes load.json at OUTPUT (oha's own JSON, or the
# h2load summary above with h2load.txt beside it). KEEPALIVE false is oha's new-connection run.
def run_load(cell, seconds, output, keepalive: true)
  return run!(*oha_command(cell, seconds, output, keepalive: keepalive)) unless http2?(cell)
  raise "h2load has no new-connection mode" unless keepalive
  log_path = "/tmp/h2load-#{Process.pid}-#{File.basename(File.dirname(output))}.log"
  raw = run!(*h2load_command(cell, seconds, "", log_path))
  File.write(output.sub(/load\.json\z/, "h2load.txt").sub(/\.json\z/, ".h2load.txt"), raw)
  File.write(output, JSON.pretty_generate(h2load_load_json(raw, log_path)) + "\n")
ensure
  File.delete(log_path) if log_path && File.exist?(log_path)
end

# Seth's load-generator cost comparison (2026-12-04): a cell with "split_generators": N is driven
# by N of the pair's extra load generators (CONFIG split_generators, e.g. three Basic droplets)
# instead of this one. Its connections are split evenly (the first ones take any remainder);
# every generator starts in the same second (remote/generator_run.sh waits for it), samples its
# own CPU, and the first captures its connections' handshakes. Their files come back to
# generators/gen<i>/ and their load.json are summed into the run's load.json.
def run_split_load(cell, seconds, run_dir, captures_setup)
  list_of_generators = CONFIG.fetch("split_generators").first(cell.fetch("split_generators"))
  raise "cell asks for #{cell["split_generators"]} generators, the pair has #{list_of_generators.size}" if list_of_generators.size < cell["split_generators"]
  total = cell.fetch("connections")
  shares = list_of_generators.each_index.map { |i| total / list_of_generators.size + (i < total % list_of_generators.size ? 1 : 0) }
  start = Time.now.to_i + 8 # time for every ssh to arrive before the start second
  remote_dir = "/tmp/split-#{File.basename(File.dirname(run_dir))}-#{File.basename(run_dir)}"
  threads = list_of_generators.each_with_index.map do |generator, i|
    share = cell.merge("connections" => shares[i])
    command = if http2?(cell)
                h2load_command(share, seconds, nil, nil, threads: generator.fetch("vcpus"))
              else
                oha_command(share, seconds, File.join(remote_dir, "load.json"))
              end
    tool = http2?(cell) ? "h2load" : "oha"
    capture = captures_setup && i.zero? && tls?(cell) ? "yes" : "no"
    script = "bash /opt/amber-bench/harness/remote/generator_run.sh #{start} #{remote_dir} #{tool} #{capture} #{PORT} -- #{command.map { |a| "'#{a}'" }.join(" ")}"
    Thread.new do
      run!("ssh", "-i", "/root/.ssh/target_key", "-o", "BatchMode=yes", "root@#{generator.fetch("vpc_ip")}", script)
      local = File.join(run_dir, "generators", "gen#{i + 1}")
      FileUtils.mkdir_p(local)
      run!("scp", "-q", "-r", "-i", "/root/.ssh/target_key", "-o", "BatchMode=yes", "root@#{generator["vpc_ip"]}:#{remote_dir}/.", local)
      File.write(File.join(local, "generator.json"), JSON.pretty_generate(generator.merge("connections" => shares[i], "start_unix" => start)) + "\n")
    end
  end
  threads.each(&:join)
  loads = list_of_generators.each_index.map { |i| JSON.parse(File.read(File.join(run_dir, "generators", "gen#{i + 1}", "load.json"))) }
  File.write(File.join(run_dir, "load.json"), JSON.pretty_generate(combine_generator_loads(loads)) + "\n")
  if http2?(cell) # every generator's own h2load report, one after another
    File.write(File.join(run_dir, "h2load.txt"), list_of_generators.each_index.map { |i| "== gen#{i + 1}\n" + File.read(File.join(run_dir, "generators", "gen#{i + 1}", "h2load.txt")) }.join("\n"))
  end
  first_capture = File.join(run_dir, "generators", "gen1", "tls_handshakes.pcap")
  FileUtils.cp(first_capture, File.join(run_dir, "tls_handshakes.pcap")) if File.exist?(first_capture)
end

# The load command as environment.json records it.
def load_command(cell, seconds, output, keepalive: true)
  http2?(cell) ? h2load_command(cell, seconds, output.sub(/load\.json\z/, "h2load.txt"), "/tmp/h2load-<run>.log") : oha_command(cell, seconds, output, keepalive: keepalive)
end

def completed_requests(load)
  load.fetch("statusCodeDistribution", {}).values.sum
end

# Samples this load generator's own CPU each second, to prove it was not the bottleneck.
def sample_loadgen_cpu(path, stop)
  Thread.new do
    File.open(path, "w") do |f|
      f.puts "unix_s\tuser\tnice\tsystem\tidle\tiowait\tirq\tsoftirq\tsteal"
      until stop[:now]
        f.puts ([Time.now.to_f.round(3)] + File.foreach("/proc/stat").first.split[1, 8]).join("\t")
        f.flush
        sleep 1
      end
    end
  end
end

# CPU per request. The main process's utime+stime (AC0-AC5's method) and, for every unit of the
# server, its cgroup's usage_usec, which includes every process in the unit, exited ones too.
# For an AC6 cell the headline figure is the whole tree's (every unit summed).
def cpu_json(pre, post, requests, cell)
  ticks = (post["utime_ticks"] + post["stime_ticks"]) - (pre["utime_ticks"] + pre["stime_ticks"])
  seconds = ticks.to_f / pre["clk_tck"]
  per_request = ->(usec) { requests.zero? || usec.nil? ? nil : (usec.to_f / requests).round(3) }
  units = post.fetch("units", {}).to_h do |unit, after|
    before = pre.fetch("units", {})[unit] || {}
    delta = ->(key) { after[key] && before[key] ? after[key] - before[key] : nil }
    [unit, {"cpu_usage_usec" => delta.("cpu_usage_usec"), "cpu_user_usec" => delta.("cpu_user_usec"), "cpu_system_usec" => delta.("cpu_system_usec"),
            "cpu_microseconds_per_request" => per_request.(delta.("cpu_usage_usec")), "main_pid_before" => before["main_pid"], "main_pid_after" => after["main_pid"],
            "processes_after" => after["processes"].map { |p| "#{p["comm"]}(#{p["pid"]})" }}]
  end
  tree_usec = units.values.map { |u| u["cpu_usage_usec"] }
  tree_usec = tree_usec.empty? || tree_usec.include?(nil) ? nil : tree_usec.sum
  main = requests.zero? ? nil : (seconds * 1_000_000 / requests).round(3)
  record = {"method" => "/proc/<pid>/stat utime+stime delta divided by completed requests",
            "clk_tck" => pre["clk_tck"], "utime_ticks" => post["utime_ticks"] - pre["utime_ticks"],
            "stime_ticks" => post["stime_ticks"] - pre["stime_ticks"], "cpu_seconds" => seconds,
            "wall_seconds" => post["time"] - pre["time"], "completed_requests" => requests,
            "cpu_microseconds_per_request" => main,
            "main_process_cpu_microseconds_per_request" => main,
            "units" => units, "tree_cpu_usage_usec" => tree_usec, "tree_cpu_microseconds_per_request" => per_request.(tree_usec)}
  if framework_cell?(cell)
    record["method"] = "the cgroup usage_usec delta of every unit of the server (#{server_units(cell).join(" + ")}: every process in each, exited ones included), summed, divided by completed requests; main_process_cpu_microseconds_per_request is the main process's /proc/<pid>/stat utime+stime alone"
    record["cpu_microseconds_per_request"] = record["tree_cpu_microseconds_per_request"]
  end
  record
end

def wire_json(pre, post, lg_pre, lg_post, requests)
  delta = ->(a, b, k) { b[k] - a[k] }
  per = ->(v) { requests.zero? ? nil : (v.to_f / requests).round(2) }
  target_counters = %w[rx_bytes tx_bytes rx_packets tx_packets].to_h { |k| [k, delta.(pre["net"], post["net"], k)] }
  loadgen_counters = %w[rx_bytes tx_bytes rx_packets tx_packets].to_h { |k| [k, delta.(lg_pre, lg_post, k)] }
  {"method" => "interface statistics deltas over the measured window (includes the snapshot ssh traffic, a few kilobytes)",
   "completed_requests" => requests, "target_interface" => TARGET_INTERFACE, "loadgen_interface" => LOADGEN_INTERFACE,
   "target" => target_counters, "loadgen" => loadgen_counters,
   "per_request" => {"target_rx_bytes" => per.(target_counters["rx_bytes"]), "target_tx_bytes" => per.(target_counters["tx_bytes"]),
                     "target_rx_packets" => per.(target_counters["rx_packets"]), "target_tx_packets" => per.(target_counters["tx_packets"])}}
end

def alloc_json(pre, post, requests)
  unless pre["gc"] && post["gc"]
    return {"method" => "n/a: allocation per request is read from the Crystal workload server's collector statistics hook; other servers have none",
            "bytes_per_request" => nil, "completed_requests" => requests}
  end
  bytes = post["gc"]["total_bytes"] - pre["gc"]["total_bytes"]
  {"method" => "GC.stats total_bytes delta divided by completed requests (includes the sampler's once-a-second stats lines)",
   "total_bytes_delta" => bytes, "collections" => post["gc"]["gc_no"] - pre["gc"]["gc_no"], "completed_requests" => requests,
   "bytes_per_request" => requests.zero? ? nil : (bytes.to_f / requests).round(1),
   "heap_size_before" => pre["gc"]["heap_size"], "heap_size_after" => post["gc"]["heap_size"],
   "slot_miss_delta" => post["gc"]["slot_miss"] && pre["gc"]["slot_miss"] ? post["gc"]["slot_miss"] - pre["gc"]["slot_miss"] : nil}
end

# Memory per busy connection from the whole process tree's Pss (tree.tsv "tree" lines): the
# steady median and the peak during the run, each minus the tree's Pss at 0 connections just
# before the run, divided by the connections.
def tree_pss_json(pre, tree_path, connections)
  rows = File.readlines(tree_path).drop(1).map { |l| l.chomp.split("\t") }
  tree = rows.select { |r| r[1] == "tree" }.map { |r| [r[0].to_f, r[4].to_i] }
  units = rows.reject { |r| r[1] == "tree" }.group_by { |r| r[1] }.to_h do |unit, list|
    pss = list.map { |r| r[4].to_i }
    [unit, {"pss_kb_peak" => pss.max, "pss_kb_median" => pss.sort[pss.size / 2], "processes_max" => list.map { |r| r[2].to_i }.max}]
  end
  steady = tree.drop(5).map(&:last).sort
  at_zero = pre.dig("tree", "pss_kb")
  median = steady.empty? ? nil : steady[steady.size / 2]
  peak = tree.map(&:last).max
  per = ->(kb) { kb && at_zero ? ((kb - at_zero) * 1024.0 / connections).round : nil }
  {"method" => "Pss summed over every process of every unit of the server (tree.tsv), minus the sum at 0 open connections just before the run, divided by connections",
   "connections" => connections, "tree_pss_kb_at_0" => at_zero, "tree_pss_kb_steady_median" => median, "tree_pss_kb_peak" => peak,
   "tree_pss_bytes_per_connection_steady" => per.(median), "tree_pss_bytes_per_connection_peak" => per.(peak), "units" => units}
end

def per_connection_json(pre, smaps_path, sockstat_path, connections, tree_path = nil)
  rows = File.readlines(smaps_path).drop(1).map { |l| l.split("\t").map(&:to_f) }
  steady = rows.drop(5) # skip the first five seconds while connections open
  rss = steady.map { |r| r[1] }.sort
  median_rss = rss.empty? ? nil : rss[rss.size / 2]
  socks = File.readlines(sockstat_path).drop(1).map { |l| l.split("\t").map(&:to_f) }.drop(5)
  mem_pages = socks.map { |r| r[5] }.sort
  median_pages = mem_pages.empty? ? nil : mem_pages[mem_pages.size / 2]
  # nil when the server process was gone at either end (a server killed during the run).
  process = median_rss && pre["smaps_kb"]["rss"] && ((median_rss - pre["smaps_kb"]["rss"]) * 1024 / connections).round
  kernel = median_pages && pre.dig("sockstat", "mem_pages") && ((median_pages - pre["sockstat"]["mem_pages"]) * 4096 / connections).round
  {"kind" => "active", "connections" => connections,
   "method" => "(steady median during the run minus the value at 0 open connections just before it) / connections; the idle cells are the measurement of record",
   "process_rss_kb_at_0" => pre["smaps_kb"]["rss"], "process_rss_kb_steady_median" => median_rss,
   "process_bytes_per_connection" => process,
   "kernel_tcp_mem_pages_at_0" => pre["sockstat"]["mem_pages"], "kernel_tcp_mem_pages_steady_median" => median_pages,
   "kernel_bytes_per_connection" => kernel}.merge(tree_path && File.exist?(tree_path) ? {"process_tree" => tree_pss_json(pre, tree_path, connections)} : {})
end

def gc_window(start_ms, finish_ms, path)
  header = "unix_ms\theap_size\tfree_bytes\tunmapped_bytes\tbytes_since_gc\ttotal_bytes\tgc_no\tslot_miss (AC12 servers only)\n"
  if start_ms.nil? || finish_ms.nil?
    File.write(path, header + "# n/a: only the Crystal workload server writes collector statistics\n")
    return
  end
  lines = on_target("cat #{GC_FILE}").lines.select do |l|
    ms = l.to_i
    ms >= start_ms && ms <= finish_ms
  end
  File.write(path, header + lines.join)
end

# The sampler follows the main process PID; for every unit of the cell's server it also sums
# the unit's processes into tree.tsv. AC6 cells put the tree sums in smaps.tsv as well.
def start_sampler(pid, sampler_dir, cell)
  units = server_units(cell).map { |unit| "#{unit}=/sys/fs/cgroup$(systemctl show -p ControlGroup --value #{unit})" }
  on_target("rm -rf #{sampler_dir}; nohup /opt/amber-bench/harness/remote/target_sampler.sh #{pid} #{sampler_dir} " \
            "#{workload_binary?(cell) ? "yes" : "no"} #{framework_cell?(cell) ? "yes" : "no"} #{units.join(" ")} >/dev/null 2>&1 & echo $! > #{sampler_dir}.pid")
end

# Stop by pid file: pkill -f would also match the remote shell running it, whose command line holds the pattern.
def stop_sampler(sampler_dir)
  on_target("kill $(cat #{sampler_dir}.pid) 2>/dev/null; rm -f #{sampler_dir}.pid; true")
end

def fetch_sampler_files(sampler_dir, run_dir)
  %w[smaps.tsv proc_stat.tsv sockstat.tsv tree.tsv].each { |f| run!(*SCP, "root@#{TARGET}:#{sampler_dir}/#{f}", File.join(run_dir, f)) }
end

# TLS proof for a T1 server, once per server variant and pair: what openssl's client negotiates,
# that TLS 1.2 is refused, and a full-length capture of real handshakes from oha (the analysis
# reads the version, cipher suite and key-exchange group from each ServerHello).
def tls_proof(cell, run_dir)
  alpn = http2?(cell) ? " -alpn h2,http/1.1" : ""
  probe = +"$ #{OPENSSL} s_client -connect #{TARGET}:#{PORT} -tls1_3#{alpn} -brief\n"
  probe << Open3.capture2e("bash", "-c", "echo | timeout 10 #{OPENSSL} s_client -connect #{TARGET}:#{PORT} -tls1_3#{alpn} -brief 2>&1").first
  probe << "\n$ #{OPENSSL} s_client -connect #{TARGET}:#{PORT} -tls1_2 -brief (must fail)\n"
  out, status = Open3.capture2e("bash", "-c", "echo | timeout 10 #{OPENSSL} s_client -connect #{TARGET}:#{PORT} -tls1_2 -brief 2>&1")
  probe << out << "exit status #{status.exitstatus} (#{status.success? ? "ACCEPTED: TLS 1.2 must be refused" : "refused, as required"})\n"
  File.write(File.join(run_dir, "tls_probe.txt"), probe)
end

# The HTTP/2 SETTINGS the server advertises and every header of the cell's reply, as nghttp's
# verbose frame log shows them (once per server variant and pair; AC3 HEADERS.md).
def http2_probe(cell, run_dir)
  spec = PAYLOAD_REQUESTS.fetch(cell["payload"])
  url = "#{tls?(cell) ? "https" : "http"}://#{TARGET}:#{PORT}#{spec["path"]}"
  cmd = [File.join(H2TOOLS, "nghttp"), "-nv"]
  cmd += ["-d", File.join(PAYLOADS, spec["body"]), "-H", "content-type: #{spec["type"]}"] if spec["body"]
  cmd << url
  out, status = Open3.capture2e("timeout", "20", *cmd)
  File.write(File.join(run_dir, "http2_probe.txt"), "$ #{cmd.join(" ")}\n#{out}exit status #{status.exitstatus}\n")
end

# Captures the start of a measured run on the load generator, both directions, full length: the
# TCP and TLS handshakes of every connection the load tool opens, which analyze.rb decodes for
# the negotiated group and cipher and the handshake's bytes each way. Returns the thread.
def capture_connection_setup(path)
  Thread.new do
    system("timeout", "4", "tcpdump", "-q", "-i", LOADGEN_INTERFACE, "-s", "0", "-c", "6000", "-w", path,
           "host", TARGET, "and", "tcp", "port", PORT.to_s, out: File::NULL, err: File::NULL)
  end
end

# A full TLS 1.3 handshake per connection with one GET, CONFIG full_handshake_clients clients at
# once, for the handshake seconds: `openssl s_time -new` for HTTP/1.1 (T1), run_full_handshakes
# (ALPN h2, preface, SETTINGS, one GET on stream 1) for HTTP/2 (T2). Writes cpu.json, each
# client's output, and on the variant's first run a capture of the handshakes.
def full_handshake_run(cell, run_dir, first_of_variant)
  full_dir = File.join(run_dir, "full_handshake")
  FileUtils.mkdir_p(full_dir)
  seconds = CONFIG.fetch("handshake_seconds")
  clients = CONFIG.fetch("full_handshake_clients", 16)
  full_pre = target_snapshot(cell)
  full_capture = nil
  if first_of_variant
    full_capture = Thread.new do
      sleep 2
      system("timeout", "2", "tcpdump", "-q", "-i", LOADGEN_INTERFACE, "-s", "0", "-c", "400", "-w", File.join(full_dir, "tls_handshakes.pcap"),
             "host", TARGET, "and", "tcp", "port", PORT.to_s, out: File::NULL, err: File::NULL)
    end
  end
  command = if http2?(cell)
              "#{File.join(H2TOOLS, "run_full_handshakes")} --host=#{TARGET} --port=#{PORT} --path=#{PAYLOAD_REQUESTS["P0"]["path"]} --seconds=#{seconds} --groups='#{CONFIG.fetch("h2load_groups")}'"
            else
              "#{OPENSSL} s_time -connect #{TARGET}:#{PORT} -new -time #{seconds} -www #{PAYLOAD_REQUESTS["P0"]["path"]}"
            end
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  threads = (1..clients).map { |i| Thread.new { Open3.capture2e("bash", "-c", "#{command} > #{full_dir}/client-#{i}.txt 2>&1") } }
  threads.each(&:join)
  wall_seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started # every client, start to last exit
  full_capture&.join
  full_post = target_snapshot(cell)
  outputs = (1..clients).map { |i| File.read(File.join(full_dir, "client-#{i}.txt")) }
  connections = outputs.sum { |text| (text[/(\d+) connections in [\d.]+s/, 1] || text[/CONNECTIONS (\d+)/, 1]).to_i }
  failures = outputs.sum { |text| text[/FAILURES (\d+)/, 1].to_i }
  File.write(File.join(full_dir, "cpu.json"), JSON.pretty_generate(cpu_json(full_pre, full_post, connections, cell).merge(
    "method" => "server utime+stime delta divided by full TLS 1.3 handshakes (each with one GET), from #{clients} concurrent `#{command}`",
    "connections_per_second" => (connections / wall_seconds).round(1), "clients_wall_seconds" => wall_seconds.round(2), "clients" => clients,
    "client_failures" => failures, "command" => command, "transport" => cell["transport"])) + "\n")
end

# FIRST_OF_VARIANT: the first run of this server variant and transport on this pair (TLS probe,
# HTTP/2 probe, handshake captures). CAPTURES_SETUP: the cell's first run on this pair, whose
# connection setup is captured, so every TLS cell has its own proof of the negotiated group.
def measured_run(cell, run_dir, first_of_variant, captures_setup = first_of_variant)
  FileUtils.mkdir_p(run_dir)
  seconds = cell.fetch("measured_seconds", CONFIG.fetch("measured_seconds"))
  File.write(File.join(run_dir, "slab.txt"), "== before\n" + slab_text)
  pre = target_snapshot(cell)
  sampler_dir = "/tmp/sampler-#{File.basename(run_dir)}"
  start_sampler(pre["pid"], sampler_dir, cell)
  stop = {now: false}
  cpu_thread = sample_loadgen_cpu(File.join(run_dir, "loadgen_proc_stat.tsv"), stop)
  pcap_thread = Thread.new do
    sleep 20
    system("timeout", "2", "tcpdump", "-q", "-i", LOADGEN_INTERFACE, "-s", "128", "-w", File.join(run_dir, "sample.pcap"),
           "host", TARGET, "and", "port", PORT.to_s, out: File::NULL, err: File::NULL)
  end
  split = cell["split_generators"]
  setup_capture = tls?(cell) && captures_setup && !split ? capture_connection_setup(File.join(run_dir, "tls_handshakes.pcap")) : nil
  sleep 0.5 if setup_capture # tcpdump is listening before the first connection opens
  lg_pre = loadgen_net
  if split
    run_split_load(cell, seconds, run_dir, captures_setup)
  else
    run_load(cell, seconds, File.join(run_dir, "load.json"))
  end
  lg_post = loadgen_net
  setup_capture&.join
  post = target_snapshot(cell)
  stop[:now] = true
  [cpu_thread, pcap_thread].each(&:join)
  stop_sampler(sampler_dir)
  File.open(File.join(run_dir, "slab.txt"), "a") { |f| f.puts "== after", slab_text }
  fetch_sampler_files(sampler_dir, run_dir)
  gc_window(pre.dig("gc", "unix_ms"), post.dig("gc", "unix_ms"), File.join(run_dir, "gc.tsv"))
  load = JSON.parse(File.read(File.join(run_dir, "load.json")))
  requests = completed_requests(load)
  write = ->(name, data) { File.write(File.join(run_dir, name), JSON.pretty_generate(data) + "\n") }
  write.("cpu.json", cpu_json(pre, post, requests, cell))
  write.("alloc.json", alloc_json(pre, post, requests))
  write.("wire.json", wire_json(pre, post, lg_pre, lg_post, requests))
  write.("per_connection.json", per_connection_json(pre, File.join(run_dir, "smaps.tsv"), File.join(run_dir, "sockstat.tsv"), cell["connections"], File.join(run_dir, "tree.tsv")))
  write.("snapshots.json", {"before" => pre, "after" => post})

  # A new connection per request (keep-alive off): at T0 the plain-TCP floor, at T1 a full
  # TLS 1.3 handshake per request (PLAN section 4, "TLS handshake cost"). Soak runs skip it.
  # HTTP/2 cells have no new-connection run (h2load has no keep-alive-off mode); their handshake
  # cost is the full-handshake run below, with ALPN h2.
  unless cell["kind"] == "soak" || http2?(cell)
    hs_dir = File.join(run_dir, "handshake")
    FileUtils.mkdir_p(hs_dir)
    hs_pre = target_snapshot(cell)
    capture = nil
    if tls?(cell) && first_of_variant
      capture = Thread.new do
        sleep 2
        system("timeout", "2", "tcpdump", "-q", "-i", LOADGEN_INTERFACE, "-s", "0", "-c", "400", "-w", File.join(hs_dir, "tls_handshakes.pcap"),
               "host", TARGET, "and", "tcp", "port", PORT.to_s, out: File::NULL, err: File::NULL)
      end
    end
    run!(*oha_command(cell, CONFIG.fetch("handshake_seconds"), File.join(hs_dir, "load.json"), keepalive: false))
    capture&.join
    hs_post = target_snapshot(cell)
    hs_load = JSON.parse(File.read(File.join(hs_dir, "load.json")))
    File.write(File.join(hs_dir, "cpu.json"), JSON.pretty_generate(cpu_json(hs_pre, hs_post, completed_requests(hs_load), cell).merge("keepalive" => false, "transport" => cell["transport"])) + "\n")
  end
  # A full handshake, with the certificate and its signature, on the P0 cells: oha's TLS client
  # resumes sessions (most ServerHellos in handshake/tls_handshakes.pcap carry pre_shared_key;
  # analyze.rb counts the share), so the new-connection run measures mostly resumed handshakes.
  # A cells file may turn these off ("full_handshake_runs": false, AC12) when handshakes are not what it measures.
  full_handshake_run(cell, run_dir, first_of_variant) if tls?(cell) && cell["payload"] == "P0" && cell["kind"] != "soak" && CONFIG.fetch("full_handshake_runs", true)
  tls_proof(cell, run_dir) if tls?(cell) && first_of_variant
  http2_probe(cell, run_dir) if http2?(cell) && first_of_variant

  env = CONFIG.fetch("environment").merge(
    "cell" => cell, "run_dir" => run_dir, "server_pid" => pre["pid"], "server_arguments" => server_arguments(cell),
    "measured_window_utc" => [Time.at(pre["time"]).utc.iso8601(3), Time.at(post["time"]).utc.iso8601(3)],
    "server_units" => server_units(cell), "server_start" => $server_start, "framework" => framework_record(cell),
    "process_tree_before" => pre["units"], "process_tree_after" => post["units"],
    "measured_seconds" => seconds, "load_tool" => http2?(cell) ? "h2load" : "oha",
    "oha_command" => http2?(cell) ? nil : oha_command(cell, seconds, "load.json"),
    "h2load_command" => http2?(cell) ? load_command(cell, seconds, "load.json") : nil,
    "handshake_command" => cell["kind"] == "soak" || http2?(cell) ? nil : oha_command(cell, CONFIG.fetch("handshake_seconds"), "handshake/load.json", keepalive: false))
  write.("environment.json", env)
  log "#{cell["name"]} #{File.basename(run_dir)} rps=#{load.dig("summary", "requestsPerSec").round} requests=#{requests} statuses=#{load["statusCodeDistribution"]} errors=#{load["errorDistribution"]}"
end

# The workload server's arguments. Behind Caddy it serves plain HTTP/1.1 on loopback.
def server_arguments(cell)
  table = ROUTE_TABLES.fetch(cell["routes"])
  base = CONFIG.fetch("server_arguments")
  if caddy_front?(cell)
    base = base.map { |a| a.start_with?("--host=") ? "--host=127.0.0.1" : a.start_with?("--port=") ? "--port=#{UPSTREAM_PORT}" : a }
  end
  arguments = base + ["--filler-routes=#{table["filler"]}", "--shadowed-routes=#{table["shadowed"]}"] +
              (tls?(cell) && !caddy_front?(cell) ? CONFIG.fetch("tls_arguments") : [])
  # AC3: Amber's HTTP/2 server with the session's max_concurrent_streams per connection (256 by default here; Amber's own default is 100), the cell's groups and
  # HPACK table, and the trimmed health-check reply.
  arguments += ["--http2", "--max-concurrent-streams=#{CONFIG.fetch("max_concurrent_streams")}"] if cell["http2_server"]
  arguments << "--tls-groups=#{cell["tls_groups"].join(",")}" if cell["tls_groups"] && tls?(cell)
  arguments << "--hpack-table-size=#{cell["hpack_table_size"]}" if cell["hpack_table_size"]
  arguments << "--trim-response-headers" if cell["trim_response_headers"]
  arguments << "--memory-census=#{CENSUS_FILE}" if cell["census"]
  arguments
end

# What the cell's framework is, for environment.json: framework.json, build.json and the
# tarball's sha256 (frameworks run from a tarball), or the workload binary (the amber rows).
def framework_record(cell)
  return nil unless framework_cell?(cell)
  record = {"name" => cell["framework"], "front" => cell["front"]}
  record["tarball"] = CONFIG.fetch("frameworks").fetch(cell["framework"]) unless workload_binary?(cell)
  record["caddy"] = CONFIG.fetch("frameworks").fetch("caddy") if caddy_front?(cell)
  record
end

# The environment a framework's run.sh reads (frameworks/INTERFACE in the vault, AC6).
def framework_environment(cell)
  if caddy_front?(cell)
    {"PORT" => UPSTREAM_PORT, "MODE" => "plain", "BIND" => "127.0.0.1", "TLS_CERT" => TLS_CERT, "TLS_KEY" => TLS_KEY}
  else
    {"PORT" => PORT, "MODE" => tls?(cell) ? "tls" : "plain", "BIND" => TARGET, "TLS_CERT" => TLS_CERT, "TLS_KEY" => TLS_KEY}
  end
end

def systemd_run(unit, run_dir, environment, command)
  setenv = {"HOME" => "/root", "LANG" => "C.UTF-8"}.merge(environment).map { |k, v| "--setenv=#{k}=#{v}" }.join(" ")
  "systemctl stop #{unit} 2>/dev/null; systemctl reset-failed #{unit} 2>/dev/null; " \
    "systemd-run --unit=#{unit} --property=LimitNOFILE=200000 --property=WorkingDirectory=#{run_dir} #{setenv} #{command} >/dev/null"
end

# Waits until PORT listens; gives up early once UNIT is no longer active (a server that died at start).
def wait_listening(port, seconds, unit = SERVER_UNIT)
  "for i in $(seq 1 #{seconds * 4}); do ss -Hltn '( sport = :#{port} )' | grep -q . && break; systemctl is-active -q #{unit} || [ $i -lt 8 ] || break; sleep 0.25; done; ss -Hltn '( sport = :#{port} )' | grep -q ."
end

# Runs one labeled server binary as the transient unit UNIT on the target (stopping whatever
# that unit ran before), waits until it listens, records how long that took and its memory
# at rest, and returns its pid. A framework cell that is not a workload binary runs its
# tarball's run.sh instead; in the Caddy row the server listens on loopback and Caddy, the
# unit amber-bench-front, terminates TLS on PORT in front of it.
def start_server(unit, binary_file, cell)
  started = Time.now
  # Every other server unit stops first, so nothing else holds PORT (the profiling unit included).
  others = [SERVER_UNIT, FRONT_UNIT, "amber-bench-profile"] - [unit]
  stop_front = others.map { |other| "systemctl stop #{other} 2>/dev/null; systemctl reset-failed #{other} 2>/dev/null; " }.join
  listen_port = caddy_front?(cell) ? UPSTREAM_PORT : PORT
  if workload_binary?(cell)
    arguments = server_arguments(cell).join(" ")
    # A cell's "server_env" sets the server process's environment (AC9: GC_INITIAL_HEAP_SIZE).
    setenv = cell.fetch("server_env", {}).map { |key, value| Shellwords.escape("--setenv=#{key}=#{value}") }.join(" ")
    command = "/opt/amber-bench/bin/#{binary_file} #{arguments}"
    on_target("#{stop_front}systemctl stop #{unit} 2>/dev/null; systemctl reset-failed #{unit} 2>/dev/null; rm -f #{GC_FILE} #{CENSUS_FILE} #{CENSUS_FILE}.label; " \
              "systemd-run --unit=#{unit} --property=LimitNOFILE=200000 #{setenv} #{command} >/dev/null; " \
              "#{wait_listening(listen_port, 60, unit)} || true")
  else
    framework = CONFIG.fetch("frameworks").fetch(cell["framework"])
    # A cell's "server_env" adds to run.sh's environment (AC6: an AMBER_SERVER_* override, recorded per run).
    environment = framework_environment(cell).merge(cell.fetch("server_env", {}))
    command = "/bin/bash #{framework["run_dir"]}/run.sh"
    arguments = environment.map { |k, v| "#{k}=#{v}" }.join(" ")
    on_target("#{stop_front}#{systemd_run(unit, framework["run_dir"], environment, command)}; #{wait_listening(listen_port, 120, unit)} || " \
              "{ journalctl -u #{unit} --no-pager -o cat | tail -40 >&2; exit 1; }")
  end
  if caddy_front?(cell)
    caddy = CONFIG.fetch("frameworks").fetch("caddy")
    front_env = {"PORT" => PORT, "UPSTREAM_PORT" => UPSTREAM_PORT, "TLS_CERT" => TLS_CERT, "TLS_KEY" => TLS_KEY, "BIND" => TARGET}
    on_target("#{systemd_run(FRONT_UNIT, caddy["run_dir"], front_env, "/bin/bash #{caddy["run_dir"]}/run.sh")}; #{wait_listening(PORT, 60, FRONT_UNIT)} || " \
              "{ journalctl -u #{FRONT_UNIT} --no-pager -o cat | tail -40 >&2; exit 1; }")
    arguments += " | front: caddy #{front_env.map { |k, v| "#{k}=#{v}" }.join(" ")}"
  end
  listening_seconds = (Time.now - started).round(2)
  pid = on_target("systemctl show -p MainPID --value #{unit}").strip.to_i
  raise "#{binary_file} did not start" if pid.zero?
  rest = on_target("sleep 1; awk '/^(Rss|Anonymous):/ {print $1 $2}' /proc/#{pid}/smaps_rollup; journalctl -u #{unit} --no-pager -o cat | grep READY | tail -1")
  tree = begin
    target_snapshot(cell)["tree"]
  rescue => e
    {"error" => e.message[0, 200]}
  end
  $server_start = {"unit" => unit, "binary" => binary_file, "variant" => variant(cell), "command" => command, "arguments" => arguments, "pid" => pid,
                   "seconds_until_listening_including_ssh" => listening_seconds, "at_rest" => rest.strip,
                   "tree_at_rest" => tree, "at" => Time.now.utc.iso8601}
  File.open(File.join(OUT, "server_starts-pair#{CONFIG["pair"]}.jsonl"), "a") { |f| f.puts JSON.generate($server_start) }
  pid
end

# The server process a cell needs: its binary and every server argument, so T1 and T2 cells with
# the same settings share one process (AC3), and any setting change starts a new one.
def variant(cell)
  return [cell["framework"], cell["front"], cell["binary"], cell["transport"], cell["routes"], cell["env_tag"]].compact.join("/") if framework_cell?(cell)
  ([cell["binary"]] + server_arguments(cell) + [cell["env_tag"]].compact).join(" ")
end

# What is proven once per pair: each transport on each server variant (TLS probe, captures).
def proof_variant(cell)
  "#{variant(cell)} #{cell["transport"]}"
end

$serving = nil
$smoked = {}

# frameworks/smoke.rb against a framework's server, once per variant and pair, before its
# first measured run: P0 and P1 byte for byte as Amber's, a bad P1 gets 422, TLS 1.2 refused,
# TLS 1.3 with AES-128-GCM and X25519. The output is kept; a failed smoke stops nothing.
def smoke(cell)
  return unless framework_cell?(cell) && cell["kind"] != "idle" && File.exist?(SMOKE)
  return if $smoked[variant(cell)]
  $smoked[variant(cell)] = true
  dir = File.join(OUT, "smoke")
  FileUtils.mkdir_p(dir)
  name = "#{variant(cell).tr("/", "_")}-pair#{CONFIG["pair"]}"
  command = ["ruby", SMOKE, "--host", TARGET, "--port", PORT.to_s, "--scheme", tls?(cell) ? "https" : "http", "--name", variant(cell),
             "--json-out", File.join(dir, "#{name}.json")]
  out, status = Open3.capture2e("timeout", "180", *command)
  File.write(File.join(dir, "#{name}.txt"), "$ #{command.join(" ")}\n#{out}\nexit status #{status.exitstatus}\n")
  log "smoke #{variant(cell)}: exit #{status.exitstatus}"
end

# Makes the measured service run CELL's variant (binary, transport, route table); after a
# switch, or when FRESH asks for a new process, it warms the new process before any measured
# run (the warmup output is kept, not analyzed). Returns true when it started a new process.
# True when every unit of CELL's server is still running. A server can die between runs (killed
# for running out of memory, for one); serve then records the death and starts it again.
def server_alive?(cell)
  on_target(server_units(cell).map { |unit| "systemctl is-active -q #{unit}" }.join(" && ") + " && echo alive || echo dead").strip == "alive"
end

def record_server_death(cell)
  journal = on_target(server_units(cell).map { |unit| "systemctl show #{unit} --property=Id,ActiveState,Result,ExecMainStatus; journalctl -u #{unit} --no-pager -o short-precise | tail -15" }.join("; ") +
                      "; dmesg | grep -iE 'out of memory|oom-kill' | tail -4")
  File.open(File.join(OUT, "server_deaths-pair#{CONFIG["pair"]}.jsonl"), "a") do |f|
    f.puts JSON.generate({"variant" => variant(cell), "noticed_before" => cell["name"], "at" => Time.now.utc.iso8601, "journal" => journal})
  end
  log "#{variant(cell)} was no longer running before #{cell["name"]}; restarting it (server_deaths-pair#{CONFIG["pair"]}.jsonl)"
end

def serve(cell, fresh: false)
  if $serving == variant(cell) && !fresh
    return false if server_alive?(cell)
    record_server_death(cell)
  end
  if $serving
    on_target("systemctl show #{SERVER_UNIT} #{FRONT_UNIT} --property=Id,ActiveState,MainPID,CPUUsageNSec,MemoryCurrent,MemoryPeak,TasksCurrent >> /tmp/accounting-measured.txt; echo >> /tmp/accounting-measured.txt")
  end
  $serving = nil
  pid = start_server(SERVER_UNIT, "schema_contract_http_server-#{cell["binary"]}", cell)
  $serving = variant(cell)
  smoke(cell)
  warm = cell["kind"] == "idle" ? cell.merge("payload" => "P0", "connections" => 16, "streams" => 1) : cell
  log "serving #{$serving} (pid #{pid}); warmup #{cell["name"]}"
  run_load(warm, CONFIG.fetch("warmup_seconds"), File.join(OUT, "warmup-#{cell["name"]}-#{Time.now.to_i}.json"))
  true
end

# AC10: asks the server for a memory census labeled LABEL (it collects garbage first, so take
# the memory snapshot before this) and waits up to 60 s for its line.
def take_census(label)
  on_target("n=$(cat #{CENSUS_FILE} 2>/dev/null | wc -l); echo '#{label}' > #{CENSUS_FILE}.label; " \
            "kill -USR2 $(systemctl show -p MainPID --value amber-bench); " \
            "for i in $(seq 1 240); do [ $(cat #{CENSUS_FILE} 2>/dev/null | wc -l) -gt $n ] && break; sleep 0.25; done")
end

# AC10 (AC1 finding): waits until the target's MemAvailable moves less than 512 kB over 10 s (at
# most 120 s), so level 0 is read from a settled machine. Returns the readings it waited through.
def wait_for_settled_memory
  readings = []
  12.times do
    readings << on_target("awk '/^MemAvailable:/ {print $2}' /proc/meminfo").to_i
    break if readings.size >= 2 && (readings[-1] - readings[-2]).abs < 512
    sleep 10
  end
  readings
end

# The OpenSSL groups list the idle holder offers: the cell's own (AC10 names X25519, the group
# AC1's clients negotiated, which the stock OpenSSL 3.0 holder accepts), or with h2tools the
# session's h2load groups.
def holder_groups(cell)
  return nil unless tls?(cell)
  cell["holder_groups"] || (USES_H2TOOLS ? CONFIG.fetch("h2load_groups") : nil)
end

# Memory per held idle connection (PLAN section 4): a fresh server, warmed, settles; then the
# holder opens keep-alive connections (each finishes its handshake and one GET) in batches.
# Before approving each next batch the harness checks that the server is still the same process
# and that the target's MemAvailable is above IDLE_MEMORY_FLOOR_KB, so the target passes the
# floor by one batch at most. At each level the target's memory is read; process memory, kernel
# TCP buffers, kernel slab and the drop in MemAvailable are each divided by the connections held.
# Every reading is written to idle.json as it is taken, so a failure keeps what was measured.
def idle_cell(cell, dir)
  FileUtils.mkdir_p(dir)
  serve(cell, fresh: true)
  # AC12 settles longer ("idle_settle_seconds") so the request slots the warmup touched are
  # trimmed before the level-0 reading.
  sleep CONFIG.fetch("idle_settle_seconds", 10)
  levels = cell["idle_levels"] || CONFIG.fetch("idle_levels")
  memory_floor_kb = cell["memory_floor_kb"] || IDLE_MEMORY_FLOOR_KB
  pause = CONFIG.fetch("idle_pause_seconds")
  batch = CONFIG.fetch("idle_batch", 250)
  settle_readings = cell["census"] || cell["hold_seconds"] ? wait_for_settled_memory : []
  File.write(File.join(dir, "slab.txt"), "== level 0\n" + slab_text)
  base = target_snapshot(cell)
  take_census("level 0") if cell["census"]
  sampler_dir = "/tmp/sampler-#{cell["name"]}"
  start_sampler(base["pid"], sampler_dir, cell)
  stop = {now: false}
  cpu_thread = sample_loadgen_cpu(File.join(dir, "loadgen_proc_stat.tsv"), stop)
  status_path = "/tmp/idle-#{cell["name"]}.status"
  File.delete(status_path) if File.exist?(status_path)
  holder = "ulimit -n 200000; exec #{HOLDER} --host=#{TARGET} --port=#{PORT} " \
           "--path=#{PAYLOAD_REQUESTS["P0"]["path"]} --levels=#{levels.join(",")} --pause=#{pause} --batch=#{batch} " \
           "--status=#{status_path}#{tls?(cell) ? " --tls" : ""}#{http2?(cell) ? " --http2" : ""}" \
           "#{holder_groups(cell) ? " --groups='#{holder_groups(cell)}'" : ""}"
  File.write(File.join(dir, "environment.json"), JSON.pretty_generate(CONFIG.fetch("environment").merge(
    "cell" => cell, "run_dir" => dir, "server_pid" => base["pid"], "server_arguments" => server_arguments(cell), "holder_command" => holder)) + "\n")
  rows = [{"label" => "level 0", "held" => 0, "snapshot" => base}]
  result = {"memory_stop" => nil, "server_lost" => nil, "outcome" => "running", "settle_mem_available_kb" => settle_readings}
  write_idle_files(dir, rows, base, levels, pause, batch, result)
  holder_pid = Process.spawn("bash", "-c", holder, out: File.join(dir, "holder.log"), err: [:child, :out])
  holder_started = Time.now.to_f
  result["holder_started_unix"] = holder_started.round(3)
  result["server_env"] = cell.fetch("server_env", {})
  handled = 0
  deadline = Time.now + levels.max / 50 + levels.size * pause + 600 + cell.fetch("hold_seconds", 0)
  begin
    loop do
      raise "idle cell #{cell["name"]} passed its deadline" if Time.now > deadline
      raise "holder exited before it finished opening" if Process.wait(holder_pid, Process::WNOHANG)
      events = File.exist?(status_path) ? File.readlines(status_path).map(&:split) : []
      events.drop(handled).each do |event|
        handled += 1
        case event[0]
        when "BATCH"
          check = on_target("systemctl show -p MainPID --value amber-bench; awk '/^MemAvailable:/ {print $2}' /proc/meminfo").split.map(&:to_i)
          if check[0] != base["pid"]
            result["server_lost"] = {"held" => event[1].to_i, "main_pid_now" => check[0], "at" => Time.now.utc.iso8601}
            Process.kill("USR1", holder_pid)
            log "#{cell["name"]} server process #{base["pid"]} is gone at #{event[1]} connections (MainPID now #{check[0]})"
          elsif check[1] < memory_floor_kb
            result["memory_stop"] = {"held" => event[1].to_i, "mem_available_kb" => check[1], "at" => Time.now.utc.iso8601}
            Process.kill("USR1", holder_pid)
            log "#{cell["name"]} target MemAvailable #{check[1]} kB below #{memory_floor_kb} kB at #{event[1]} connections: stop opening"
          else
            Process.kill("USR2", holder_pid)
          end
        when "AT", "STOPPED"
          held = event[0] == "AT" ? event[2].to_i : event[1].to_i
          # AC12 reads after "idle_read_delay_seconds" (past the request slot trim interval).
          sleep CONFIG.fetch("idle_read_delay_seconds", [pause / 2, 15].min)
          snap = target_snapshot(cell)
          File.open(File.join(dir, "slab.txt"), "a") { |f| f.puts "== #{event[0]} #{event[1]}", slab_text }
          rows << {"label" => "#{event[0]} #{event[1]}", "held" => held, "snapshot" => snap, "seconds_since_holder_started" => (Time.now.to_f - holder_started).round(1)}
          take_census("#{event[0]} #{held}") if cell["census"]
          write_idle_files(dir, rows, base, levels, pause, batch, result)
          log "#{cell["name"]} #{event.first(3).join(" ")}: target established=#{snap["established"]} rss=#{snap["smaps_kb"]["rss"]} kB available=#{snap["meminfo_kb"]["MemAvailable"]} kB"
        end
      end
      break if events.any? { |e| e[0] == "HELD" } && handled == events.size
      sleep 0.2
    end
    hold_connections(cell, base["pid"], rows.last["held"], dir, result) if cell["hold_seconds"]
    result["outcome"] = "complete"
  rescue => e
    result["outcome"] = "failed: #{e.message[0, 300]}"
    raise
  ensure
    result["seconds_holder_held_connections"] = (Time.now.to_f - holder_started).round(1) if holder_started
    stop_holder(holder_pid)
    sleep 10
    begin
      rows << {"label" => "after close", "held" => 0, "snapshot" => target_snapshot(cell)}
    rescue => e
      log "#{cell["name"]} no after-close reading: #{e.message[0, 200]}"
    end
    write_idle_files(dir, rows, base, levels, pause, batch, result)
    stop[:now] = true
    cpu_thread.join
    begin
      stop_sampler(sampler_dir)
      fetch_sampler_files(sampler_dir, dir)
    rescue => e
      log "#{cell["name"]} sampler files not fetched: #{e.message[0, 200]}"
    end
    FileUtils.cp(status_path, File.join(dir, "holder.status")) if File.exist?(status_path)
    if cell["census"]
      begin
        run!(*SCP, "root@#{TARGET}:#{CENSUS_FILE}", File.join(dir, "census.jsonl"))
      rescue => e
        log "#{cell["name"]} census not fetched: #{e.message[0, 200]}"
      end
    end
    # The held connections are gone, but their memory may stay with the process: the next cell
    # starts a fresh server.
    $serving = nil
  end
  log "#{cell["name"]} idle cell done: #{rows.map { |r| "#{r["label"]}=#{r["held"]}" }.join(", ")}"
end

# AC10: keeps the held connections open for the cell's hold_seconds, reading the server's pid,
# Rss and the target's MemAvailable every 10 s into hold.tsv. The result records whether the
# same server process lasted the whole hold with every connection still established.
def hold_connections(cell, pid, held, dir, result)
  seconds = cell.fetch("hold_seconds")
  started = Time.now
  survived = true
  lowest_available = nil
  File.open(File.join(dir, "hold.tsv"), "w") do |file|
    file.puts "elapsed_s\tmain_pid\trss_kb\tmem_available_kb\testablished"
    while Time.now - started < seconds
      begin
        reading = on_target("p=$(systemctl show -p MainPID --value amber-bench); echo $p; " \
                            "awk '/^Rss:/ {print $2}' /proc/$p/smaps_rollup 2>/dev/null || echo 0; " \
                            "awk '/^MemAvailable:/ {print $2}' /proc/meminfo; ss -Htn state established '( sport = :#{PORT} )' | wc -l").split.map(&:to_i)
      rescue => e
        file.puts [(Time.now - started).round, "unreachable: #{e.message[0, 80].tr("\t\n", "  ")}"].join("\t")
        sleep 10
        next
      end
      reading = [reading[0], 0, reading[1], reading[2]] if reading.size == 3
      if reading[3] < held
        survived = false
        log "#{cell["name"]} only #{reading[3]} of #{held} held connections are established #{(Time.now - started).round} s into the hold"
      end
      file.puts [(Time.now - started).round, *reading].join("\t")
      file.flush
      lowest_available = [lowest_available, reading[2]].compact.min
      if reading[0] != pid
        survived = false
        log "#{cell["name"]} server #{pid} lost #{(Time.now - started).round} s into the #{seconds} s hold of #{held} connections"
        break
      end
      sleep 10
    end
  end
  journal = on_target("journalctl -u amber-bench --no-pager -o short-iso | tail -20")
  File.write(File.join(dir, "hold-journal.txt"), journal)
  result["hold"] = {"held" => held, "seconds_wanted" => seconds, "seconds_held" => (Time.now - started).round,
                    "survived" => survived, "lowest_mem_available_kb" => lowest_available}
  log "#{cell["name"]} hold of #{held} connections: #{survived ? "survived" : "LOST"} (lowest MemAvailable #{lowest_available} kB)"
end

# Asks the holder to close its connections and exit; kills it if it has not exited in 60 s.
def stop_holder(holder_pid)
  Process.kill("TERM", holder_pid)
  60.times do
    return if Process.wait(holder_pid, Process::WNOHANG)
    sleep 1
  end
  Process.kill("KILL", holder_pid)
  Process.wait(holder_pid)
  log "holder #{holder_pid} did not exit within 60 s of TERM and was killed"
rescue Errno::ESRCH, Errno::ECHILD
  nil
end

def write_idle_files(dir, rows, base, levels, pause, batch, result)
  per_level = rows.map do |row|
    snap = row["snapshot"]
    held = row["held"]
    per = ->(now_kb, base_kb) { held.zero? || now_kb.nil? || base_kb.nil? ? nil : ((now_kb - base_kb) * 1024.0 / held).round }
    # The same, divided by the connections the target holds (ss, established on PORT), for a
    # server that closes idle keep-alive connections on its own timeout while the client holds them.
    established = snap["established"].to_i
    per_established = ->(now_kb, base_kb) { established.zero? || held.zero? || now_kb.nil? || base_kb.nil? ? nil : ((now_kb - base_kb) * 1024.0 / established).round }
    {"label" => row["label"], "held_by_client" => held, "established_on_target" => snap["established"],
     # How long the oldest held connection had been open when this reading was taken (from the
     # holder start, so an upper bound): a server with a keep-alive timeout closes connections idle
     # longer than it, so the reading measures open idle connections only while this stays below it.
     "seconds_since_holder_started" => row["seconds_since_holder_started"],
     "process_rss_kb" => snap["smaps_kb"]["rss"], "process_anonymous_kb" => snap["smaps_kb"]["anonymous"],
     "kernel_tcp_mem_pages" => snap.dig("sockstat", "mem_pages"), "tcp_inuse" => snap.dig("sockstat", "inuse"),
     "meminfo_kb" => snap["meminfo_kb"], "gc" => snap["gc"],
     "process_tree" => snap["tree"], "process_tree_units" => snap["units"],
     "per_connection_bytes_by_established" => {
       "process_tree_pss" => per_established.(snap.dig("tree", "pss_kb"), base.dig("tree", "pss_kb")),
       "kernel_slab" => per_established.(snap["meminfo_kb"]["Slab"], base["meminfo_kb"]["Slab"]),
     },
     "per_connection_bytes" => {
       "process_tree_pss" => per.(snap.dig("tree", "pss_kb"), base.dig("tree", "pss_kb")),
       "process_tree_rss" => per.(snap.dig("tree", "rss_kb"), base.dig("tree", "rss_kb")),
       "process_rss" => per.(snap["smaps_kb"]["rss"], base["smaps_kb"]["rss"]),
       "process_anonymous" => per.(snap["smaps_kb"]["anonymous"], base["smaps_kb"]["anonymous"]),
       "kernel_tcp_buffers" => held.zero? ? nil : ((snap.dig("sockstat", "mem_pages") - base.dig("sockstat", "mem_pages")) * 4096.0 / held).round,
       "kernel_slab" => per.(snap["meminfo_kb"]["Slab"], base["meminfo_kb"]["Slab"]),
       "whole_machine_mem_available_drop" => held.zero? ? nil : ((base["meminfo_kb"]["MemAvailable"] - snap["meminfo_kb"]["MemAvailable"]) * 1024.0 / held).round,
     }}
  end
  File.write(File.join(dir, "idle.json"), JSON.pretty_generate({
    "method" => "fresh server, warmed with 15 s of P0 at 16 connections, settled #{CONFIG.fetch("idle_settle_seconds", 10)} s; the holder opens keep-alive connections in batches of #{batch}, each completes its handshake and one GET, then idles; the harness approves each next batch only while the server is the same process and the target's MemAvailable is above the floor; at each level the target is read after #{CONFIG.fetch("idle_read_delay_seconds", [pause / 2, 15].min)} s; per-connection bytes are (value at the level - value at level 0) / connections held",
    "levels" => levels, "pause_seconds" => pause, "batch" => batch, "memory_floor_kb" => IDLE_MEMORY_FLOOR_KB,
    "outcome" => result["outcome"], "memory_stop" => result["memory_stop"], "server_lost" => result["server_lost"],
    "hold" => result["hold"], "settle_mem_available_kb" => result["settle_mem_available_kb"],
    "holder_started_unix" => result["holder_started_unix"], "seconds_holder_held_connections" => result["seconds_holder_held_connections"],
    "server_env" => result["server_env"],
    "rows" => per_level}) + "\n")
  File.write(File.join(dir, "snapshots.json"), JSON.pretty_generate(rows) + "\n")
end

# After the measured runs, the target switches to each variant's frame-pointer build for profiling.
def start_profile_server(cell)
  on_target("systemctl show amber-bench --property=ActiveState,MainPID,CPUUsageNSec,MemoryCurrent,MemoryPeak,TasksCurrent >> /tmp/accounting-measured.txt; systemctl stop amber-bench 2>/dev/null; true")
  $serving = nil
  start_server("amber-bench-profile", "schema_contract_http_server-#{cell["binary"]}-profile", cell)
end

# A separate profiling run per cell: perf perturbs the 1-vCPU target, so measured runs stay clean.
def profile_run(cell, dir, pid)
  FileUtils.mkdir_p(dir)
  seconds = CONFIG.fetch("profile_seconds")
  load_thread = Thread.new { run_load(cell, seconds + 10, File.join(dir, "load.json")) }
  sleep 5
  on_target("perf record -F 99 -g -p #{pid} -o /tmp/perf.data -- sleep #{seconds} >/tmp/perf-record.log 2>&1")
  load_thread.join
  on_target("perf script -i /tmp/perf.data > /tmp/perf.txt 2>/tmp/perf-script.log; gzip -f /tmp/perf.txt; perf --version > /tmp/perf-version.txt")
  %w[perf.txt.gz perf-record.log perf-script.log perf-version.txt].each { |f| run!(*SCP, "root@#{TARGET}:/tmp/#{f}", File.join(dir, f)) }
  run!("bash", "-o", "pipefail", "-c", "zcat #{dir}/perf.txt.gz | perl /opt/amber-bench/tools/stackcollapse-perf.pl > #{dir}/perf.folded && " \
       "perl /opt/amber-bench/tools/flamegraph.pl --title '#{cell["name"]} pair #{CONFIG["pair"]}' #{dir}/perf.folded > #{dir}/perf.svg")
  on_target("rm -f /tmp/perf.data /tmp/perf.txt.gz")
  log "#{cell["name"]} profile written"
end

def record_failure(cell, run_dir, error)
  # Keep going: the run stays on disk with its reason, and analyze.rb excludes it for missing files.
  FileUtils.mkdir_p(run_dir)
  File.write(File.join(run_dir, "ERROR.txt"), "#{error.class}: #{error.message}\n#{error.backtrace&.first(5)&.join("\n")}\n")
  $serving = nil # a failed switch leaves the service state unknown; the next run restarts it
  begin
    on_target("kill $(cat /tmp/sampler-*.pid) 2>/dev/null; rm -f /tmp/sampler-*.pid; true")
  rescue
    log "could not stop the sampler after the failed run"
  end
  log "#{cell["name"]} #{File.basename(run_dir)} FAILED #{error.message[0, 300]}"
end

# Run as a command; a test may load this file for its functions.
if $PROGRAM_NAME == __FILE__
  FileUtils.mkdir_p(OUT)
  cells = CONFIG.fetch("cells")
  throughput_cells = cells.select { |cell| cell["kind"] == "throughput" }
  proven_variants = {}
  1.upto(CONFIG.fetch("runs_per_cell")) do |run|
    # Rotate the cell order each repetition, as Round 27 did.
    throughput_cells.rotate(run - 1).each do |cell|
      run_dir = File.join(OUT, cell["name"], "pair#{CONFIG["pair"]}-run#{run}")
      begin
        serve(cell)
        first_of_variant = !proven_variants.key?(proof_variant(cell))
        measured_run(cell, run_dir, first_of_variant, run == 1)
        proven_variants[proof_variant(cell)] = run_dir
      rescue => e
        record_failure(cell, run_dir, e)
      end
    end
  end
  cells.select { |cell| cell["kind"] == "idle" }.each do |cell|
    dir = File.join(OUT, cell["name"], "pair#{CONFIG["pair"]}-idle")
    begin
      idle_cell(cell, dir)
    rescue => e
      record_failure(cell, dir, e)
      begin
        system("pkill", "-KILL", "-f", "/opt/amber-bench/bin/hold_idle_connections")
      rescue
        nil
      end
    end
  end
  cells.select { |cell| cell["kind"] == "soak" }.each do |cell|
    run_dir = File.join(OUT, cell["name"], "pair#{CONFIG["pair"]}-run1")
    begin
      serve(cell, fresh: true)
      measured_run(cell, run_dir, !proven_variants.key?(proof_variant(cell)))
    rescue => e
      record_failure(cell, run_dir, e)
    end
  end
  throughput_cells.select { |cell| cell["profile"] }.group_by { |cell| variant(cell) }.each do |_variant, variant_cells|
    begin
      if workload_binary?(variant_cells.first)
        profile_pid = start_profile_server(variant_cells.first)
        log "profiling #{variant(variant_cells.first)} with its frame-pointer build, pid #{profile_pid}"
      else
        # A framework's own build, every process of its units (perf -p takes a comma list).
        serve(variant_cells.first)
        profile_pid = on_target(server_units(variant_cells.first).map do |unit|
          "cg=$(systemctl show -p ControlGroup --value #{unit}); [ -n \"$cg\" ] || { echo '#{unit} has no cgroup (not running)' >&2; exit 1; }; cat /sys/fs/cgroup$cg/cgroup.procs"
        end.join("; ")).split.join(",")
        log "profiling #{variant(variant_cells.first)}, pids #{profile_pid}"
      end
    rescue => e
      log "profile server for #{variant(variant_cells.first)} did not start: #{e.message[0, 300]}"
      next
    end
    variant_cells.each do |cell|
      profile_dir = File.join(OUT, cell["name"], "pair#{CONFIG["pair"]}-profile")
      begin
        run_load(cell, CONFIG.fetch("warmup_seconds"), File.join(OUT, "profile-warmup-#{cell["name"]}.json"))
        profile_run(cell, profile_dir, profile_pid)
      rescue => e
        FileUtils.mkdir_p(profile_dir)
        File.write(File.join(profile_dir, "ERROR.txt"), "#{e.class}: #{e.message}\n")
        log "#{cell["name"]} profile FAILED #{e.message[0, 300]}"
      end
    end
  end
  on_target("systemctl stop amber-bench-profile #{FRONT_UNIT} #{SERVER_UNIT} 2>/dev/null; true")
  log "all cells done"
end
