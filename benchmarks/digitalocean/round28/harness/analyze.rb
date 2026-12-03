#!/usr/bin/ruby
# Reads one card's run directories, checks that every PLAN section 4 file exists for every run,
# applies the recorded exclusion rules, and writes summary.json plus a markdown table.
#   /usr/bin/ruby analyze.rb ../AC0 [--compare-round27 ../../../results/schema_contract_r27_cloud_raw]
require "json"

CARD_DIR = File.expand_path(ARGV.fetch(0))
compare_index = ARGV.index("--compare-round27")
ROUND27_RAW = compare_index ? File.expand_path(ARGV.fetch(compare_index + 1)) : nil

RUN_FILES = %w[load.json cpu.json proc_stat.tsv smaps.tsv gc.tsv sockstat.tsv slab.txt per_connection.json alloc.json
               wire.json sample.pcap environment.json loadgen_proc_stat.tsv handshake/load.json handshake/cpu.json].freeze
PROFILE_FILES = %w[perf.svg perf.folded perf.txt.gz load.json].freeze
PCAP_MANIFEST = File.join(CARD_DIR, "pcap_manifest.sha256")
STEAL_LIMIT_PERCENT = 10.0
STEAL_LIMIT_SECONDS = 5
LOADGEN_CPU_LIMIT_PERCENT = 70.0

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

def run_record(run_dir)
  # Packet samples move to the vault after a session; the committed manifest names each one.
  archived = File.exist?(PCAP_MANIFEST) ? File.read(PCAP_MANIFEST) : ""
  missing = RUN_FILES.reject do |f|
    path = File.join(run_dir, f)
    (File.exist?(path) && File.size(path).positive?) ||
      (f == "sample.pcap" && archived.include?(" #{path.sub(CARD_DIR + "/", "")}"))
  end
  load = read_json(File.join(run_dir, "load.json"))
  statuses = load.fetch("statusCodeDistribution", {})
  errors = load.fetch("errorDistribution", {})
  target_cpu = cpu_percentages(File.join(run_dir, "proc_stat.tsv"))
  loadgen_cpu = cpu_percentages(File.join(run_dir, "loadgen_proc_stat.tsv"))
  steal_seconds = target_cpu.count { |s| s["steal"] > STEAL_LIMIT_PERCENT }
  loadgen_mean = loadgen_cpu.empty? ? nil : loadgen_cpu.sum { |s| s["busy"] } / loadgen_cpu.size
  reasons = []
  reasons << "missing files: #{missing.join(", ")}" unless missing.empty?
  reasons << "non-2xx responses: #{statuses.reject { |code, _| code.start_with?("2") }}" if statuses.keys.any? { |code| !code.start_with?("2") }
  reasons << "client errors: #{errors}" unless errors.empty?
  reasons << "target steal above #{STEAL_LIMIT_PERCENT}% for #{steal_seconds} s" if steal_seconds > STEAL_LIMIT_SECONDS
  reasons << "load generator CPU mean #{loadgen_mean.round(1)}% above #{LOADGEN_CPU_LIMIT_PERCENT}%" if loadgen_mean && loadgen_mean > LOADGEN_CPU_LIMIT_PERCENT
  cpu = read_json(File.join(run_dir, "cpu.json"))
  alloc = read_json(File.join(run_dir, "alloc.json"))
  wire = read_json(File.join(run_dir, "wire.json"))
  per_connection = read_json(File.join(run_dir, "per_connection.json"))
  handshake = read_json(File.join(run_dir, "handshake", "load.json"))
  handshake_cpu = read_json(File.join(run_dir, "handshake", "cpu.json"))
  smaps = File.readlines(File.join(run_dir, "smaps.tsv")).drop(1).map { |l| l.split("\t")[1].to_i }
  {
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
    "peak_rss_kb" => smaps.max,
    "process_bytes_per_active_connection" => per_connection["process_bytes_per_connection"],
    "kernel_bytes_per_active_connection" => per_connection["kernel_bytes_per_connection"],
    "target_steal_mean_percent" => target_cpu.empty? ? nil : (target_cpu.sum { |s| s["steal"] } / target_cpu.size).round(2),
    "target_busy_mean_percent" => target_cpu.empty? ? nil : (target_cpu.sum { |s| s["busy"] } / target_cpu.size).round(1),
    "loadgen_cpu_mean_percent" => loadgen_mean&.round(1),
    "loadgen_cpu_max_percent" => loadgen_cpu.map { |s| s["busy"] }.max&.round(1),
    "new_connection_requests_per_second" => handshake.dig("summary", "requestsPerSec"),
    "new_connection_cpu_us_per_request" => handshake_cpu["cpu_microseconds_per_request"],
    "excluded" => !reasons.empty?, "exclusion_reasons" => reasons,
  }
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

