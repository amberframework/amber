#!/usr/bin/ruby
# Reads one session's run directories, checks that every PLAN section 4 file exists for every run,
# applies the recorded exclusion rules, and writes summary.json plus a markdown table.
#   /usr/bin/ruby analyze.rb ../AC1/<session id> [--compare-round27 ../../../results/schema_contract_r27_cloud_raw]
# Besides the throughput cells it summarizes AC1's cell kinds: the cost of TLS against the
# matching T0 cell, the TLS parameters read from captured ServerHello messages, memory per held
# idle connection, the 30-minute soak's memory over time, and server start time and memory.
require "json"

CARD_DIR = File.expand_path(ARGV.fetch(0))
ROUND28 = File.expand_path("..", __dir__)
# summary.json names the card folder relative to round28/, so a rerun on any machine writes the same bytes.
CARD_DIR_RELATIVE = CARD_DIR.start_with?("#{ROUND28}/") ? CARD_DIR.delete_prefix("#{ROUND28}/") : File.basename(CARD_DIR)
compare_index = ARGV.index("--compare-round27")
ROUND27_RAW = compare_index ? File.expand_path(ARGV.fetch(compare_index + 1)) : nil

RUN_FILES = %w[load.json cpu.json proc_stat.tsv smaps.tsv gc.tsv sockstat.tsv slab.txt per_connection.json alloc.json
               wire.json sample.pcap environment.json loadgen_proc_stat.tsv].freeze
HANDSHAKE_FILES = %w[handshake/load.json handshake/cpu.json].freeze
IDLE_FILES = %w[idle.json snapshots.json smaps.tsv proc_stat.tsv sockstat.tsv slab.txt environment.json holder.status].freeze
# holder.log holds only the holder's error output, so an empty one is the normal case.
IDLE_OPTIONAL_FILES = %w[holder.log].freeze
PROFILE_FILES = %w[perf.svg perf.folded perf.txt.gz load.json].freeze
# archive_pcaps.rb writes the manifest in the card folder (AC0/, AC1/), with paths relative to it;
# a session folder sits one level below.
PCAP_MANIFEST = [CARD_DIR, File.dirname(CARD_DIR)].map { |dir| File.join(dir, "pcap_manifest.sha256") }.find { |file| File.exist?(file) } || File.join(CARD_DIR, "pcap_manifest.sha256")
PCAP_MANIFEST_ROOT = File.dirname(PCAP_MANIFEST)
ARCHIVED_PCAPS = File.exist?(PCAP_MANIFEST) ? File.readlines(PCAP_MANIFEST, chomp: true).map { |line| line.split("  ", 2)[1] }.compact.to_h { |relative| [relative, true] } : {}
STEAL_LIMIT_PERCENT = 10.0
STEAL_LIMIT_SECONDS = 5
LOADGEN_CPU_LIMIT_PERCENT = 70.0
TLS_VERSIONS = {0x0304 => "TLS 1.3", 0x0303 => "TLS 1.2"}.freeze
TLS_CIPHERS = {0x1301 => "TLS_AES_128_GCM_SHA256", 0x1302 => "TLS_AES_256_GCM_SHA384", 0x1303 => "TLS_CHACHA20_POLY1305_SHA256"}.freeze
TLS_GROUPS = {0x001d => "X25519", 0x0017 => "secp256r1", 0x0018 => "secp384r1", 0x11ec => "X25519MLKEM768"}.freeze

def median(values)
  sorted = values.compact.sort
  return nil if sorted.empty?
  mid = sorted.size / 2
  sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
end

# Per-second busy and steal percentages from cumulative /proc/stat rows.
def cpu_percentages(path)
  rows = File.readlines(path).drop(1).map { |line| line.split("\t").map(&:to_f) }
  rows.each_cons(2).map do |before, after|
    deltas = (1..8).map { |i| after[i] - before[i] }
    total = deltas.sum
    next nil if total <= 0
    idle = deltas[3] + deltas[4]
    {"busy" => 100.0 * (total - idle) / total, "steal" => 100.0 * deltas[7] / total}
  end.compact
end

def read_json(path)
  JSON.parse(File.read(path))
end

def present?(run_dir, file)
  path = File.join(run_dir, file)
  (File.exist?(path) && File.size(path).positive?) ||
    (file.end_with?(".pcap") && ARCHIVED_PCAPS.key?(path.sub(PCAP_MANIFEST_ROOT + "/", "")))
end

