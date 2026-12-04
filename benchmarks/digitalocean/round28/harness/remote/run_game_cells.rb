#!/usr/bin/ruby
# AC5. Runs on a load generator. Drives the game kit's relay on its pair's $4 target with the
# kit's relay_load generator over WebSockets on TLS 1.3 (wss://, the relay's Beryl
# tls_listener), in two phases:
#
#   ramp  one fresh relay; games (4 phones each) added step by step, each step measured for
#         step_seconds, until a step's p99 delivery passes p99_limit_ms, a position or world
#         goes missing, the target's MemAvailable falls below the floor, or the steps run out.
#   hold  a fresh relay carrying one game count for hold_steps x hold_step_seconds (10 minutes):
#         the largest count the ramp passed, then one step lower each time a hold fails, up to
#         hold_attempts holds. The ceiling is the largest count held with p99 under the limit
#         and no message lost in any minute.
#
# Each phase directory holds the generator's report (relay_load.jsonl, one line a step), the
# target's per-second samples (relay.tsv, proc_stat.tsv, sockstat.tsv), the load generator's
# CPU (loadgen_proc_stat.tsv), interface counters before and after (snapshots.json), the relay's
# journal, and steps.json: each step's players, p99, losses, relay CPU per message, memory per
# room and per player, and bytes per player per second.
#   ruby run_game_cells.rb CONFIG.json
require "json"
require "open3"
require "fileutils"
require "time"