summary = {"card_dir" => CARD_DIR, "generated_at" => Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"), "cells" => {}}
cell_dirs = Dir[File.join(CARD_DIR, "T*-*")].select { |d| File.directory?(d) }.sort
cell_dirs.each do |cell_dir|
  cell = File.basename(cell_dir)
  run_dirs = Dir[File.join(cell_dir, "pair*-run*")].sort
  runs = run_dirs.map { |d| run_record(d) }
  kept = runs.reject { |r| r["excluded"] }
  profiles = Dir[File.join(cell_dir, "pair*-profile")].sort.to_h do |d|
    [File.basename(d), PROFILE_FILES.reject { |f| File.exist?(File.join(d, f)) }]
  end
  pairs = kept.group_by { |r| r["run"][/pair\d+/] }.to_h { |pair, rs| [pair, median(rs.map { |r| r["requests_per_second"] })] }
  payload = cell.split("-")[2]
  summary["cells"][cell] = {
    "runs" => runs, "runs_total" => runs.size, "runs_kept" => kept.size,
    "profiles_missing_files" => profiles,
    "per_pair_median_requests_per_second" => pairs,
    "requests_per_second" => stats(kept, "requests_per_second"),
    "p50_ms" => stats(kept, "p50_ms"), "p99_ms" => stats(kept, "p99_ms"),
    "cpu_us_per_request" => stats(kept, "cpu_us_per_request"),
    "alloc_bytes_per_request" => stats(kept, "alloc_bytes_per_request"),
    "wire_rx_bytes_per_request" => stats(kept, "wire_rx_bytes_per_request"),
    "wire_tx_bytes_per_request" => stats(kept, "wire_tx_bytes_per_request"),
    "peak_rss_kb" => stats(kept, "peak_rss_kb"),
    "process_bytes_per_active_connection" => stats(kept, "process_bytes_per_active_connection"),
    "kernel_bytes_per_active_connection" => stats(kept, "kernel_bytes_per_active_connection"),
    "new_connection_requests_per_second" => stats(kept, "new_connection_requests_per_second"),
    "new_connection_cpu_us_per_request" => stats(kept, "new_connection_cpu_us_per_request"),
    "loadgen_cpu_max_percent" => stats(kept, "loadgen_cpu_max_percent"),
    "target_steal_mean_percent" => stats(kept, "target_steal_mean_percent"),
    "round27_requests_per_second" => round27_range(payload),
  }
end

File.write(File.join(CARD_DIR, "summary.json"), JSON.pretty_generate(summary) + "\n")

fmt = ->(value, digits = 0) { value.nil? ? "n/a" : (digits.zero? ? value.round.to_s.reverse.scan(/\d{1,3}/).join(",").reverse : format("%.#{digits}f", value)) }
lines = []
lines << "| Cell | Runs kept | Median req/s | Range | Round 27 median (range) | p50 ms | p99 ms | CPU µs/req | Alloc B/req | Wire in/out B/req | Peak RSS MiB |"
lines << "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
summary["cells"].each do |cell, c|
  rps = c["requests_per_second"] || {}
  r27 = c["round27_requests_per_second"]
  lines << "| #{cell} | #{c["runs_kept"]}/#{c["runs_total"]} | #{fmt.(rps["median"])} | #{fmt.(rps["min"])}-#{fmt.(rps["max"])} | " \
           "#{r27 ? "#{fmt.(r27["median"])} (#{fmt.(r27["min"])}-#{fmt.(r27["max"])})" : "n/a"} | " \
           "#{fmt.(c.dig("p50_ms", "median"), 3)} | #{fmt.(c.dig("p99_ms", "median"), 3)} | #{fmt.(c.dig("cpu_us_per_request", "median"), 1)} | " \
           "#{fmt.(c.dig("alloc_bytes_per_request", "median"))} | #{fmt.(c.dig("wire_rx_bytes_per_request", "median"))}/#{fmt.(c.dig("wire_tx_bytes_per_request", "median"))} | " \
           "#{fmt.((c.dig("peak_rss_kb", "max") || 0) / 1024.0, 1)} |"
end
File.write(File.join(CARD_DIR, "summary_table.md"), lines.join("\n") + "\n")
puts lines
summary["cells"].each do |cell, c|
  bad = c["runs"].select { |r| r["excluded"] }
  bad.each { |r| puts "EXCLUDED #{cell} #{r["run"]}: #{r["exclusion_reasons"].join("; ")}" }
  c["profiles_missing_files"].each { |p, m| puts "PROFILE #{cell} #{p} missing #{m.join(", ")}" unless m.empty? }
  puts "#{cell} per-pair medians: #{c["per_pair_median_requests_per_second"].transform_values { |v| v&.round }}"
end