# Reads the ServerHello of every TLS connection in a libpcap capture (Ethernet frames, IPv4,
# TCP from the server). Each connection's server bytes are put back in order by TCP sequence
# number (a server may split its first flight into several segments: Beryl sends the record
# header, the ServerHello and the ChangeCipherSpec separately), then the first record is read.
# Counts the negotiated version, cipher suite, key-exchange group, and whether the server
# resumed a session (a pre_shared_key extension) or ran a full handshake. A connection whose
# first captured byte is not the start of a handshake record began before the capture: skipped.
# Also counts, per connection the capture holds from ServerHello to the server's FIN, the server's
# data-carrying TCP segments and payload bytes over the whole connection (handshake, session
# ticket, HTTP response and close), and the segments that carry nothing but a 5-byte TLS record
# header (a record header written separately from its body).
def server_hellos(path)
  data = File.binread(path)
  return {} if data.bytesize < 24
  little = data[0, 4].unpack1("V") == 0xa1b2c3d4 || data[0, 4].unpack1("V") == 0xa1b23c4d
  fmt32 = little ? "V" : "N"
  link_type = data[20, 4].unpack1(fmt32)
  flows = Hash.new { |hash, key| hash[key] = {} }
  finished = {} # flows in which the server sent FIN
  offset = 24
  while offset + 16 <= data.bytesize
    captured = data[offset + 8, 4].unpack1(fmt32)
    frame = data[offset + 16, captured] || ""
    offset += 16 + captured
    ip = case link_type
         when 1 then frame[12, 2] == "\x08\x00".b ? frame[14..] : nil
         when 113 then frame[14, 2] == "\x08\x00".b ? frame[16..] : nil
         end
    next if ip.nil? || ip.bytesize < 20
    tcp = ip[(ip.getbyte(0) & 0x0f) * 4..] || ""
    next if tcp.bytesize < 20
    payload = tcp[(tcp.getbyte(12) >> 4) * 4..] || ""
    flow = [ip[16, 4], tcp[2, 2]] # client address and port
    finished[flow] = true if (tcp.getbyte(13) & 0x01) == 1
    next if payload.empty?
    sequence = tcp[4, 4].unpack1("N")
    flows[flow][sequence] ||= payload # a retransmission repeats a sequence number
  end
  counts = Hash.new(0)
  connections = []
  flows.each do |flow, segments|
    ordered = segments.sort_by { |sequence, _| sequence }
    stream = ordered.map { |_, payload| payload }.join
    next unless stream.bytesize > 9 && stream.getbyte(0) == 0x16 && stream.getbyte(5) == 0x02
    body = stream[9, stream[3, 2].unpack1("n") - 4] || ""
    cursor = 2 + 32 # legacy version, random
    session_length = body.getbyte(cursor) || 0
    cursor += 1 + session_length
    cipher = body[cursor, 2]&.unpack1("n")
    cursor += 3 # cipher suite and compression method
    extensions_length = body[cursor, 2]&.unpack1("n").to_i
    cursor += 2
    finish = cursor + extensions_length
    version = nil
    group = nil
    resumed = false
    while cursor + 4 <= [finish, body.bytesize].min
      type, length = body[cursor, 4].unpack("nn")
      value = body[cursor + 4, length] || ""
      version = value.unpack1("n") if type == 0x002b && value.bytesize >= 2
      group = value.unpack1("n") if type == 0x0033 && value.bytesize >= 2
      resumed = true if type == 0x0029
      cursor += 4 + length
    end
    key = [TLS_VERSIONS.fetch(version, format("0x%04x", version.to_i)), TLS_CIPHERS.fetch(cipher, format("0x%04x", cipher.to_i)),
           TLS_GROUPS.fetch(group, format("0x%04x", group.to_i)), resumed ? "resumed (pre_shared_key)" : "full handshake"].join(" / ")
    counts[key] += 1
    connections << {"segments" => ordered.size, "bytes" => stream.bytesize, "complete" => finished.key?(flow),
                    "header_only_segments" => ordered.count { |_, payload| payload.bytesize == 5 }}
  end
  # Server TCP segments and payload bytes per connection, over connections whose whole life
  # (ServerHello to the server's FIN) the capture holds: one request each.
  whole = connections.select { |connection| connection["complete"] }
  counts["server segments per connection (median)"] = median(whole.map { |c| c["segments"] }) unless whole.empty?
  counts["server payload bytes per connection (median)"] = median(whole.map { |c| c["bytes"] }) unless whole.empty?
  counts["server segments holding only a record header, per connection (median)"] = median(whole.map { |c| c["header_only_segments"] }) unless whole.empty?
  counts["complete connections"] = whole.size
  counts
