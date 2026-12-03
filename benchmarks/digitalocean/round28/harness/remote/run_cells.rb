#!/usr/bin/ruby
# Runs on a load generator. Drives every cell of one pair against its target over the private
# network and writes PLAN section 4's files for every run.
#   ruby run_cells.rb CONFIG.json
# CONFIG holds: pair, target_private, port, loadgen_interface, cells (each with name, payload,
# connections), runs_per_cell, warmup_seconds, measured_seconds, handshake_seconds,
# profile_seconds, out_dir, environment (the pair's base environment.json content).
require "json"
require "open3"
require "fileutils"
require "time"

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

# P0 uses a filler route: an empty-body GET answered 200 from the existing table, so the
# measured route table stays at Round 27's 1,002 routes.
PAYLOAD_REQUESTS = {
  "P0" => {"method" => "GET", "path" => "/bench/filler/0/1"},
  "P1" => {"method" => "POST", "path" => "/bench/validated", "type" => "application/json", "body" => "request.json"},
  "P2" => {"method" => "POST", "path" => "/bench/validated", "type" => "application/cbor", "body" => "request.cbor"},
  "P3" => {"method" => "POST", "path" => "/bench/validated", "type" => "application/cose", "body" => "request.cose"},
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
  File.open(File.join(OUT, "run_cells.log"), "a") { |f| f.puts line }
end

# One ssh round trip that returns the server's CPU ticks, memory, interface counters, socket
# summary and a fresh collector line, parsed into a hash.
SNAPSHOT_SCRIPT = <<~SH
  pid=$(systemctl show -p MainPID --value amber-bench)
  echo "@pid $pid"
  echo "@time $(date +%s.%N)"
  echo "@clk $(getconf CLK_TCK)"
  echo "@stat $(cat /proc/$pid/stat)"
  awk '/^(Rss|Pss|Anonymous):/ {print "@smaps " $1 " " $2}' /proc/$pid/smaps_rollup
  for f in rx_bytes tx_bytes rx_packets tx_packets; do echo "@net $f $(cat /sys/class/net/#{TARGET_INTERFACE}/statistics/$f)"; done
  awk '$1 == "TCP:" {print "@sockstat " $3 " " $5 " " $7 " " $9 " " $11}' /proc/net/sockstat
  kill -USR1 $pid; sleep 0.3
  echo "@gc $(tail -1 #{GC_FILE})"
SH

def target_snapshot
  raw = on_target(SNAPSHOT_SCRIPT)
  snap = {"raw" => raw, "smaps_kb" => {}, "net" => {}}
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
    when "@gc"
      cols = rest.split("\t").map(&:to_i)
      snap["gc"] = {"unix_ms" => cols[0], "heap_size" => cols[1], "free_bytes" => cols[2], "unmapped_bytes" => cols[3],
                    "bytes_since_gc" => cols[4], "total_bytes" => cols[5], "gc_no" => cols[6]}
    end
  end
  snap
end

def slab_text
  on_target("slabtop -o -s c | head -40")
end

def loadgen_net
  %w[rx_bytes tx_bytes rx_packets tx_packets].to_h { |f| [f, File.read("/sys/class/net/#{LOADGEN_INTERFACE}/statistics/#{f}").to_i] }
end

def oha_command(payload, connections, seconds, output, keepalive: true)
  spec = PAYLOAD_REQUESTS.fetch(payload)
  cmd = ["/usr/local/bin/oha", "-z", "#{seconds}s", "--wait-ongoing-requests-after-deadline", "-c", connections.to_s,
         "-m", spec["method"], "--no-tui", "--output-format", "json", "-o", output]
  cmd += ["-D", File.join(PAYLOADS, spec["body"]), "-T", spec["type"], "-A", spec["type"]] if spec["body"]
  cmd << "--disable-keepalive" unless keepalive
  cmd << "http://#{TARGET}:#{PORT}#{spec["path"]}"
  cmd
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

def cpu_json(pre, post, requests)
  ticks = (post["utime_ticks"] + post["stime_ticks"]) - (pre["utime_ticks"] + pre["stime_ticks"])
  seconds = ticks.to_f / pre["clk_tck"]
  {"method" => "/proc/<pid>/stat utime+stime delta divided by completed requests",
   "clk_tck" => pre["clk_tck"], "utime_ticks" => post["utime_ticks"] - pre["utime_ticks"],
   "stime_ticks" => post["stime_ticks"] - pre["stime_ticks"], "cpu_seconds" => seconds,
   "wall_seconds" => post["time"] - pre["time"], "completed_requests" => requests,
   "cpu_microseconds_per_request" => requests.zero? ? nil : (seconds * 1_000_000 / requests).round(3)}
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
  bytes = post["gc"]["total_bytes"] - pre["gc"]["total_bytes"]
  {"method" => "GC.stats total_bytes delta divided by completed requests (includes the sampler's once-a-second stats lines)",
   "total_bytes_delta" => bytes, "collections" => post["gc"]["gc_no"] - pre["gc"]["gc_no"], "completed_requests" => requests,
   "bytes_per_request" => requests.zero? ? nil : (bytes.to_f / requests).round(1),
   "heap_size_before" => pre["gc"]["heap_size"], "heap_size_after" => post["gc"]["heap_size"]}
end

def per_connection_json(pre, smaps_path, sockstat_path, connections)
  rows = File.readlines(smaps_path).drop(1).map { |l| l.split("\t").map(&:to_f) }
  steady = rows.drop(5) # skip the first five seconds while connections open
  rss = steady.map { |r| r[1] }.sort
  median_rss = rss.empty? ? nil : rss[rss.size / 2]
  socks = File.readlines(sockstat_path).drop(1).map { |l| l.split("\t").map(&:to_f) }.drop(5)
  mem_pages = socks.map { |r| r[5] }.sort
  median_pages = mem_pages.empty? ? nil : mem_pages[mem_pages.size / 2]
  process = median_rss && ((median_rss - pre["smaps_kb"]["rss"]) * 1024 / connections).round
  kernel = median_pages && ((median_pages - pre["sockstat"]["mem_pages"]) * 4096 / connections).round
  {"kind" => "active", "connections" => connections,
   "method" => "(steady median during the run minus the value at 0 open connections just before it) / connections; idle-connection cells (1,000 / 10,000 / 50,000) are AC1's",
   "process_rss_kb_at_0" => pre["smaps_kb"]["rss"], "process_rss_kb_steady_median" => median_rss,
   "process_bytes_per_connection" => process,
   "kernel_tcp_mem_pages_at_0" => pre["sockstat"]["mem_pages"], "kernel_tcp_mem_pages_steady_median" => median_pages,
   "kernel_bytes_per_connection" => kernel}
end

def gc_window(start_ms, finish_ms, path)
  lines = on_target("cat #{GC_FILE}").lines.select do |l|
    ms = l.to_i
    ms >= start_ms && ms <= finish_ms
  end
  File.write(path, "unix_ms\theap_size\tfree_bytes\tunmapped_bytes\tbytes_since_gc\ttotal_bytes\tgc_no\n" + lines.join)
end

def measured_run(cell, run_dir)
  FileUtils.mkdir_p(run_dir)
  payload, connections = cell["payload"], cell["connections"]
  File.write(File.join(run_dir, "slab.txt"), "== before\n" + slab_text)
  pre = target_snapshot
  sampler_dir = "/tmp/sampler-#{File.basename(run_dir)}"
  on_target("rm -rf #{sampler_dir}; nohup /opt/amber-bench/harness/remote/target_sampler.sh #{pre["pid"]} #{sampler_dir} >/dev/null 2>&1 & echo $! > #{sampler_dir}.pid")
  stop = {now: false}
  cpu_thread = sample_loadgen_cpu(File.join(run_dir, "loadgen_proc_stat.tsv"), stop)
  pcap_thread = Thread.new do
    sleep 20
    system("timeout", "2", "tcpdump", "-q", "-i", LOADGEN_INTERFACE, "-s", "128", "-w", File.join(run_dir, "sample.pcap"),
           "host", TARGET, "and", "port", PORT.to_s, out: File::NULL, err: File::NULL)
  end
  lg_pre = loadgen_net
  run!(*oha_command(payload, connections, CONFIG.fetch("measured_seconds"), File.join(run_dir, "load.json")))
  lg_post = loadgen_net
  post = target_snapshot
  stop[:now] = true
  [cpu_thread, pcap_thread].each(&:join)
  # Stop by pid file: pkill -f would also match the remote shell running it, whose command line holds the pattern.
  on_target("kill $(cat #{sampler_dir}.pid) 2>/dev/null; rm -f #{sampler_dir}.pid; true")
  File.open(File.join(run_dir, "slab.txt"), "a") { |f| f.puts "== after", slab_text }
  %w[smaps.tsv proc_stat.tsv sockstat.tsv].each { |f| run!(*SCP, "root@#{TARGET}:#{sampler_dir}/#{f}", File.join(run_dir, f)) }
  gc_window(pre["gc"]["unix_ms"], post["gc"]["unix_ms"], File.join(run_dir, "gc.tsv"))
  load = JSON.parse(File.read(File.join(run_dir, "load.json")))
  requests = completed_requests(load)
  write = ->(name, data) { File.write(File.join(run_dir, name), JSON.pretty_generate(data) + "\n") }
  write.("cpu.json", cpu_json(pre, post, requests))
  write.("alloc.json", alloc_json(pre, post, requests))
  write.("wire.json", wire_json(pre, post, lg_pre, lg_post, requests))
  write.("per_connection.json", per_connection_json(pre, File.join(run_dir, "smaps.tsv"), File.join(run_dir, "sockstat.tsv"), connections))
  write.("snapshots.json", {"before" => pre, "after" => post})

  # A new TCP connection per request (keep-alive off). At T0 this is the plain-TCP floor that
  # AC1's TLS handshake runs are compared against.
  hs_dir = File.join(run_dir, "handshake")
  FileUtils.mkdir_p(hs_dir)
  hs_pre = target_snapshot
  run!(*oha_command(payload, connections, CONFIG.fetch("handshake_seconds"), File.join(hs_dir, "load.json"), keepalive: false))
  hs_post = target_snapshot
  hs_load = JSON.parse(File.read(File.join(hs_dir, "load.json")))
  File.write(File.join(hs_dir, "cpu.json"), JSON.pretty_generate(cpu_json(hs_pre, hs_post, completed_requests(hs_load)).merge("keepalive" => false)) + "\n")

  env = CONFIG.fetch("environment").merge(
    "cell" => cell, "run_dir" => run_dir, "server_pid" => pre["pid"],
    "measured_window_utc" => [Time.at(pre["time"]).utc.iso8601(3), Time.at(post["time"]).utc.iso8601(3)],
    "oha_command" => oha_command(payload, connections, CONFIG.fetch("measured_seconds"), "load.json"),
    "handshake_command" => oha_command(payload, connections, CONFIG.fetch("handshake_seconds"), "handshake/load.json", keepalive: false))
  write.("environment.json", env)
  log "#{cell["name"]} #{File.basename(run_dir)} rps=#{load.dig("summary", "requestsPerSec").round} requests=#{requests} statuses=#{load["statusCodeDistribution"]} errors=#{load["errorDistribution"]}"
end

# Runs one labeled server binary as the transient unit UNIT on the target (stopping whatever
# that unit ran before), waits until it answers, and returns its pid.
def start_server(unit, binary_file)
  arguments = CONFIG.fetch("server_arguments").join(" ")
  on_target("systemctl stop #{unit} 2>/dev/null; systemctl reset-failed #{unit} 2>/dev/null; " \
            "systemd-run --unit=#{unit} --property=LimitNOFILE=200000 /opt/amber-bench/bin/#{binary_file} #{arguments} >/dev/null; sleep 2")
  pid = on_target("systemctl show -p MainPID --value #{unit}").strip.to_i
  raise "#{binary_file} did not start" if pid.zero?
  pid
end

$serving = nil

# Makes the measured service run BINARY; after a switch it warms the new process before any
# measured run (the warmup output is kept, not analyzed).
def serve(cell)
  return if $serving == cell["binary"]
  if $serving
    on_target("systemctl show amber-bench --property=ActiveState,MainPID,CPUUsageNSec,MemoryCurrent,MemoryPeak,TasksCurrent >> /tmp/accounting-measured.txt; echo >> /tmp/accounting-measured.txt")
  end
  pid = start_server("amber-bench", "schema_contract_http_server-#{cell["binary"]}")
  $serving = cell["binary"]
  log "serving #{cell["binary"]} (pid #{pid}); warmup #{cell["name"]}"
  run!(*oha_command(cell["payload"], cell["connections"], CONFIG.fetch("warmup_seconds"), File.join(OUT, "warmup-#{cell["name"]}-#{Time.now.to_i}.json")))
end

# After the measured runs, the target switches to each binary's frame-pointer build for profiling.
def start_profile_server(binary)
  on_target("systemctl show amber-bench --property=ActiveState,MainPID,CPUUsageNSec,MemoryCurrent,MemoryPeak,TasksCurrent >> /tmp/accounting-measured.txt; systemctl stop amber-bench 2>/dev/null; true")
  $serving = nil
  start_server("amber-bench-profile", "schema_contract_http_server-#{binary}-profile")
end

# A separate profiling run per cell: perf perturbs the 1-vCPU target, so measured runs stay clean.
def profile_run(cell, dir, pid)
  FileUtils.mkdir_p(dir)
  seconds = CONFIG.fetch("profile_seconds")
  load_thread = Thread.new { run!(*oha_command(cell["payload"], cell["connections"], seconds + 10, File.join(dir, "load.json"))) }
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

FileUtils.mkdir_p(OUT)
cells = CONFIG.fetch("cells")
1.upto(CONFIG.fetch("runs_per_cell")) do |run|
  # Rotate the cell order each repetition, as Round 27 did.
  cells.rotate(run - 1).each do |cell|
    run_dir = File.join(OUT, cell["name"], "pair#{CONFIG["pair"]}-run#{run}")
    begin
      serve(cell)
      measured_run(cell, run_dir)
    rescue => e
      # Keep going: the run stays on disk with its reason, and analyze.rb excludes it for missing files.
      FileUtils.mkdir_p(run_dir)
      File.write(File.join(run_dir, "ERROR.txt"), "#{e.class}: #{e.message}\n")
      $serving = nil # a failed switch leaves the service state unknown; the next run restarts it
      begin
        sampler_pid_file = "/tmp/sampler-#{File.basename(run_dir)}.pid"
        on_target("kill $(cat #{sampler_pid_file}) 2>/dev/null; rm -f #{sampler_pid_file}; true")
      rescue
        log "could not stop the sampler after the failed run"
      end
      log "#{cell["name"]} #{File.basename(run_dir)} FAILED #{e.message[0, 300]}"
    end
  end
end
cells.group_by { |cell| cell["binary"] }.each do |binary, binary_cells|
  begin
    profile_pid = start_profile_server(binary)
    log "profiling #{binary} with its frame-pointer build, pid #{profile_pid}"
  rescue => e
    log "profile server for #{binary} did not start: #{e.message[0, 300]}"
    next
  end
  binary_cells.each do |cell|
    profile_dir = File.join(OUT, cell["name"], "pair#{CONFIG["pair"]}-profile")
    begin
      run!(*oha_command(cell["payload"], cell["connections"], CONFIG.fetch("warmup_seconds"), File.join(OUT, "profile-warmup-#{cell["name"]}.json")))
      profile_run(cell, profile_dir, profile_pid)
    rescue => e
      FileUtils.mkdir_p(profile_dir)
      File.write(File.join(profile_dir, "ERROR.txt"), "#{e.class}: #{e.message}\n")
      log "#{cell["name"]} profile FAILED #{e.message[0, 300]}"
    end
  end
end
on_target("systemctl stop amber-bench-profile 2>/dev/null; true")
log "all cells done"
