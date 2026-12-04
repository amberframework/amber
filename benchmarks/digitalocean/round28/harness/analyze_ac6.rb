#!/usr/bin/ruby
# AC6's cross-framework table from every AC6 session (run analyze.rb on each session first).
#   /usr/bin/ruby analyze_ac6.rb [../AC6/<session id> ...]   # default: every ../AC6/ac6-* session but smoke ones
# Writes ../AC6/combined.json and ../AC6/cross_framework_table.md.
#
# Rows are framework x front ("own": the framework's own TLS 1.3 server; "caddy": Caddy
# terminates TLS 1.3 and proxies HTTP/1.1 on loopback). Each figure pools the kept runs of that
# row's cells over every session and pair that ran it (the amber row also runs, as a same-droplet
# reference, in every peer session) and gives the median and range. CPU per request and memory
# cover the server's whole process tree: every process of the framework's systemd unit, plus
# Caddy's in the Caddy row (each reported apart in combined.json). Allocation per request is
# measured only for the Crystal workload server (the amber rows); n/a elsewhere.
require "json"

ROUND28 = File.expand_path("..", __dir__)
AC6 = File.join(ROUND28, "AC6")
PEERS = %w[go-nethttp node-fastify rails-puma phoenix-bandit kemal].freeze
AMBER = "amber"
# The row of record for the PLAN 8 bar is the app `amber new --tls` generates: a full Amber stack, like
# each peer's. The benchmark server (router and schema path, no pipes, a raw P0 handler) is a secondary row.
AMBER_ROWS = ["amber-generated", "amber"].freeze
ORDER = AMBER_ROWS + PEERS
LABELS = {"amber-generated" => "Amber, as generated (`amber new --tls`)",
          "amber" => "Amber core (benchmark server, no pipes)"}.freeze
label = ->(framework) { LABELS.fetch(framework, framework) }
# Sessions whose rows were measured again: SESSION => {rows superseded, the session of record, why}.
# A superseded row is kept in the session folder and listed in the Sessions table, but left out of
# every figure; the session's other cells (the amber reference cells) still count.
SUPERSEDED = {
  "ac6-202612040925" => {"rows" => ["amber-generated"], "by" => "AMBER_GENERATED_SESSION_OF_RECORD",
                         "why" => "built from amber_cli c01ca63 and Amber 6f49f147 (session build.json), before the generated defaults were final (no keep-alive or request deadlines); re-measured with amber_cli main 1fb6bb49 (amber_cli#96) and Amber v2.0.0-beta.18"},
}.freeze
superseded = ->(id, framework) { SUPERSEDED.fetch(id, {}).fetch("rows", []).include?(framework) }
PAYLOADS = %w[P0 P1].freeze
CONNECTIONS = [16, 256].freeze

def median(values)
  sorted = values.compact.sort
  return nil if sorted.empty?
  mid = sorted.size / 2
  sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
end

def stats(values)
  values = values.compact
  return nil if values.empty?
  {"median" => median(values), "min" => values.min, "max" => values.max, "n" => values.size}
end

sessions = ARGV.empty? ? Dir[File.join(AC6, "ac6-*")].select { |d| File.directory?(d) } : ARGV.map { |a| File.expand_path(a) }
running = sessions.reject { |dir| File.exist?(File.join(dir, "session", "session.json")) }
warn "skipping sessions still running (no session/session.json): #{running.map { |d| File.basename(d) }.join(", ")}" unless running.empty?
sessions = (sessions - running).sort.reject do |dir|
  plan = File.exist?(File.join(dir, "session", "session.json")) ? JSON.parse(File.read(File.join(dir, "session", "session.json"))) : {}
  ARGV.empty? && plan["cells_file"].to_s.include?("smoke")
end
abort "no AC6 sessions found" if sessions.empty?