end

def run_record(run_dir, soak)
  wanted = RUN_FILES + (soak ? [] : HANDSHAKE_FILES)
  missing = wanted.reject { |f| present?(run_dir, f) }
  if File.exist?(File.join(run_dir, "ERROR.txt"))
    failure = File.read(File.join(run_dir, "ERROR.txt")).lines.first.strip
    return {"run" => File.basename(run_dir), "excluded" => true, "exclusion_reasons" => ["run failed: #{failure}"],
            "exclusions" => [{"code" => "run_failed", "detail" => failure}]}
  end
  load = read_json(File.join(run_dir, "load.json"))
  statuses = load.fetch("statusCodeDistribution", {})
  errors = load.fetch("errorDistribution", {})
  target_cpu = cpu_percentages(File.join(run_dir, "proc_stat.tsv"))
  loadgen_cpu = cpu_percentages(File.join(run_dir, "loadgen_proc_stat.tsv"))
  steal_seconds = target_cpu.count { |s| s["steal"] > STEAL_LIMIT_PERCENT }
  loadgen_mean = loadgen_cpu.empty? ? nil : loadgen_cpu.sum { |s| s["busy"] } / loadgen_cpu.size
  # Each exclusion is a code with its detail (structured, so readers never parse a printed Hash,
  # whose format changes between Ruby versions), plus a sentence for people.
  exclusions = []
  exclusions << {"code" => "missing_files", "detail" => missing} unless missing.empty?
  non_2xx = statuses.reject { |code, _| code.start_with?("2") }
  exclusions << {"code" => "non_2xx", "detail" => non_2xx} unless non_2xx.empty?
  # Client errors (oha timeouts, resets): not in PLAN 4's list; added for AC6 and recorded as a deviation.
  exclusions << {"code" => "client_errors", "detail" => errors} unless errors.empty?
  exclusions << {"code" => "steal", "detail" => {"seconds_above_limit" => steal_seconds}} if steal_seconds > STEAL_LIMIT_SECONDS
  exclusions << {"code" => "loadgen_cpu", "detail" => {"mean_percent" => loadgen_mean.round(1)}} if loadgen_mean && loadgen_mean > LOADGEN_CPU_LIMIT_PERCENT
  counts = ->(hash) { hash.map { |k, v| "#{k} #{v}" }.join(", ") }
  reasons = exclusions.map do |e|
    case e["code"]
    when "missing_files" then "missing files: #{e["detail"].join(", ")}"
    when "non_2xx" then "non-2xx responses: #{counts.(e["detail"])}"
    when "client_errors" then "client errors: #{counts.(e["detail"])}"
    when "steal" then "target steal above #{STEAL_LIMIT_PERCENT}% for #{steal_seconds} s"
    else "load generator CPU mean #{loadgen_mean.round(1)}% above #{LOADGEN_CPU_LIMIT_PERCENT}%"
    end
  end
  cpu = read_json(File.join(run_dir, "cpu.json"))
  alloc = read_json(File.join(run_dir, "alloc.json"))
  wire = read_json(File.join(run_dir, "wire.json"))
  per_connection = read_json(File.join(run_dir, "per_connection.json"))
  smaps = File.readlines(File.join(run_dir, "smaps.tsv")).drop(1).map { |l| l.split("\t").map(&:to_f) }
  record = {
    "run" => File.basename(run_dir),
    "requests_per_second" => load.dig("summary", "requestsPerSec"),
    "p50_ms" => load.dig("latencyPercentiles", "p50").to_f * 1000,
    "p99_ms" => load.dig("latencyPercentiles", "p99").to_f * 1000,
    "completed_requests" => statuses.values.sum,
    "statuses" => statuses, "errors" => errors,
    "cpu_us_per_request" => cpu["cpu_microseconds_per_request"],
    "alloc_bytes_per_request" => alloc["bytes_per_request"],
    "wire_rx_bytes_per_request" => wire.dig("per_request", "target_rx_bytes"),
    "wire_tx_bytes_per_request" => wire.dig("per_request", "target_tx_bytes"),
    "wire_rx_packets_per_request" => wire.dig("per_request", "target_rx_packets"),
    "wire_tx_packets_per_request" => wire.dig("per_request", "target_tx_packets"),
    "peak_rss_kb" => smaps.map { |r| r[1] }.max,
    "process_bytes_per_active_connection" => per_connection["process_bytes_per_connection"],
    # AC6: the server's whole process tree (every unit's cgroup: Puma workers, the BEAM, Caddy
    # in front of a framework), CPU from cgroup usage_usec and memory as Pss summed.
    "tree_cpu_us_per_request" => cpu["tree_cpu_microseconds_per_request"],
    "main_process_cpu_us_per_request" => cpu["main_process_cpu_microseconds_per_request"],
    "unit_cpu_us_per_request" => (cpu["units"] || {}).to_h { |unit, u| [unit, u["cpu_microseconds_per_request"]] },
    "tree_pss_kb_at_rest" => per_connection.dig("process_tree", "tree_pss_kb_at_0"),
    "peak_tree_pss_kb" => per_connection.dig("process_tree", "tree_pss_kb_peak"),
    "tree_pss_bytes_per_active_connection_peak" => per_connection.dig("process_tree", "tree_pss_bytes_per_connection_peak"),
    "tree_pss_bytes_per_active_connection_steady" => per_connection.dig("process_tree", "tree_pss_bytes_per_connection_steady"),
    "unit_peak_pss_kb" => (per_connection.dig("process_tree", "units") || {}).to_h { |unit, u| [unit, u["pss_kb_peak"]] },
    "unit_processes_max" => (per_connection.dig("process_tree", "units") || {}).to_h { |unit, u| [unit, u["processes_max"]] },
    "kernel_bytes_per_active_connection" => per_connection["kernel_bytes_per_connection"],
    "target_steal_mean_percent" => target_cpu.empty? ? nil : (target_cpu.sum { |s| s["steal"] } / target_cpu.size).round(2),
    "target_busy_mean_percent" => target_cpu.empty? ? nil : (target_cpu.sum { |s| s["busy"] } / target_cpu.size).round(1),
    "loadgen_cpu_mean_percent" => loadgen_mean&.round(1),
    "loadgen_cpu_max_percent" => loadgen_cpu.map { |s| s["busy"] }.max&.round(1),
    "excluded" => !reasons.empty?, "exclusion_reasons" => reasons, "exclusions" => exclusions,
  }
  unless soak
    handshake = read_json(File.join(run_dir, "handshake", "load.json"))
    handshake_cpu = read_json(File.join(run_dir, "handshake", "cpu.json"))
    record["new_connection_requests_per_second"] = handshake.dig("summary", "requestsPerSec")
    record["new_connection_cpu_us_per_request"] = handshake_cpu["cpu_microseconds_per_request"]
    record["new_connection_errors"] = handshake.fetch("errorDistribution", {})
    full = File.join(run_dir, "full_handshake", "cpu.json")
    if File.exist?(full)
      full_cpu = read_json(full)
      record["full_handshake_cpu_us_per_connection"] = full_cpu["cpu_microseconds_per_request"]
      # Handshakes per second. Runs from 2026-12-04 on record the clients' wall time (monotonic
      # clock) in cpu.json as clients_wall_seconds, and the rate is taken from it. Earlier runs recorded only the nominal
      # -time (shorter than the clients ran), so for them the rate is all clients' connections over
      # the longest "N connections in T real seconds" that s_time reports; T is whole seconds, so it
      # reads up to about 7% low.
      clients = Dir[File.join(run_dir, "full_handshake", "s_time-*.txt")].map { |file| File.read(file)[/(\d+) connections in (\d+) real seconds/] && [$1.to_i, $2.to_i] }.compact
      record["full_handshakes_per_second"] =
        if full_cpu["clients_wall_seconds"]
          full_cpu["connections_per_second"]
        elsif !clients.empty?
          (clients.sum(&:first) / clients.map(&:last).max.to_f).round(1)
        end
      full_hellos = File.join(run_dir, "full_handshake", "tls_handshakes.pcap")
      record["full_handshake_server_hellos"] = server_hellos(full_hellos) if File.exist?(full_hellos)
    end
  end
  if soak
    # Anonymous memory (RssAnon) over the 30 minutes: the first and last five minutes, and a
    # least-squares slope, to separate retained heap from the working set.
    times = smaps.map { |r| r[0] }
    anon = smaps.map { |r| r[3] }
    start = times.first.to_f
    first = smaps.select { |r| r[0] - start <= 300 }.map { |r| r[3] }
    last = smaps.select { |r| times.last - r[0] <= 300 }.map { |r| r[3] }
    n = anon.size.to_f
    minutes = times.map { |t| (t - start) / 60.0 }
    mean_t = minutes.sum / n
    mean_a = anon.sum / n
    slope = minutes.zip(anon).sum { |t, a| (t - mean_t) * (a - mean_a) } / minutes.sum { |t| (t - mean_t)**2 }
    every_ten = smaps.each_with_index.select { |_, i| (i % 10).zero? }.map { |r, _| [(r[0] - start).round, r[1].round, r[3].round] }
    record["soak"] = {"samples" => anon.size, "anonymous_kb_first_5_min_median" => median(first), "anonymous_kb_last_5_min_median" => median(last),
                      "anonymous_kb_peak" => anon.max, "rss_kb_peak" => smaps.map { |r| r[1] }.max,
                      "anonymous_kb_slope_per_minute" => slope.round(2), "every_10_s_seconds_rss_kb_anonymous_kb" => every_ten}
  end
  hellos = File.join(run_dir, "handshake", "tls_handshakes.pcap")
  record["tls_server_hellos"] = server_hellos(hellos) if File.exist?(hellos)
  probe = File.join(run_dir, "tls_probe.txt")
  record["tls_probe_refuses_tls_1_2"] = File.read(probe).include?("refused, as required") if File.exist?(probe)
  record
