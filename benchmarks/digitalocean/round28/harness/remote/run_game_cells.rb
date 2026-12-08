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
# One ssh connection to the target, reused by every call (ControlMaster), so polling the target
# during a measured step costs it no new key exchange.
SSH_SHARED = ["-o", "ControlMaster=auto", "-o", "ControlPath=/root/.ssh/cm-game-%r@%h", "-o", "ControlPersist=900"]
SSH = ["ssh", "-i", "/root/.ssh/target_key", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=accept-new", *SSH_SHARED, "root@#{TARGET}"]
SCP = ["scp", "-q", "-i", "/root/.ssh/target_key", "-o", "BatchMode=yes", *SSH_SHARED]
# Every phone holds one socket; PLAN 11a.4 asks for 200,000 descriptors on both machines.
GENERATOR_OPEN_FILES = 200_000
# A step whose load generator was busier than this is excluded (PLAN 11a.3d).
LOADGEN_BUSY_LIMIT = 0.70
GENERATOR_PROCESSES = CONFIG.fetch("generator_processes", 1)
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
# private address), waits for its TLS health route, and returns its pid. RELAY_BUILD (AC11's
# before/after sessions) names another binary and home: {"binary" => ..., "home" => ...}.
def start_relay(dir, extra_environment = {}, relay_build = nil)
  binary = relay_build ? relay_build.fetch("binary") : "/opt/amber-bench/bin/game_relay"
  home = relay_build ? relay_build.fetch("home") : RELAY_HOME
  on_target("systemctl stop #{UNIT} 2>/dev/null; systemctl reset-failed #{UNIT} 2>/dev/null; true")
  started = Time.now
  env = CONFIG.fetch("relay_environment").merge(extra_environment).map { |k, v| "--setenv=#{k}=#{v}" }.join(" ")
  # The relay's secret_key_base (seat and reopen tokens) is made on the target for each start
  # and never leaves it.
  on_target("systemd-run --unit=#{UNIT} --property=LimitNOFILE=200000 --working-directory=#{home} #{env} " \
            "--setenv=AMBER_SERVER_SECRET_KEY_BASE=$(openssl rand -hex 32) #{binary} >/dev/null")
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
  File.write(File.join(dir, "relay_start.json"), JSON.pretty_generate({"pid" => pid, "binary" => binary, "home" => home, "seconds_until_healthy_including_ssh" => (Time.now - started).round(2),
                                                                     "health" => health, "at" => Time.now.utc.iso8601}))
  pid
end

def stop_relay(dir)
  on_target("systemctl show #{UNIT} --property=ActiveState,MainPID,CPUUsageNSec,MemoryCurrent,MemoryPeak,TasksCurrent,Result,ExecMainCode,ExecMainStatus >/tmp/game-relay-accounting.txt; " \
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
# Waits for every generator process. Once one stops on a strain or a failed self-check, the others
# have no step left to measure together with it, so they are stopped. Returns their exit statuses.
def wait_for_generators(list_of_pids, list_of_reports)
  list_of_statuses = Array.new(list_of_pids.size)
  until list_of_statuses.all?
    list_of_pids.each_with_index do |pid, index|
      next if list_of_statuses[index]
      _, status = Process.wait2(pid, Process::WNOHANG)
      list_of_statuses[index] = status.exitstatus || -1 if status
    end
    has_stopped_early = list_of_reports.any? { |path| File.exist?(path) && File.read(path).include?('"verdict"') }
    list_of_pids.each_with_index { |pid, index| Process.kill("TERM", pid) rescue nil unless list_of_statuses[index] } if has_stopped_early
    sleep 0.5
  end
  list_of_statuses
end

# One report from the processes' reports, step by step, for the steps every process finished:
# counts, rates and samples summed; p50, p99 and maximum delivery the highest of the processes
# (each holds only its own samples, so the merged p99 is an upper bound); the measured stretch
# from the earliest start to the latest end. A verdict line from any process is kept, its reason
# prefixed with the process.
def merge_generator_reports(list_of_reports, merged_path)
  list_of_lines = list_of_reports.map do |path|
    File.exist?(path) ? File.readlines(path).map { |line| JSON.parse(line) rescue nil }.compact : []
  end
  list_of_steps = list_of_lines.map { |lines| lines.select { |line| line.key?("games") } }
  summed = %w[games games_running games_refused screens screens_on_channel relay_out_messages_per_s relay_out_kib_per_s
              relay_in_messages_per_s relay_in_kib_per_s position_samples world_samples delivery_samples messages_lost
              messages_undelivered games_with_lost_messages messages_out_of_order phones_gone rejoins_welcomed
              rejoins_seat_proven rejoins_turned_away generator_cpu_percent games_performed_distinct game_performs]
  highest = %w[delivery_p50_ms delivery_p99_ms delivery_max_ms position_p50_ms position_p95_ms position_p99_ms
               world_p50_ms world_p95_ms world_p99_ms]
  File.open(merged_path, "w") do |file|
    file.puts(JSON.generate((list_of_lines.first || []).find { |line| !line.key?("games") && !line.key?("verdict") }.to_h.merge("generator_processes" => list_of_reports.size)))
    (0...list_of_steps.map(&:size).min.to_i).each do |index|
      list_of_parts = list_of_steps.map { |steps| steps[index] }
      merged = list_of_parts.first.dup
      summed.each { |key| merged[key] = list_of_parts.sum { |part| part[key].to_f }.then { |total| total == total.round ? total.round : total.round(1) } }
      highest.each { |key| merged[key] = list_of_parts.map { |part| part[key].to_f }.max }
      merged["measured_from_unix_s"] = list_of_parts.map { |part| part["measured_from_unix_s"] }.min
      merged["measured_to_unix_s"] = list_of_parts.map { |part| part["measured_to_unix_s"] }.max
      merged["delivery_p99_ms_by_process"] = list_of_parts.map { |part| part["delivery_p99_ms"] }
      file.puts(JSON.generate(merged))
    end
    list_of_lines.each_with_index do |lines, index|
      lines.select { |line| line.key?("verdict") }.each do |line|
        file.puts(JSON.generate(line.merge("reason" => "g#{index}: #{line["reason"]}")))
      end
    end
  end
end

def watch_memory(list_of_generator_pids, stop, verdict)
  Thread.new do
    until stop[:now]
      available = on_target("awk '/^MemAvailable:/ {print $2}' /proc/meminfo").to_i rescue nil
      if available && available < MEMORY_FLOOR_KB
        verdict[:memory_floor] = {"mem_available_kb" => available, "at" => Time.now.utc.iso8601}
        list_of_generator_pids.each { |pid| Process.kill("TERM", pid) rescue nil }
        break
      end
      sleep 2
    end
  end
end

# STOPS_ON_STRAIN false leaves out the p99 and loss stops, so every step is measured whatever it reads.
def generator_command(list_of_steps, step_seconds, warmup_seconds, report, extra_arguments = [], stops_on_strain: true)
  ["/opt/amber-bench/bin/relay_load", "--url", "wss://#{TARGET}:#{RELAY_PORT}/sample_game/ws", "--ca-file", CONFIG.fetch("ca_file"),
   "--report", report, "--steps", list_of_steps.join(","), "--step-seconds", step_seconds.to_s, "--warmup-seconds", warmup_seconds.to_s] +
    (stops_on_strain ? ["--strain-p99-ms", CONFIG.fetch("p99_limit_ms").to_s, "--strain-on-loss"] : []) + CONFIG.fetch("generator_arguments") + extra_arguments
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

# Both machines' clock sync state: steps are matched to the target's samples by wall clock.
def record_clocks(dir)
  command = "date -u +%s.%N; timedatectl show-timesync --all 2>&1 | grep -E 'NTPMessage|ServerAddress|Offset|RootDistance' | head -8; timedatectl status 2>&1 | grep -i synchronized"
  text = +"== load generator\n" << Open3.capture2e("bash", "-c", command).first
  text << "== target\n" << on_target(command)
  File.write(File.join(dir, "clocks.txt"), text)
end

# One relay, one generator run over LIST_OF_STEPS, everything sampled; returns the phase record.
# AC11 adds GENERATOR_ARGUMENTS (its --transport), AFTER_START (dir; probes the started relay
# before the generator runs) and ANNOTATE (record, dir; adds figures and phase_fail_reasons,
# any of which fails the phase), RELAY_BUILD (start_relay's) and STOPS_ON_STRAIN (generator_command's).
def phase(name, list_of_steps, step_seconds, warmup_seconds, relay_environment: {}, generator_environment: {},
          generator_arguments: [], after_start: nil, annotate: nil, relay_build: nil, stops_on_strain: true)
  dir = File.join(OUT, name)
  FileUtils.mkdir_p(dir)
  pid = start_relay(dir, relay_environment, relay_build)
  File.write(File.join(dir, "phase_environment.json"), JSON.pretty_generate({"relay" => relay_environment, "generator" => generator_environment}))
  tls_proof(dir) if name == "ramp"
  after_start&.call(dir)
  log "#{name}: relay pid #{pid}; settling #{CONFIG.fetch("settle_seconds")} s, then #{list_of_steps.join(",")} games"
  start_sampler(pid)
  record_clocks(dir)
  sleep CONFIG.fetch("settle_seconds")
  snapshots = {"before" => {"target" => target_counters, "loadgen" => interface_counters, "unix_s" => Time.now.to_f}}
  stop = {now: false}
  verdict = {}
  cpu_thread = sample_loadgen_cpu(File.join(dir, "loadgen_proc_stat.tsv"), stop)
  # The games of every step are split across GENERATOR_PROCESSES processes, each with its own
  # games (a room never spans two), so each process's heap, and with it each collection pause
  # it adds to the latencies it measures, is that much smaller (ac5gc-202612040125).
  list_of_reports = (0...GENERATOR_PROCESSES).map { |index| File.join(dir, "relay_load.g#{index}.jsonl") }
  list_of_generator_pids = list_of_reports.each_with_index.map do |report, index|
    steps = list_of_steps.map { |games| games / GENERATOR_PROCESSES + (index < games % GENERATOR_PROCESSES ? 1 : 0) }
    command = generator_command(steps, step_seconds, warmup_seconds, report, generator_arguments, stops_on_strain: stops_on_strain) + ["--game-offset", (index * 1_000_000).to_s]
    File.open(File.join(dir, "generator_command.txt"), "a") { |file| file.puts(command.join(" ")) }
    Process.spawn(generator_environment, *command, out: [File.join(dir, "generator.g#{index}.out"), "w"], err: [:child, :out],
                  rlimit_nofile: [GENERATOR_OPEN_FILES, GENERATOR_OPEN_FILES])
  end
  File.write(File.join(dir, "generator_limits.txt"), File.read("/proc/#{list_of_generator_pids.first}/limits")) rescue nil
  memory_thread = watch_memory(list_of_generator_pids, stop, verdict)
  status = wait_for_generators(list_of_generator_pids, list_of_reports)
  stop[:now] = true
  report = File.join(dir, "relay_load.jsonl")
  merge_generator_reports(list_of_reports, report)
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
            "relay_alive_at_end" => relay_alive, "generator_exit_statuses" => status,
            "generator_verdict" => verdict_line, "memory_floor" => verdict[:memory_floor],
            "steps" => step_lines.each_with_index.map { |line, index| step_figures(line, index.zero? ? nil : step_lines[index - 1], dir) }}
  annotate&.call(record, dir)
  record["passed"] = record["steps"].size == list_of_steps.size && verdict_line.nil? && verdict[:memory_floor].nil? && relay_alive &&
                     record["steps"].all? { |s| s["passed"] } && Array(record["phase_fail_reasons"]).empty?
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
def step_figures(line, previous_line, dir)
  from = line.fetch("measured_from_unix_s")
  to = line.fetch("measured_to_unix_s")
  relay = tsv(File.join(dir, "relay.tsv"))
  machine = tsv(File.join(dir, "proc_stat.tsv"))
  loadgen = tsv(File.join(dir, "loadgen_proc_stat.tsv"))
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
  # Kernel memory: unreclaimable slab (socket objects, TCP and TLS-sized kmalloc caches) over the
  # relay at rest; and the whole machine's drop in MemAvailable, process and kernel together.
  slab_kb = median.(window.map { |r| r["sunreclaim_kb"] })
  available_kb = median.(window.map { |r| r["mem_available_kb"] })
  games = line.fetch("games_running")
  # Players measured: hosts (one per running game) plus the guests the generator holds seated.
  players = line.fetch("screens") + games
  messages_in = line.fetch("relay_in_messages_per_s")   # phones to relay (generator sent)
  messages_out = line.fetch("relay_out_messages_per_s") # relay to phones (generator heard)
  messages_per_s = messages_in + messages_out
  payload_bytes_per_s = (line.fetch("relay_in_kib_per_s") + line.fetch("relay_out_kib_per_s")) * 1024
  min_available = window.map { |r| r["mem_available_kb"] }.min
  cumulative_rejoins = ->(step) { step ? step["rejoins_welcomed"].to_i + step["rejoins_turned_away"].to_i : 0 }
  per = ->(cpu_seconds, rate) { rate.zero? || cpu_seconds.nil? || seconds.zero? ? nil : (cpu_seconds / seconds / rate * 1_000_000).round(2) }
  per_player = ->(kb) { players.zero? || kb.nil? ? nil : (kb / players).round(2) }
  figures = {
    "games" => line["games"], "games_running" => games, "players" => players, "games_refused" => line["games_refused"],
    "measured_seconds" => (to - from).round(2),
    "delivery_p50_ms" => line["delivery_p50_ms"], "delivery_p99_ms" => line["delivery_p99_ms"], "delivery_max_ms" => line["delivery_max_ms"],
    "position_p99_ms" => line["position_p99_ms"], "world_p99_ms" => line["world_p99_ms"], "delivery_samples" => line["delivery_samples"],
    "messages_lost" => line["messages_lost"], "messages_undelivered" => line["messages_undelivered"],
    "games_with_lost_messages" => line["games_with_lost_messages"], "messages_out_of_order" => line["messages_out_of_order"],
    "phones_gone" => line["phones_gone"],
    "rejoins_this_step" => cumulative_rejoins.(line) - cumulative_rejoins.(previous_line),
    "rejoins_turned_away_since_start" => line["rejoins_turned_away"].to_i,
    "relay_messages_in_per_s" => messages_in, "relay_messages_out_per_s" => messages_out,
    "relay_cpu_share_of_one_vcpu" => seconds.zero? ? nil : (relay_cpu_seconds / seconds).round(4),
    # Per message handled, in or out (one position in is three out to the other phones).
    "relay_cpu_us_per_message_handled" => per.(relay_cpu_seconds, messages_per_s),
    # Per message a phone sends, with its three deliveries.
    "relay_cpu_us_per_relayed_message" => per.(relay_cpu_seconds, messages_in),
    "machine_cpu_us_per_message_handled" => per.(target_cpu["busy_cpu_seconds"], messages_per_s),
    "target_busy_share" => target_cpu["busy_share"], "target_softirq_share" => target_cpu["softirq_share"], "target_steal_share" => target_cpu["steal_share"],
    "loadgen_busy_share" => loadgen_cpu["busy_share"],
    "relay_rss_kb_median" => rss_kb, "relay_anonymous_kb_median" => anon_kb, "relay_rss_kb_at_rest" => baseline["rss_kb"],
    # Growth of the relay's resident memory over the relay at rest, GC heap headroom included.
    "process_kb_per_room" => games.zero? || rss_kb.nil? ? nil : ((rss_kb - baseline["rss_kb"]) / games).round(1),
    "process_kb_per_player" => per_player.(rss_kb && rss_kb - baseline["rss_kb"]),
    "kernel_slab_kb_per_player" => per_player.(slab_kb && slab_kb - baseline["sunreclaim_kb"]),
    "machine_kb_per_player" => per_player.(available_kb && baseline["mem_available_kb"] - available_kb),
    "mem_available_kb_min" => min_available,
    "payload_bytes_per_player_per_s" => players.zero? ? nil : (payload_bytes_per_s / players).round(1),
    "generator_cpu_percent" => line["generator_cpu_percent"],
  }
  reasons = []
  reasons << "p99 #{line["delivery_p99_ms"]} ms over #{CONFIG.fetch("p99_limit_ms")}" if line["delivery_p99_ms"].to_f > CONFIG.fetch("p99_limit_ms")
  reasons << "no deliveries" if line["delivery_samples"].to_i.zero?
  reasons << "#{line["messages_lost"]} lost" unless line["messages_lost"].to_i.zero?
  reasons << "#{line["messages_undelivered"]} undelivered" unless line["messages_undelivered"].to_i.zero?
  reasons << "#{line["phones_gone"]} phones gone" unless line["phones_gone"].to_i.zero?
  reasons << "#{figures["rejoins_this_step"]} rejoins" unless figures["rejoins_this_step"].zero?
  reasons << "#{line["games_refused"]} games refused" unless line["games_refused"].to_i.zero?
  reasons << "#{games} of #{line["games"]} games running" unless games == line["games"]
  reasons << "#{players} players measured, #{line["games"] * PHONES_PER_GAME} asked" unless players == line["games"] * PHONES_PER_GAME
  reasons << "target MemAvailable #{min_available.round} KiB under the floor" if min_available && min_available < MEMORY_FLOOR_KB
  figures["excluded"] = loadgen_cpu["busy_share"].to_f > LOADGEN_BUSY_LIMIT
  reasons << "excluded: load generator #{(loadgen_cpu["busy_share"] * 100).round(1)}% busy" if figures["excluded"]
  figures["fail_reasons"] = reasons
  figures["passed"] = reasons.empty?
  figures
end

# Wire bytes per player per second for a phase, from the interface counters: everything on the
# private link (WebSocket frames, TLS records, TCP/IP headers, the ssh samples' few KB).
def wire_figures(dir, record)
  snapshots = JSON.parse(File.read(File.join(dir, "snapshots.json")))
  seconds = snapshots["after"]["unix_s"] - snapshots["before"]["unix_s"]
  delta = ->(who, key) { snapshots["after"][who][key] - snapshots["before"][who][key] }
  {"method" => "target interface byte counters over the whole phase (games opening, warmups and the ssh polling included) divided by its seconds; per player is meaningful for holds only (one game count throughout)",
   "phase_seconds" => seconds.round(1), "target_rx_bytes" => delta.("target", "rx_bytes"), "target_tx_bytes" => delta.("target", "tx_bytes"),
   "target_rx_packets" => delta.("target", "rx_packets"), "target_tx_packets" => delta.("target", "tx_packets")}
end

# remote/run_ac11_cells.rb requires this file for its phases and runs its own main.
if __FILE__ == $PROGRAM_NAME
  FileUtils.mkdir_p(OUT)
  File.write(File.join(OUT, "environment-pair#{CONFIG["pair"]}.json"), JSON.pretty_generate(CONFIG.fetch("environment").merge("run_config" => CONFIG.reject { |k, _| %w[environment target_private].include?(k) })))
  summary = {"pair" => CONFIG["pair"], "p99_limit_ms" => CONFIG["p99_limit_ms"], "memory_floor_kb" => MEMORY_FLOOR_KB}
  begin
    # Diagnostic sessions name their phases (each a fresh relay, its own steps and environment
    # variables for the relay and the generator) instead of the ramp and hold.
    if (list_of_diagnostics = CONFIG["diagnostic_phases"])
      summary["diagnostics"] = list_of_diagnostics.map do |spec|
        phase(spec.fetch("name"), spec.fetch("steps"), spec.fetch("step_seconds"), spec.fetch("warmup_seconds"),
              relay_environment: spec.fetch("relay_environment", {}), generator_environment: spec.fetch("generator_environment", {}))
      end
      raise StopIteration
    end
    ramp = phase("ramp", CONFIG.fetch("ramp_steps"), CONFIG.fetch("step_seconds"), CONFIG.fetch("warmup_seconds"))
    ramp["wire"] = wire_figures(File.join(OUT, "ramp"), ramp)
    summary["ramp"] = ramp
    passing = ramp["steps"].take_while { |s| s["passed"] }.map { |s| s["games"] }
    # A ramp the generator stopped (its own CPU) has not found the relay's limit.
    summary["ramp_limited_by_generator"] = ramp.dig("generator_verdict", "reason").to_s.end_with?("generator_cpu") || ramp["steps"].any? { |s| s["excluded"] }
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
  rescue StopIteration
  rescue => e
    summary["error"] = "#{e.class}: #{e.message}"
    log "ERROR #{summary["error"][0, 2000]}"
  ensure
    on_target("systemctl stop #{UNIT} 2>/dev/null; true") rescue nil
    File.write(File.join(OUT, "summary-pair#{CONFIG["pair"]}.json"), JSON.pretty_generate(summary))
    log "pair done: ceiling #{summary["ceiling_players"] || "none"} players"
  end
  exit(summary["error"] ? 1 : 0)
end