# Every kept run of every throughput cell, and every idle cell's pair records, keyed by row.
runs = Hash.new { |h, k| h[k] = [] } # [framework, front, payload, connections] => [run records with session and pair]
# Runs excluded only because oha reported client timeouts (every response it did get was 2xx): kept
# apart, so a server that times out a few connections in every run still has a labeled figure.
timeout_only = Hash.new { |h, k| h[k] = [] }
idle = Hash.new { |h, k| h[k] = [] } # [framework, front] => [pair records]
excluded = Hash.new { |h, k| h[k] = [] }
session_records = []
calibration = [] # PLAN 11a.3c per pair: responder req/s over the target's highest kept req/s
reference = Hash.new { |h, k| h[k] = {} } # session => {[framework, front, payload, connections] => cell summary}
at_rest = Hash.new { |h, k| h[k] = [] } # [framework, front] => process tree Pss (kB) of each fresh server start, before any load
sessions.each do |dir|
  summary_path = File.join(dir, "summary.json")
  abort "#{dir}: no summary.json; run analyze.rb on it first" unless File.exist?(summary_path)
  summary = JSON.parse(File.read(summary_path))
  session = JSON.parse(File.read(File.join(dir, "session", "session.json")))
  id = File.basename(dir)
  cleanup = File.join(dir, "cleanup", "doctl-after.txt")
  cleanup_text = File.exist?(cleanup) ? File.read(cleanup) : ""
  # The owned listing is the block after the first "$ doctl" line up to the VPC line: a header only.
  owned = cleanup_text.split("this session's VPC remaining")[0].to_s.lines.drop_while { |l| !l.start_with?("$ doctl") }.drop(1).reject { |l| l.strip.empty? }
  session_records << {
    "session" => id, "cells_file" => session["cells_file"], "amber_commit" => session["amber_commit"], "pairs" => session.dig("plan", "pairs"),
    "frameworks_built" => (session["frameworks"] || {}).to_h { |name, f| [name, {"tarball_sha256" => f["tarball_sha256"], "build_seconds" => f["build_seconds"], "run_dir" => f["run_dir"]}] },
    "frameworks_failed" => session["frameworks_failed"] || {},
    "binaries" => (session["binaries"] || {}).to_h { |label, b| [label, {"compiler" => b["compiler"], "build_flags" => b["build_flags"]}] },
    "superseded" => SUPERSEDED[id],
    "wall_hours" => session["wall_hours"], "droplet_hours" => session["droplet_hours"], "estimated_cost_usd" => session["estimated_cost_usd"],
    "prices" => session["prices"], "error" => session["error"], "cleanup_error" => session["cleanup_error"],
    "server_deaths" => (summary["server_deaths"] || []).map { |d| {"variant" => d["variant"], "pair" => d["pair"], "noticed_before" => d["noticed_before"], "at" => d["at"], "out_of_memory" => d["journal"].to_s.match?(/oom/i)} },
    "cleanup_listing_rows_after_header" => owned.size > 1 ? owned.drop(1).map(&:strip) : [],
    "cleanup_verified" => session["cleanup_error"].nil? && owned.size <= 1 && cleanup_text.include?("this session's VPC remaining: none"),
  }
  (summary["calibration"] || {}).each do |pair, c|
    calibration << {"session" => id, "pair" => pair}.merge(c)
  end
  Dir[File.join(dir, "server_starts-pair*.jsonl")].each do |file|
    File.readlines(file).each do |line|
      start = JSON.parse(line)
      next unless start["unit"] == "amber-bench" && start.dig("tree_at_rest", "pss_kb")
      framework, front = start["variant"].to_s.split("/")
      next if superseded.(id, framework)
      at_rest[[framework, front]] << start.dig("tree_at_rest", "pss_kb")
    end
  end
  summary.fetch("cells").each do |cell, c|
    framework_front = cell.match(/\AT1-(.+)-(own|caddy)-(P\d)-C(\d+)-R1002\z/)
    next unless framework_front
    next if superseded.(id, framework_front[1])
    key = [framework_front[1], framework_front[2], framework_front[3], framework_front[4].to_i]
    c["runs"].each do |r|
      # analyze.rb records each exclusion as a code with its detail; a run excluded only for oha
      # client timeouts keeps a labeled figure of its own.
      timeouts_only = r["exclusions"].to_a.any? && r["exclusions"].all? { |e| e["code"] == "client_errors" && e["detail"].keys == ["timeout"] }
      if r["excluded"] && timeouts_only && r["requests_per_second"]
        timeout_only[key] << r.merge("session" => id, "pair" => "#{id}/#{r["run"][/pair\d+/]}")
        excluded[key] << {"session" => id, "run" => r["run"], "reasons" => r["exclusion_reasons"]}
      elsif r["excluded"]
        excluded[key] << {"session" => id, "run" => r["run"], "reasons" => r["exclusion_reasons"]}
      else
        runs[key] << r.merge("session" => id, "pair" => "#{id}/#{r["run"][/pair\d+/]}")
      end
    end
    reference[id][key] = c
  end
  summary.fetch("idle_cells").each do |cell, c|
    m = cell.match(/\AT1-(.+)-(own|caddy)-idle-R1002\z/)
    next unless m
    next if superseded.(id, m[1])
    c["pairs"].each do |pair, p|
      row = (p["rows"] || []).find { |r| r["label"].start_with?("AT 1000") } || (p["rows"] || []).find { |r| r["label"].start_with?("STOPPED") }
      idle[[m[1], m[2]]] << {"session" => id, "pair" => pair, "error" => p["error"], "outcome" => p["outcome"], "row" => row}.compact
    end
  end