CONFIG = JSON.parse(File.read(ARGV.fetch(0)))
TARGET = CONFIG.fetch("target_private")
RELAY_PORT = CONFIG.fetch("relay_port")
OUT = CONFIG.fetch("out_dir")
LOADGEN_INTERFACE = CONFIG.fetch("loadgen_interface")
TARGET_INTERFACE = CONFIG.fetch("target_interface")
SSH = ["ssh", "-i", "/root/.ssh/target_key", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=accept-new", "root@#{TARGET}"]
SCP = ["scp", "-q", "-i", "/root/.ssh/target_key", "-o", "BatchMode=yes"]
UNIT = "game-relay"
RELAY_HOME = "/opt/amber-bench/relay_home"
SAMPLER_DIR = "/var/lib/amber-bench/game-sampler"
MEMORY_FLOOR_KB = CONFIG.fetch("memory_floor_kb")
PHONES_PER_GAME = 4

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
  File.open(File.join(OUT, "run_game_cells-pair#{CONFIG["pair"]}.log"), "a") { |f| f.puts line }
end

def interface_counters
  %w[rx_bytes tx_bytes rx_packets tx_packets].to_h { |f| [f, File.read("/sys/class/net/#{LOADGEN_INTERFACE}/statistics/#{f}").to_i] }
end

def target_counters
  raw = on_target("for f in rx_bytes tx_bytes rx_packets tx_packets; do echo \"$f $(cat /sys/class/net/#{TARGET_INTERFACE}/statistics/$f)\"; done; " \
                  "echo \"time $(date +%s.%N)\"; awk '/^(MemTotal|MemAvailable):/ {print $1 \" \" $2}' /proc/meminfo")
  raw.lines.to_h { |l| k, v = l.split; [k.delete(":"), v.include?(".") ? v.to_f : v.to_i] }
end

# Starts the relay as a transient unit in its home (config/environments/production.yml written
# by the driver: the kit's production settings with the caps lifted and the TLS listener on the
# private address), waits for its TLS health route, and returns its pid.
def start_relay(dir)
  on_target("systemctl stop #{UNIT} 2>/dev/null; systemctl reset-failed #{UNIT} 2>/dev/null; true")
  started = Time.now
  env = CONFIG.fetch("relay_environment").map { |k, v| "--setenv=#{k}=#{v}" }.join(" ")
  # The relay's secret_key_base (seat and reopen tokens) is made on the target for each start
  # and never leaves it.
  on_target("systemd-run --unit=#{UNIT} --property=LimitNOFILE=200000 --working-directory=#{RELAY_HOME} #{env} " \
            "--setenv=AMBER_SERVER_SECRET_KEY_BASE=$(openssl rand -hex 32) /opt/amber-bench/bin/game_relay >/dev/null")
  health = "https://#{TARGET}:#{RELAY_PORT}/sample_game/health"
  ready = false
  240.times do
    if system("curl", "-sf", "--cacert", CONFIG.fetch("ca_file"), "-o", "/dev/null", health)
      ready = true
      break
    end
    sleep 0.25
  end
  raise "the relay never answered #{health}" unless ready
  pid = on_target("systemctl show -p MainPID --value #{UNIT}").strip.to_i
  raise "the relay has no pid" if pid.zero?
  File.write(File.join(dir, "relay_start.json"), JSON.pretty_generate({"pid" => pid, "seconds_until_healthy_including_ssh" => (Time.now - started).round(2),
                                                                     "health" => health, "at" => Time.now.utc.iso8601}))
  pid
end

def stop_relay(dir)
  on_target("systemctl show #{UNIT} --property=ActiveState,MainPID,CPUUsageNSec,MemoryCurrent,MemoryPeak,TasksCurrent,Result > /tmp/game-relay-accounting.txt; " \
            "journalctl -u #{UNIT} --no-pager -o short-iso > /tmp/game-relay-journal.txt; systemctl stop #{UNIT} 2>/dev/null; true")
  run!(*SCP, "root@#{TARGET}:/tmp/game-relay-accounting.txt", File.join(dir, "relay_accounting.txt"))
  run!(*SCP, "root@#{TARGET}:/tmp/game-relay-journal.txt", File.join(dir, "relay_journal.txt"))
end

def start_sampler(pid)
  on_target("rm -rf #{SAMPLER_DIR}; nohup /opt/amber-bench/harness/remote/game_target_sampler.sh #{pid} #{SAMPLER_DIR} >/dev/null 2>&1 & echo $! > #{SAMPLER_DIR}.pid")
end

def stop_sampler(dir)
  on_target("kill $(cat #{SAMPLER_DIR}.pid) 2>/dev/null; rm -f #{SAMPLER_DIR}.pid; true")
  %w[relay.tsv proc_stat.tsv sockstat.tsv].each { |f| run!(*SCP, "root@#{TARGET}:#{SAMPLER_DIR}/#{f}", File.join(dir, f)) }
end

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

# Watches the target's MemAvailable every two seconds while the generator runs; below the floor
# it stops the generator (PLAN 11a.4) and records why.
def watch_memory(generator_pid, stop, verdict)
  Thread.new do
    until stop[:now]
      available = on_target("awk '/^MemAvailable:/ {print $2}' /proc/meminfo").to_i rescue nil
      if available && available < MEMORY_FLOOR_KB
        verdict[:memory_floor] = {"mem_available_kb" => available, "at" => Time.now.utc.iso8601}
        Process.kill("TERM", generator_pid) rescue nil
        break
      end
      sleep 2
    end
  end
end

def generator_command(list_of_steps, step_seconds, warmup_seconds, report)
  ["/opt/amber-bench/bin/relay_load", "--url", "wss://#{TARGET}:#{RELAY_PORT}/sample_game/ws", "--ca-file", CONFIG.fetch("ca_file"),
   "--report", report, "--steps", list_of_steps.join(","), "--step-seconds", step_seconds.to_s, "--warmup-seconds", warmup_seconds.to_s,
   "--strain-p99-ms", CONFIG.fetch("p99_limit_ms").to_s, "--strain-on-loss"] + CONFIG.fetch("generator_arguments")
end

# What openssl's client negotiates with the relay's TLS listener, and that TLS 1.2 is refused.
def tls_proof(dir)
  address = "#{TARGET}:#{RELAY_PORT}"
  probe = +"$ openssl s_client -connect #{address} -tls1_3 -brief -CAfile #{CONFIG.fetch("ca_file")}\n"
  probe << Open3.capture2e("bash", "-c", "echo | timeout 10 openssl s_client -connect #{address} -tls1_3 -brief -CAfile #{CONFIG.fetch("ca_file")} 2>&1").first
  probe << "\n$ openssl s_client -connect #{address} -tls1_2 -brief (must fail)\n"
  out, status = Open3.capture2e("bash", "-c", "echo | timeout 10 openssl s_client -connect #{address} -tls1_2 -brief 2>&1")
  probe << out << "exit status #{status.exitstatus} (#{status.success? ? "ACCEPTED: TLS 1.2 must be refused" : "refused, as required"})\n"
  File.write(File.join(dir, "tls_probe.txt"), probe)
end

# One relay, one generator run over LIST_OF_STEPS, everything sampled; returns the phase record.
def phase(name, list_of_steps, step_seconds, warmup_seconds)
  dir = File.join(OUT, name)
  FileUtils.mkdir_p(dir)
  pid = start_relay(dir)
  tls_proof(dir) if name == "ramp"
  log "#{name}: relay pid #{pid}; settling #{CONFIG.fetch("settle_seconds")} s, then #{list_of_steps.join(",")} games"
  start_sampler(pid)
  sleep CONFIG.fetch("settle_seconds")
  snapshots = {"before" => {"target" => target_counters, "loadgen" => interface_counters, "unix_s" => Time.now.to_f}}
  stop = {now: false}
  verdict = {}
  cpu_thread = sample_loadgen_cpu(File.join(dir, "loadgen_proc_stat.tsv"), stop)
  report = File.join(dir, "relay_load.jsonl")
  command = generator_command(list_of_steps, step_seconds, warmup_seconds, report)
  File.write(File.join(dir, "generator_command.txt"), command.join(" ") + "\n")
  generator_pid = Process.spawn(*command, out: [File.join(dir, "generator.out"), "w"], err: [:child, :out])
  memory_thread = watch_memory(generator_pid, stop, verdict)
  _, status = Process.wait2(generator_pid)
  stop[:now] = true
  [cpu_thread, memory_thread].each(&:join)
  snapshots["after"] = {"target" => target_counters, "loadgen" => interface_counters, "unix_s" => Time.now.to_f}
  relay_alive = on_target("systemctl show -p MainPID --value #{UNIT}").strip.to_i == pid
  stop_sampler(dir)
  stop_relay(dir)
  File.write(File.join(dir, "snapshots.json"), JSON.pretty_generate(snapshots))
  lines = File.exist?(report) ? File.readlines(report).map { |l| JSON.parse(l) rescue nil }.compact : []
  step_lines = lines.select { |l| l.key?("games") }
  verdict_line = lines.find { |l| l.key?("verdict") }
  record = {"phase" => name, "list_of_steps" => list_of_steps, "step_seconds" => step_seconds, "relay_pid" => pid,
            "relay_alive_at_end" => relay_alive, "generator_exit_status" => status.exitstatus,
            "generator_verdict" => verdict_line, "memory_floor" => verdict[:memory_floor],
            "steps" => step_lines.map { |line| step_figures(line, dir) }}
  record["passed"] = record["steps"].size == list_of_steps.size && verdict_line.nil? && verdict[:memory_floor].nil? && relay_alive &&
                     record["steps"].all? { |s| s["passed"] }
  File.write(File.join(dir, "steps.json"), JSON.pretty_generate(record))
  log "#{name}: #{record["passed"] ? "passed" : "stopped"} after #{record["steps"].size} steps#{verdict_line ? " (#{verdict_line["reason"]})" : ""}#{verdict[:memory_floor] ? " (memory floor)" : ""}"
  record
end

def tsv(path)
  rows = File.readlines(path)
  header = rows.shift.chomp.split("\t")
  rows.map { |r| header.zip(r.chomp.split("\t").map(&:to_f)).to_h }
end

# The sample nearest *unix_s*.
def nearest(rows, unix_s)
  rows.min_by { |r| (r["unix_s"] - unix_s).abs }
end

# Figures for one generator step line, from the target's samples over the same seconds.
def step_figures(line, dir)
  from = line.fetch("measured_from_unix_s")
  to = line.fetch("measured_to_unix_s")
  relay = tsv(File.join(dir, "relay.tsv"))
  machine = tsv(File.join(dir, "proc_stat.tsv"))
  loadgen = tsv(File.join(dir, "loadgen_proc_stat.tsv"))
  sockets = tsv(File.join(dir, "sockstat.tsv"))
  first = nearest(relay, from)
  last = nearest(relay, to)
  seconds = last["unix_s"] - first["unix_s"]
  clk = 100.0
  relay_cpu_seconds = ((last["utime_ticks"] + last["stime_ticks"]) - (first["utime_ticks"] + first["stime_ticks"])) / clk
  busy = ->(a, b) do
    total = %w[user nice system idle iowait irq softirq steal].sum { |k| b[k] - a[k] }
    idle = (b["idle"] - a["idle"]) + (b["iowait"] - a["iowait"])
    {"busy_share" => total.zero? ? nil : ((total - idle) / total).round(4), "softirq_share" => total.zero? ? nil : ((b["softirq"] - a["softirq"]) / total).round(4),
     "steal_share" => total.zero? ? nil : ((b["steal"] - a["steal"]) / total).round(4), "busy_cpu_seconds" => (total - idle) / clk}
  end
  target_cpu = busy.(nearest(machine, from), nearest(machine, to))
  loadgen_cpu = busy.(nearest(loadgen, from), nearest(loadgen, to))
  window = relay.select { |r| r["unix_s"] >= from && r["unix_s"] <= to }
  window = [first, last] if window.empty?
  median = ->(list) { s = list.sort; s.empty? ? nil : s[s.size / 2] }
  rss_kb = median.(window.map { |r| r["rss_kb"] })
  anon_kb = median.(window.map { |r| r["anonymous_kb"] })
  baseline = relay.first
  base_tcp = sockets.first
  tcp_window = sockets.select { |r| r["unix_s"] >= from && r["unix_s"] <= to }
  tcp_pages = median.(tcp_window.map { |r| r["tcp_mem_pages"] })
  games = line.fetch("games_running")
  players = games * PHONES_PER_GAME
  messages_in = line.fetch("relay_in_messages_per_s")   # phones to relay (generator sent)
  messages_out = line.fetch("relay_out_messages_per_s") # relay to phones (generator heard)
  messages_per_s = messages_in + messages_out
  payload_bytes_per_s = (line.fetch("relay_in_kib_per_s") + line.fetch("relay_out_kib_per_s")) * 1024
  min_available = window.map { |r| r["mem_available_kb"] }.min
  figures = {
    "games" => line["games"], "games_running" => games, "players" => players, "games_refused" => line["games_refused"],
    "measured_seconds" => (to - from).round(2),
    "delivery_p50_ms" => line["delivery_p50_ms"], "delivery_p99_ms" => line["delivery_p99_ms"], "delivery_max_ms" => line["delivery_max_ms"],
    "position_p99_ms" => line["position_p99_ms"], "world_p99_ms" => line["world_p99_ms"], "delivery_samples" => line["delivery_samples"],
    "messages_lost" => line["messages_lost"], "games_with_lost_messages" => line["games_with_lost_messages"],
    "messages_out_of_order" => line["messages_out_of_order"],
    "rejoins" => line["rejoins_welcomed"].to_i + line["rejoins_turned_away"].to_i,
    "relay_messages_in_per_s" => messages_in, "relay_messages_out_per_s" => messages_out,
    "relay_cpu_share_of_one_vcpu" => seconds.zero? ? nil : (relay_cpu_seconds / seconds).round(4),
    "relay_cpu_us_per_message" => messages_per_s.zero? ? nil : (relay_cpu_seconds / seconds / messages_per_s * 1_000_000).round(2),
    "target_cpu_us_per_message" => messages_per_s.zero? || target_cpu["busy_cpu_seconds"].nil? ? nil : (target_cpu["busy_cpu_seconds"] / seconds / messages_per_s * 1_000_000).round(2),
    "target_busy_share" => target_cpu["busy_share"], "target_softirq_share" => target_cpu["softirq_share"], "target_steal_share" => target_cpu["steal_share"],
    "loadgen_busy_share" => loadgen_cpu["busy_share"],
    "relay_rss_kb_median" => rss_kb, "relay_anonymous_kb_median" => anon_kb, "relay_rss_kb_at_rest" => baseline["rss_kb"],
    "process_kb_per_room" => games.zero? || rss_kb.nil? ? nil : ((rss_kb - baseline["rss_kb"]) / games).round(1),
    "process_kb_per_player" => players.zero? || rss_kb.nil? ? nil : ((rss_kb - baseline["rss_kb"]) / players).round(2),
    "kernel_tcp_kb_per_player" => players.zero? || tcp_pages.nil? ? nil : ((tcp_pages - base_tcp["tcp_mem_pages"]) * 4 / players).round(2),
    "mem_available_kb_min" => min_available,
    "payload_bytes_per_player_per_s" => players.zero? ? nil : (payload_bytes_per_s / players).round(1),
    "generator_cpu_percent" => line["generator_cpu_percent"],
  }
  figures["passed"] = line["delivery_p99_ms"].to_f <= CONFIG.fetch("p99_limit_ms") && line["messages_lost"].to_i.zero? &&
                      line["games_refused"].to_i.zero? && games == line["games"] && (min_available.nil? || min_available >= MEMORY_FLOOR_KB)
  figures
end

# Wire bytes per player per second for a phase, from the interface counters: everything on the
# private link (WebSocket frames, TLS records, TCP/IP headers, the ssh samples' few KB).
def wire_figures(dir, record)
  snapshots = JSON.parse(File.read(File.join(dir, "snapshots.json")))
  seconds = snapshots["after"]["unix_s"] - snapshots["before"]["unix_s"]
  delta = ->(who, key) { snapshots["after"][who][key] - snapshots["before"][who][key] }
  {"method" => "target interface byte counters over the whole phase (games opening included) divided by its seconds; per player uses the phase's largest step",
   "phase_seconds" => seconds.round(1), "target_rx_bytes" => delta.("target", "rx_bytes"), "target_tx_bytes" => delta.("target", "tx_bytes"),
   "target_rx_packets" => delta.("target", "rx_packets"), "target_tx_packets" => delta.("target", "tx_packets")}
end

FileUtils.mkdir_p(OUT)
File.write(File.join(OUT, "environment-pair#{CONFIG["pair"]}.json"), JSON.pretty_generate(CONFIG.fetch("environment").merge("run_config" => CONFIG.reject { |k, _| %w[environment target_private].include?(k) })))
summary = {"pair" => CONFIG["pair"], "p99_limit_ms" => CONFIG["p99_limit_ms"], "memory_floor_kb" => MEMORY_FLOOR_KB}
begin
  ramp = phase("ramp", CONFIG.fetch("ramp_steps"), CONFIG.fetch("step_seconds"), CONFIG.fetch("warmup_seconds"))
  ramp["wire"] = wire_figures(File.join(OUT, "ramp"), ramp)
  summary["ramp"] = ramp
  passing = ramp["steps"].take_while { |s| s["passed"] }.map { |s| s["games"] }
  candidates = CONFIG.fetch("ramp_steps").select { |g| g <= (passing.last || 0) }.reverse
  candidates = [CONFIG.fetch("ramp_steps").first] if candidates.empty?
  summary["holds"] = []
  candidates.first(CONFIG.fetch("hold_attempts")).each_with_index do |games, attempt|
    hold = phase("hold-#{attempt + 1}-#{games}games", [games] * CONFIG.fetch("hold_steps"), CONFIG.fetch("hold_step_seconds"), CONFIG.fetch("hold_warmup_seconds"))
    hold["wire"] = wire_figures(File.join(OUT, hold["phase"]), hold)
    summary["holds"] << hold
    if hold["passed"]
      summary["ceiling_games"] = games
      summary["ceiling_players"] = games * PHONES_PER_GAME
      break
    end
  end
rescue => e
  summary["error"] = "#{e.class}: #{e.message}"
  log "ERROR #{summary["error"][0, 2000]}"
ensure
  on_target("systemctl stop #{UNIT} 2>/dev/null; true") rescue nil
  File.write(File.join(OUT, "summary-pair#{CONFIG["pair"]}.json"), JSON.pretty_generate(summary))
  log "pair done: ceiling #{summary["ceiling_players"] || "none"} players"
end
exit(summary["error"] ? 1 : 0)