end

def stats(runs, key)
  values = runs.map { |r| r[key] }.compact
  return nil if values.empty?
  {"median" => median(values), "min" => values.min, "max" => values.max, "n" => values.size}
end

ROUND27_CASE = {"P1" => "validated_json", "P2" => "validated_cbor", "P3" => "validated_cose"}.freeze

def round27_range(payload)
  return nil unless ROUND27_RAW && ROUND27_CASE[payload]
  values = Dir[File.join(ROUND27_RAW, "#{ROUND27_CASE[payload]}_r*.json")].map { |f| read_json(f).dig("summary", "requestsPerSec") }
  {"median" => median(values), "min" => values.min, "max" => values.max, "n" => values.size}
end

def idle_summary(cell_dir)
  dirs = Dir[File.join(cell_dir, "pair*-idle")].sort
  pairs = dirs.to_h do |dir|
    missing = IDLE_FILES.reject { |f| present?(dir, f) } + IDLE_OPTIONAL_FILES.reject { |f| File.exist?(File.join(dir, f)) }
    error_path = File.join(dir, "ERROR.txt")
    error = File.exist?(error_path) ? File.read(error_path).lines.first.strip : nil
    if File.exist?(File.join(dir, "idle.json"))
      # idle.json is written after every reading, so a cell that failed part way still keeps the
      # readings it took; they are reported with the error beside them.
      [File.basename(dir), read_json(File.join(dir, "idle.json")).merge("missing_files" => missing, "error" => error).compact]
    else
      [File.basename(dir), {"error" => error || "no idle.json", "missing_files" => missing}]
    end
  end
  levels = pairs.values.flat_map { |p| (p["rows"] || []).map { |r| r["label"] } }.uniq
  by_level = levels.to_h do |label|
    rows = pairs.values.flat_map { |p| (p["rows"] || []).select { |r| r["label"] == label } }
    metrics = %w[process_tree_pss process_tree_rss process_rss process_anonymous kernel_tcp_buffers kernel_slab whole_machine_mem_available_drop]
    [label, {"pairs" => rows.size, "held_by_client" => rows.map { |r| r["held_by_client"] }, "established_on_target" => rows.map { |r| r["established_on_target"] },
             "process_rss_kb" => rows.map { |r| r["process_rss_kb"] },
             "mem_available_kb" => rows.map { |r| r.dig("meminfo_kb", "MemAvailable") },
             "per_connection_bytes_median" => metrics.to_h { |m| [m, median(rows.map { |r| r.dig("per_connection_bytes", m) })] },
             "per_connection_bytes_range" => metrics.to_h { |m| v = rows.map { |r| r.dig("per_connection_bytes", m) }.compact; [m, v.empty? ? nil : [v.min, v.max]] },
             "per_connection_bytes_by_established_median" => %w[process_tree_pss kernel_slab].to_h { |m| [m, median(rows.map { |r| r.dig("per_connection_bytes_by_established", m) })] },
             "process_tree_pss_kb" => rows.map { |r| r.dig("process_tree", "pss_kb") },
             "unit_processes" => rows.map { |r| (r["process_tree_units"] || {}).to_h { |unit, u| [unit, (u["processes"] || []).map { |p| p["comm"] }] } }}]
  end
  {"kind" => "idle", "pairs" => pairs, "by_level" => by_level, "memory_stops" => pairs.to_h { |k, p| [k, p["memory_stop"]] }.compact}