end

metric = ->(list, key) { stats(list.map { |r| r[key] }) }

rows = {}
(runs.keys + timeout_only.keys).map { |f, front, _, _| [f, front] }.uniq.each do |framework, front|
  row = {"framework" => framework, "front" => front, "cells" => {}}
  PAYLOADS.product(CONNECTIONS).each do |payload, connections|
    list = runs[[framework, front, payload, connections]]
    next if list.empty? && timeout_only[[framework, front, payload, connections]].empty?
    row["cells"]["#{payload}-C#{connections}"] = {
      "runs_kept" => list.size, "runs_excluded" => excluded[[framework, front, payload, connections]].size,
      "pairs" => list.map { |r| r["pair"] }.uniq.size, "sessions" => list.map { |r| r["session"] }.uniq,
      "requests_per_second" => metric.(list, "requests_per_second"), "p50_ms" => metric.(list, "p50_ms"), "p99_ms" => metric.(list, "p99_ms"),
      "cpu_us_per_request" => metric.(list, "tree_cpu_us_per_request"),
      "cpu_us_per_request_by_unit" => list.flat_map { |r| (r["unit_cpu_us_per_request"] || {}).keys }.uniq.to_h { |u| [u, stats(list.map { |r| (r["unit_cpu_us_per_request"] || {})[u] })] },
      "peak_tree_pss_kb" => metric.(list, "peak_tree_pss_kb"), "tree_pss_kb_at_rest" => metric.(list, "tree_pss_kb_at_rest"),
      "peak_pss_kb_by_unit" => list.flat_map { |r| (r["unit_peak_pss_kb"] || {}).keys }.uniq.to_h { |u| [u, stats(list.map { |r| (r["unit_peak_pss_kb"] || {})[u] })] },
      "tree_pss_bytes_per_busy_connection_peak_vs_previous_run" => metric.(list, "tree_pss_bytes_per_active_connection_peak"),
      # (median peak tree Pss during the runs - median tree Pss of a fresh server at rest) / connections.
      "tree_pss_kb_fresh_start_median" => median(at_rest[[framework, front]]),
      "tree_pss_bytes_per_busy_connection_peak" => (peak = median(list.map { |r| r["peak_tree_pss_kb"] })) && (rest = median(at_rest[[framework, front]])) ? {"median" => ((peak - rest) * 1024.0 / connections).round} : nil,
      "wire_rx_bytes_per_request" => metric.(list, "wire_rx_bytes_per_request"), "wire_tx_bytes_per_request" => metric.(list, "wire_tx_bytes_per_request"),
      "alloc_bytes_per_request" => framework.start_with?("amber") && !framework.end_with?("generated") ? metric.(list, "alloc_bytes_per_request") : nil,
      "per_pair_median_cpu_us_per_request" => list.group_by { |r| r["pair"] }.to_h { |pair, rs| [pair, median(rs.map { |r| r["tree_cpu_us_per_request"] })] },
      "excluded_runs" => excluded[[framework, front, payload, connections]],
      "runs_excluded_only_for_client_timeouts" => timeout_only[[framework, front, payload, connections]].size,
      "client_timeouts_per_run" => timeout_only[[framework, front, payload, connections]].map { |r| r.dig("errors", "timeout") },
      "with_timeout_runs" => (all = list + timeout_only[[framework, front, payload, connections]]) && {
        "runs" => all.size, "requests_per_second" => metric.(all, "requests_per_second"), "p99_ms" => metric.(all, "p99_ms"),
        "cpu_us_per_request" => metric.(all, "tree_cpu_us_per_request"), "peak_tree_pss_kb" => metric.(all, "peak_tree_pss_kb"),
        "tree_pss_bytes_per_busy_connection_peak" => (peak_all = median(all.map { |r| r["peak_tree_pss_kb"] })) && (rest_all = median(at_rest[[framework, front]])) ? {"median" => ((peak_all - rest_all) * 1024.0 / connections).round} : nil},
    }
  end
  idle_rows = idle[[framework, front]]
  unless idle_rows.empty?
    by = ->(path) { stats(idle_rows.map { |p| p["row"]&.dig(*path) }) }
    row["idle_1000"] = {
      "pairs" => idle_rows.size, "held_by_client" => idle_rows.map { |p| p.dig("row", "held_by_client") }, "established_on_target" => idle_rows.map { |p| p.dig("row", "established_on_target") },
      "tree_pss_bytes_per_connection" => by.(%w[per_connection_bytes process_tree_pss]),
      "tree_pss_bytes_per_established_connection" => by.(%w[per_connection_bytes_by_established process_tree_pss]),
      "kernel_slab_bytes_per_connection" => by.(%w[per_connection_bytes kernel_slab]),
      # Seconds the oldest held connection had been open at the reading (from the holder start); a
      # server with a keep-alive timeout closes connections held longer, so this stays below it.
      "seconds_since_holder_started_at_reading" => by.(%w[seconds_since_holder_started]),
      "kernel_tcp_buffer_bytes_per_connection" => by.(%w[per_connection_bytes kernel_tcp_buffers]),
      "whole_machine_bytes_per_connection" => by.(%w[per_connection_bytes whole_machine_mem_available_drop]),
      "errors" => idle_rows.map { |p| p["error"] }.compact,
    }
  end
  rows["#{framework}/#{front}"] = row
end

# The five peers' median per column (each peer's median), and Amber's position against it.
COLUMNS = {
  "cpu_us_per_request" => ->(cell) { cell&.dig("cpu_us_per_request", "median") },
  "tree_pss_bytes_per_busy_connection_peak" => ->(cell) { cell&.dig("tree_pss_bytes_per_busy_connection_peak", "median") },
  "peak_tree_pss_kb" => ->(cell) { cell&.dig("peak_tree_pss_kb", "median") },
  "requests_per_second" => ->(cell) { cell&.dig("requests_per_second", "median") },
  "p50_ms" => ->(cell) { cell&.dig("p50_ms", "median") },
  "p99_ms" => ->(cell) { cell&.dig("p99_ms", "median") },
  "wire_rx_bytes_per_request" => ->(cell) { cell&.dig("wire_rx_bytes_per_request", "median") },
  "wire_tx_bytes_per_request" => ->(cell) { cell&.dig("wire_tx_bytes_per_request", "median") },
}.freeze
peer_median = {}
position = {}
%w[own caddy].each do |front|
  peer_median[front] = {}
  PAYLOADS.product(CONNECTIONS).each do |payload, connections|
    key = "#{payload}-C#{connections}"
    peer_median[front][key] = COLUMNS.to_h do |column, read|
      values = PEERS.to_h { |p| [p, read.(rows.dig("#{p}/#{front}", "cells", key))] }.compact
      # The same median with a peer that has no kept run in the cell counted by its runs excluded
      # only for client timeouts (Phoenix at 256 connections on its own server).
      with_timeouts = PEERS.to_h do |p|
        cell = rows.dig("#{p}/#{front}", "cells", key)
        with = cell && cell["runs_kept"].to_i.zero? && cell["runs_excluded_only_for_client_timeouts"].to_i > 0 ? read.(cell["with_timeout_runs"]) : nil
        [p, with || read.(cell)]
      end.compact
      [column, {"median" => median(values.values), "peers" => values, "n" => values.size,
                "with_timeout_runs" => {"median" => median(with_timeouts.values), "peers" => with_timeouts, "n" => with_timeouts.size}}]
    end
  end
  idle_values = PEERS.to_h { |p| [p, rows.dig("#{p}/#{front}", "idle_1000", "tree_pss_bytes_per_connection", "median")] }.compact
  peer_median[front]["idle_1000"] = {"tree_pss_bytes_per_connection" => {"median" => median(idle_values.values), "peers" => idle_values, "n" => idle_values.size}}
  position[front] = {}
  AMBER_ROWS.each do |amber_row|
    next unless rows["#{amber_row}/#{front}"]
    pct = ->(mine, theirs) { mine && theirs && theirs != 0 ? (100.0 * (mine - theirs) / theirs).round(1) : nil }
    entry = {}
    PAYLOADS.product(CONNECTIONS).each do |payload, connections|
      key = "#{payload}-C#{connections}"
      cell = rows.dig("#{amber_row}/#{front}", "cells", key)
      %w[cpu_us_per_request tree_pss_bytes_per_busy_connection_peak].each do |column|
        pm = peer_median[front][key][column]
        mine = COLUMNS[column].(cell)
        without = pct.(mine, pm["median"])
        with = pct.(mine, pm["with_timeout_runs"]["median"])
        # The verdict takes the stricter (higher) of the two percentages. Busy memory at 16
        # connections is reported but is not the bar: the collector's heap swings there are larger
        # than 16 connections' share (one peer's figure is negative).
        bar = column == "cpu_us_per_request" || connections == 256
        stricter = [without, with].compact.max
        entry["#{key} #{column}"] = {"amber" => mine, "peer_median" => pm["median"], "peers_counted" => pm["n"],
                                     "percent_vs_peer_median" => without,
                                     "peer_median_with_timeout_runs" => pm["with_timeout_runs"]["median"], "peers_counted_with_timeout_runs" => pm["with_timeout_runs"]["n"],
                                     "percent_vs_peer_median_with_timeout_runs" => with,
                                     "bar" => bar, "verdict" => bar && stricter ? (stricter < 0 ? "pass" : "miss") : nil}
      end
    end
    mine = rows.dig("#{amber_row}/#{front}", "idle_1000", "tree_pss_bytes_per_connection", "median")
    theirs = peer_median[front]["idle_1000"]["tree_pss_bytes_per_connection"]["median"]
    # Idle cells run against the own front only.
    entry["idle_1000 tree_pss_bytes_per_connection"] = {"amber" => mine, "peer_median" => theirs, "peers_counted" => peer_median[front]["idle_1000"]["tree_pss_bytes_per_connection"]["n"],
                                                        "percent_vs_peer_median" => pct.(mine, theirs), "bar" => true,
                                                        "verdict" => mine && theirs ? (mine < theirs ? "pass" : "miss") : nil} if front == "own"
    position[front][amber_row] = entry
  end