end

summary = {"card_dir" => CARD_DIR_RELATIVE, "generated_at" => Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"), "cells" => {}, "idle_cells" => {}}
Dir[File.join(CARD_DIR, "T*-*")].select { |d| File.directory?(d) }.sort.each do |cell_dir|
  cell = File.basename(cell_dir)
  if cell.include?("-idle-")
    summary["idle_cells"][cell] = idle_summary(cell_dir)
    next
  end
  soak = cell.include?("-soak")
  runs = Dir[File.join(cell_dir, "pair*-run*")].sort.map { |d| run_record(d, soak) }
  kept = runs.reject { |r| r["excluded"] }
  profiles = Dir[File.join(cell_dir, "pair*-profile")].sort.to_h do |d|
    [File.basename(d), PROFILE_FILES.reject { |f| File.exist?(File.join(d, f)) }]
  end
  pairs = kept.group_by { |r| r["run"][/pair\d+/] }.to_h { |pair, rs| [pair, median(rs.map { |r| r["requests_per_second"] })] }
  payload = cell.split("-")[2]
  hellos = Hash.new(0)
  runs.each { |r| (r["tls_server_hellos"] || {}).each { |k, v| hellos["oha new connections: #{k}"] += v unless k.include?("median") } }
  runs.each { |r| (r["full_handshake_server_hellos"] || {}).each { |k, v| hellos["openssl s_time -new: #{k}"] += v unless k.include?("median") } }
  # Per-connection medians (segments, payload bytes, header-only segments) become the median of runs.
  {"tls_server_hellos" => "oha new connections", "full_handshake_server_hellos" => "openssl s_time -new"}.each do |field, source|
    keys = runs.flat_map { |r| (r[field] || {}).keys }.uniq.select { |k| k.include?("(median)") }
    keys.each do |key|
      values = runs.map { |r| (r[field] || {})[key] }.compact
      hellos["#{source}: #{key.sub("(median)", "(median of runs)")}"] = median(values) unless values.empty?
    end
  end
  summary["cells"][cell] = {
    "runs" => runs, "runs_total" => runs.size, "runs_kept" => kept.size,
    "profiles_missing_files" => profiles,
    "per_pair_median_requests_per_second" => pairs,
    "per_pair_median_cpu_us_per_request" => kept.group_by { |r| r["run"][/pair\d+/] }.to_h { |pair, rs| [pair, median(rs.map { |r| r["cpu_us_per_request"] })] },
    "tls_server_hellos" => hellos,
    "tls_probes_refusing_tls_1_2" => runs.map { |r| r["tls_probe_refuses_tls_1_2"] }.compact,
  }
  %w[requests_per_second p50_ms p99_ms cpu_us_per_request alloc_bytes_per_request wire_rx_bytes_per_request wire_tx_bytes_per_request
     wire_rx_packets_per_request wire_tx_packets_per_request peak_rss_kb process_bytes_per_active_connection kernel_bytes_per_active_connection
     new_connection_requests_per_second new_connection_cpu_us_per_request full_handshake_cpu_us_per_connection full_handshakes_per_second loadgen_cpu_max_percent target_steal_mean_percent target_busy_mean_percent
     tree_cpu_us_per_request main_process_cpu_us_per_request tree_pss_kb_at_rest peak_tree_pss_kb tree_pss_bytes_per_active_connection_peak tree_pss_bytes_per_active_connection_steady].each do |key|
    summary["cells"][cell][key] = stats(kept, key)
  end
  # Per unit of the server (the framework, and Caddy in the Caddy row): CPU per request and peak Pss.
  units = kept.flat_map { |r| (r["unit_cpu_us_per_request"] || {}).keys }.uniq
  summary["cells"][cell]["units"] = units.to_h do |unit|
    [unit, {"cpu_us_per_request" => stats(kept.map { |r| {"v" => (r["unit_cpu_us_per_request"] || {})[unit]} }, "v"),
            "peak_pss_kb" => stats(kept.map { |r| {"v" => (r["unit_peak_pss_kb"] || {})[unit]} }, "v"),
            "processes_max" => kept.map { |r| (r["unit_processes_max"] || {})[unit] }.compact.max}]
  end
  summary["cells"][cell]["soak"] = kept.map { |r| r["soak"].merge("run" => r["run"]) } if soak
  summary["cells"][cell]["round27_requests_per_second"] = round27_range(payload)
end

# The cost of encryption: each T1 cell against the T0 cell with the same chain, payload,
# connections, routes and binary (PLAN section 7, AC1: "the encryption cost as a percentage of T0").
summary["cells"].each do |cell, c|
  next unless cell.start_with?("T1-")
  plain = summary["cells"][cell.sub(/\AT1-/, "T0-")]
  next unless plain
  pct = ->(key) do
    a = c.dig(key, "median")
    b = plain.dig(key, "median")
    a && b && b != 0 ? (100.0 * (a - b) / b).round(1) : nil
  end
  c["encryption_cost_vs_T0"] = {
    "t0_cell" => cell.sub(/\AT1-/, "T0-"),
    "requests_per_second_change_percent" => pct.("requests_per_second"),
    "cpu_us_per_request_change_percent" => pct.("cpu_us_per_request"),
    "cpu_us_per_request_added" => c.dig("cpu_us_per_request", "median") && plain.dig("cpu_us_per_request", "median") ? (c.dig("cpu_us_per_request", "median") - plain.dig("cpu_us_per_request", "median")).round(2) : nil,
    "gc_heap_alloc_bytes_per_request_change_percent" => pct.("alloc_bytes_per_request"), # Crystal GC heap only: OpenSSL allocates with malloc, outside it
    "wire_rx_bytes_per_request_added" => c.dig("wire_rx_bytes_per_request", "median") && plain.dig("wire_rx_bytes_per_request", "median") ? (c.dig("wire_rx_bytes_per_request", "median") - plain.dig("wire_rx_bytes_per_request", "median")).round(1) : nil,
    "wire_tx_bytes_per_request_added" => c.dig("wire_tx_bytes_per_request", "median") && plain.dig("wire_tx_bytes_per_request", "median") ? (c.dig("wire_tx_bytes_per_request", "median") - plain.dig("wire_tx_bytes_per_request", "median")).round(1) : nil,
    "new_connection_cpu_us_per_request_t1" => c.dig("new_connection_cpu_us_per_request", "median"),
    "new_connection_cpu_us_per_request_t0" => plain.dig("new_connection_cpu_us_per_request", "median"),
  }
end

# PLAN 11a.3c: the load generator drives a 4-vCPU static responder before the cells
# (pairs/pair<k>/calibration/load-c16.json and load-c64.json) and must reach at least three times the
# highest requests per second the $4 target reaches. Ratio per pair: the responder's best (16 or 64
# connections) over the highest kept run on that pair's target.
summary["calibration"] = Dir[File.join(CARD_DIR, "pairs", "pair*", "calibration")].sort.to_h do |dir|
  pair = File.basename(File.dirname(dir))
  responder = %w[c16 c64].to_h do |level|
    file = File.join(dir, "load-#{level}.json")
    [level, File.exist?(file) ? read_json(file).dig("summary", "requestsPerSec") : nil]
  end
  best_responder = responder.values.compact.max
  best_target = summary["cells"].values.flat_map { |c| c["runs"].select { |r| r["run"].start_with?("#{pair}-") && !r["excluded"] }.map { |r| r["requests_per_second"] } }.compact.max
  ratio = best_responder && best_target && best_target > 0 ? (best_responder / best_target).round(2) : nil
  [pair, {"responder_requests_per_second" => responder, "highest_kept_target_requests_per_second" => best_target,
          "ratio" => ratio, "meets_three_times" => ratio ? ratio >= 3.0 : nil}]
end

# Server starts: seconds until listening and memory at rest, per variant (route tables included).
starts = Dir[File.join(CARD_DIR, "server_starts-pair*.jsonl")].flat_map { |f| File.readlines(f).map { |l| JSON.parse(l) } }
summary["server_starts"] = starts.group_by { |s| [s["unit"], s["variant"]].join(" ") }.to_h do |key, rows|
  rss = rows.map { |r| r["at_rest"][/Rss:(\d+)/, 1]&.to_i }
  anon = rows.map { |r| r["at_rest"][/Anonymous:(\d+)/, 1]&.to_i }
  [key, {"starts" => rows.size, "seconds_until_listening_including_ssh_median" => median(rows.map { |r| r["seconds_until_listening_including_ssh"] }),
         "rss_kb_at_rest_median" => median(rss), "anonymous_kb_at_rest_median" => median(anon)}]
end

# Servers that died between runs and were started again (AC6: killed for running out of memory, for one).
summary["server_deaths"] = Dir[File.join(CARD_DIR, "server_deaths-pair*.jsonl")].sort.flat_map do |file|
  File.readlines(file).map { |line| JSON.parse(line).merge("pair" => File.basename(file)[/pair\d+/]) }
end

# Link proof per binary: undefined-symbol counts per C library family (build/<label>/).
summary["link_proof"] = Dir[File.join(CARD_DIR, "build", "*", "link-symbol-families.tsv")].sort.to_h do |f|
  [File.basename(File.dirname(f)), File.readlines(f).to_h { |l| k, v = l.split("\t"); [k, v.to_i] }.merge(
    "needed" => File.read(File.join(File.dirname(f), "link-needed.txt")).scan(/\[(.+?)\]/).flatten,
    "runpath" => File.read(File.join(File.dirname(f), "link-readelf.txt"))[/(RUNPATH|RPATH).*\[(.*)\]/, 2])]
end

File.write(File.join(CARD_DIR, "summary.json"), JSON.pretty_generate(summary) + "\n")

fmt = ->(value, digits = 0) { value.nil? ? "n/a" : (digits.zero? ? value.round.to_s.reverse.scan(/\d{1,3}/).join(",").reverse.then { |s| value.negative? ? "-#{s}" : s } : format("%.#{digits}f", value)) }
mib = ->(kb) { kb.nil? ? "n/a" : format("%.1f", kb / 1024.0) }
lines = []
lines << "| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |"
lines << "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
summary["cells"].each do |cell, c|
  rps = c["requests_per_second"] || {}
  cost = c["encryption_cost_vs_T0"] || {}
  signed = ->(v) { v.nil? ? "" : format("%+.1f%%", v) }
  lines << "| #{cell} | #{c["runs_kept"]}/#{c["runs_total"]} | #{fmt.(rps["median"])} | #{fmt.(rps["min"])}-#{fmt.(rps["max"])} | " \
           "#{fmt.(c.dig("p50_ms", "median"), 3)} | #{fmt.(c.dig("p99_ms", "median"), 3)} | #{fmt.(c.dig("cpu_us_per_request", "median"), 1)} | " \
           "#{signed.(cost["cpu_us_per_request_change_percent"])} | #{signed.(cost["requests_per_second_change_percent"])} | " \
           "#{fmt.(c.dig("alloc_bytes_per_request", "median"))} | #{fmt.(c.dig("wire_rx_bytes_per_request", "median"))}/#{fmt.(c.dig("wire_tx_bytes_per_request", "median"))} | " \
           "#{fmt.(c.dig("new_connection_cpu_us_per_request", "median"), 1)} | #{fmt.(c.dig("full_handshake_cpu_us_per_connection", "median"), 1)} | #{mib.(c.dig("peak_rss_kb", "median"))} (#{mib.(c.dig("peak_rss_kb", "min"))}-#{mib.(c.dig("peak_rss_kb", "max"))}) |"
end
unless summary["idle_cells"].empty?
  lines << ""
  lines << "| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |"
  lines << "|---|---|---|---|---:|---:|---:|---:|"
  summary["idle_cells"].each do |cell, c|
    c["by_level"].each do |label, l|
      m = l["per_connection_bytes_median"]
      lines << "| #{cell} | #{label} | #{l["held_by_client"].join(" / ")} | #{l["established_on_target"].join(" / ")} | #{fmt.(m["process_rss"])} | " \
               "#{fmt.(m["kernel_tcp_buffers"])} | #{fmt.(m["kernel_slab"])} | #{fmt.(m["whole_machine_mem_available_drop"])} |"
    end
  end
end
File.write(File.join(CARD_DIR, "summary_table.md"), lines.join("\n") + "\n")
puts lines
summary["cells"].each do |cell, c|
  c["runs"].select { |r| r["excluded"] }.each { |r| puts "EXCLUDED #{cell} #{r["run"]}: #{r["exclusion_reasons"].join("; ")}" }
  c["profiles_missing_files"].each { |p, m| puts "PROFILE #{cell} #{p} missing #{m.join(", ")}" unless m.empty? }
  puts "#{cell} TLS ServerHellos: #{c["tls_server_hellos"]}" unless c["tls_server_hellos"].empty?
end
summary["calibration"].each { |pair, c| puts "CALIBRATION #{pair}: responder #{c["responder_requests_per_second"].values.compact.max&.round}/s, target best #{c["highest_kept_target_requests_per_second"]&.round}/s, ratio #{c["ratio"]}#{c["meets_three_times"] == false ? " (under 3x)" : ""}" }
summary["idle_cells"].each { |cell, c| c["pairs"].each { |p, d| puts "IDLE #{cell} #{p}: #{d["error"] || "missing #{d["missing_files"]}"}" if d["error"] || !d["missing_files"].empty? } }