end

# Same-droplet comparison: in each peer session, the peer's own-front cells against the amber
# reference cells run on the same three pairs (median CPU per request).
same_droplets = {}
reference.each do |session, cells|
  peers = cells.keys.map(&:first).uniq - ["amber"]
  peers.each do |peer|
    PAYLOADS.product(CONNECTIONS).each do |payload, connections|
      a = cells[["amber", "own", payload, connections]]
      b = cells[[peer, "own", payload, connections]]
      next unless a && b
      ac = a.dig("tree_cpu_us_per_request", "median")
      bc = b.dig("tree_cpu_us_per_request", "median")
      (same_droplets["#{peer} (#{session})"] ||= {})["#{payload}-C#{connections}"] = {
        "amber_cpu_us_per_request" => ac, "peer_cpu_us_per_request" => bc,
        "amber_percent_vs_peer" => ac && bc && bc != 0 ? (100.0 * (ac - bc) / bc).round(1) : nil}
    end
  end
end

combined = {"generated_at" => Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "method" => "Kept runs pooled per row (framework x front) and cell over every session and pair; median and range. CPU per request: cgroup usage_usec of every unit of the server (the framework, plus Caddy in the Caddy row) summed, over completed requests. Memory: Pss summed over every process of those units; busy-connection memory is (median peak during the runs - median Pss of the same server freshly started, before load) / connections, reported at 256 connections; idle memory is (at 1,000 held connections - at 0) / connections held, process tree Pss. Allocation per request only for the Crystal workload server (amber rows), n/a elsewhere. Peer median: the median of the five peers' medians (go-nethttp, node-fastify, rails-puma, phoenix-bandit, kemal); a column with fewer than five peers says how many it counts. Percent vs peer median: (Amber - median) / median; negative means Amber uses less.",
            "sessions" => session_records, "total_estimated_cost_usd" => session_records.sum { |s| s["estimated_cost_usd"].to_f }.round(2),
            "rows" => rows, "row_labels" => LABELS, "calibration" => calibration, "peer_median" => peer_median, "amber_position_vs_peer_median" => position, "amber_vs_peer_same_droplets" => same_droplets}
File.write(File.join(AC6, "combined.json"), JSON.pretty_generate(combined) + "\n")

fmt = ->(value, digits = 0) do
  next "n/a" if value.nil?
  next format("%.#{digits}f", value) unless digits.zero?
  s = value.round.abs.to_s.reverse.scan(/\d{1,3}/).join(",").reverse
  value.negative? ? "-#{s}" : s
end
kib = ->(bytes) { bytes.nil? ? "n/a" : format("%.1f", bytes / 1024.0) }
mib = ->(kb) { kb.nil? ? "n/a" : format("%.1f", kb / 1024.0) }
signed = ->(v) { v.nil? ? "n/a" : format("%+.1f%%", v) }
ordered = rows.keys.sort_by { |k| f, front = k.split("/"); [ORDER.index(f) || 99, f, front == "own" ? 0 : 1] }

lines = []
lines << "# AC6 cross-framework table"
lines << ""
lines << "Generated #{combined["generated_at"]} by `harness/analyze_ac6.rb` from #{session_records.size} session(s): #{session_records.map { |s| "`#{s["session"]}`" }.join(", ")}. Raw figures and per-unit breakdowns: `combined.json`."
lines << ""
lines << "Every row is TLS 1.3 on the 1 vCPU, 512 MB droplet (`s-1vcpu-512mb-10gb`, nyc1), the 1,002-route table, keep-alive connections. Front `own`: the framework's own TLS server; `caddy`: Caddy terminates TLS and proxies HTTP/1.1 on loopback (its CPU and memory are included). CPU and memory cover the server's whole process tree. Busy memory per connection is the median peak during the runs above the median of the same server freshly started and at rest, divided by the connections; the table shows it at 256 connections, and the position table gives the 16-connection figure, which is not the bar (the collector's heap swings there are larger than 16 connections' share, and one peer's figure is negative). It depends on run order: a variant's process serves the cells in a rotating order, so a 256-connection peak includes whatever earlier runs left in the heap. Idle memory per connection is at 1,000 held TLS connections. Amber has two rows: `amber-generated`, the app `amber new --tls` generates (the row of record for the bar, a full stack like each peer's), and `amber`, Amber core: the benchmark server (`benchmarks/schema_contract_http_server.cr`), router and schema path with no pipes and a raw P0 handler. GC heap allocation per request is measured for the Crystal workload server only (amber rows); n/a elsewhere."
lines << ""
PAYLOADS.each do |payload|
  lines << "## #{payload == "P0" ? "P0: GET on a filler route (AC1's P0)" : "P1: schema JSON POST (typed decode and validation)"}"
  lines << ""
  lines << "| Framework | Front | Conns | Runs kept (pairs) | Excluded for client timeouts only | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | Busy KiB/conn (peak) | Peak MiB | Idle KiB/conn (1,000) | Wire in/out B/req | GC alloc B/req |"
  lines << "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
  ordered.each do |key|
    row = rows[key]
    CONNECTIONS.each do |connections|
      c = row["cells"]["#{payload}-C#{connections}"]
      next unless c
      rps = c["requests_per_second"] || {}
      idle_kib = connections == 256 || connections == 16 ? kib.(row.dig("idle_1000", "tree_pss_bytes_per_connection", "median")) : "n/a"
      lines << "| #{label.(row["framework"])} | #{row["front"]} | #{connections} | #{c["runs_kept"]} (#{c["pairs"]}) | #{c["runs_excluded_only_for_client_timeouts"].zero? ? "" : "#{c["runs_excluded_only_for_client_timeouts"]} (#{c["client_timeouts_per_run"].join(", ")} timeouts)"} | #{fmt.(rps["median"])} | #{fmt.(rps["min"])}-#{fmt.(rps["max"])} | " \
               "#{fmt.(c.dig("p50_ms", "median"), 3)} | #{fmt.(c.dig("p99_ms", "median"), 3)} | #{fmt.(c.dig("cpu_us_per_request", "median"), 1)} | " \
               "#{connections == 256 ? kib.(c.dig("tree_pss_bytes_per_busy_connection_peak", "median")) : "n/a"} | #{mib.(c.dig("peak_tree_pss_kb", "median"))} | #{row["front"] == "own" ? idle_kib : "n/a"} | " \
               "#{fmt.(c.dig("wire_rx_bytes_per_request", "median"))}/#{fmt.(c.dig("wire_tx_bytes_per_request", "median"))} | #{c["alloc_bytes_per_request"] ? fmt.(c.dig("alloc_bytes_per_request", "median")) : "n/a"} |"
    end
  end
  %w[own caddy].each do |front|
    CONNECTIONS.each do |connections|
      pm = peer_median.dig(front, "#{payload}-C#{connections}")
      next unless pm && pm["cpu_us_per_request"]["n"].positive?
      idle_pm = peer_median.dig(front, "idle_1000", "tree_pss_bytes_per_connection")
      lines << "| **median of the peers** (#{pm["cpu_us_per_request"]["n"]} of 5) | #{front} | #{connections} |  |  | #{fmt.(pm["requests_per_second"]["median"])} |  | " \
               "#{fmt.(pm["p50_ms"]["median"], 3)} | #{fmt.(pm["p99_ms"]["median"], 3)} | #{fmt.(pm["cpu_us_per_request"]["median"], 1)} | " \
               "#{connections == 256 ? kib.(pm["tree_pss_bytes_per_busy_connection_peak"]["median"]) : "n/a"} | #{mib.(pm["peak_tree_pss_kb"]["median"])} | #{front == "own" ? kib.(idle_pm["median"]) : "n/a"} | " \
               "#{fmt.(pm["wire_rx_bytes_per_request"]["median"])}/#{fmt.(pm["wire_tx_bytes_per_request"]["median"])} | n/a |"
    end
  end
  lines << ""
end

lines << "## Amber against the median of the five peers"
lines << ""
lines << "Percent is (Amber - peer median) / peer median: negative means Amber uses less. The bar (PLAN section 8) is CPU µs per request and memory per connection at T1, at 16 and 256 connections; busy memory counts at 256 connections. The second median also counts Phoenix at 256 connections on its own server by its runs, all of which the harness excluded for client timeouts; the verdict takes the stricter of the two percentages. Client timeouts are excluded under the harness's client-error rule, which PLAN 4 does not list; their cause is not investigated."
lines << ""
lines << "| Row | Front | Measure | Amber | Peer median (peers) | Amber vs median | Peer median with Phoenix's timeout runs (peers) | Amber vs that median | Verdict |"
lines << "|---|---|---|---:|---:|---:|---:|---:|---|"
position.each do |front, by_row|
  by_row.each do |amber_row, entries|
    entries.each do |measure, e|
      bytes = measure.include?("pss_bytes")
      value = ->(v) { bytes ? "#{kib.(v)} KiB" : "#{fmt.(v, 1)} µs" }
      with = e.key?("peer_median_with_timeout_runs") ? "#{value.(e["peer_median_with_timeout_runs"])} (#{e["peers_counted_with_timeout_runs"]}) | #{signed.(e["percent_vs_peer_median_with_timeout_runs"])}" : "same | same"
      lines << "| #{label.(amber_row)} | #{front} | #{measure.sub("tree_pss_bytes_per_busy_connection_peak", "busy memory per connection").sub("tree_pss_bytes_per_connection", "idle memory per connection").sub("cpu_us_per_request", "CPU per request")} | " \
               "#{value.(e["amber"])} | #{value.(e["peer_median"])} (#{e["peers_counted"]}) | #{signed.(e["percent_vs_peer_median"])} | #{with} | #{e["bar"] ? e["verdict"] : "not the bar"} |"
    end
  end
end
lines << ""
unless same_droplets.empty?
  lines << "## Same droplets: Amber core's reference cells against each peer in that peer's session (CPU µs per request, own front)"
  lines << ""
  lines << "Amber core (the benchmark server) ran beside every peer; the generated app ran in its own session only, where it is the peer."
  lines << ""
  lines << "| Peer (session) | Cell | Amber | Peer | Amber vs peer |"
  lines << "|---|---|---:|---:|---:|"
  same_droplets.sort.each do |peer, cells|
    cells.each { |cell, e| lines << "| #{peer} | #{cell} | #{fmt.(e["amber_cpu_us_per_request"], 1)} | #{fmt.(e["peer_cpu_us_per_request"], 1)} | #{signed.(e["amber_percent_vs_peer"])} |" }
  end
  lines << ""
end
unless calibration.empty?
  lines << "## Load-generator calibration (PLAN 11a.3c)"
  lines << ""
  lines << "Per pair: the load generator's best requests per second against a 4-vCPU static responder (16 or 64 connections, plain HTTP), over the highest kept requests per second the $4 target reached on that pair. PLAN 11a.3c asks for at least 3."
  lines << ""
  lines << "| Session | Pair | Responder req/s | Target best req/s | Ratio | At least 3x |"
  lines << "|---|---|---:|---:|---:|---|"
  calibration.each do |c|
    lines << "| `#{c["session"]}` | #{c["pair"]} | #{fmt.(c["responder_requests_per_second"].values.compact.max)} | #{fmt.(c["highest_kept_target_requests_per_second"])} | #{fmt.(c["ratio"], 2)} | #{c["meets_three_times"] ? "yes" : "no"} |"
  end
  lines << ""
  lines << "#{calibration.count { |c| c["meets_three_times"] == false }} of #{calibration.size} pairs are under 3x."
  lines << ""
end
lines << "## Sessions"
lines << ""
lines << "| Session | Cells file | Frameworks built | Failed | Droplet cost | Cleanup verified (doctl listing empty) | Superseded |"
lines << "|---|---|---|---|---:|---|---|"
session_records.each do |s|
  sup = s["superseded"]
  sup_text = sup ? "#{sup["rows"].join(", ")} row, by `#{sup["by"]}`: #{sup["why"]}" : ""
  lines << "| `#{s["session"]}` | #{s["cells_file"]} | #{s["frameworks_built"].keys.join(", ")} | #{s["frameworks_failed"].keys.join(", ")} | $#{format("%.2f", s["estimated_cost_usd"].to_f)} | #{s["cleanup_verified"] ? "yes" : "NO"} | #{sup_text} |"
end
lines << ""
lines << "Total estimated droplet cost: $#{format("%.2f", combined["total_estimated_cost_usd"])}."
File.write(File.join(AC6, "cross_framework_table.md"), lines.join("\n") + "\n")
puts lines
