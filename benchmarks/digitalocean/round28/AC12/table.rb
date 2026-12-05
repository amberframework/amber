#!/usr/bin/ruby
# AC12 before/after table, computed from the sessions' summary.json files (analyze.rb output).
# Three builds take turns run by run on the same droplet pairs: base (v2-dev before AC12), off
# (AC12, request slots off) and on (AC12, request slots on). For each cell and build: medians over
# every kept run of req/s, CPU us per request, allocation bytes per request, collections per second,
# p99, peak and steady RssAnon, and slot misses per run. CPU ratios: per pair, the median of each
# build's runs, then the ratio; summarized by the median of the three pairs, and by the median of
# run n against run n on the same pair. Idle: process bytes per held connection at 1,000.
# Default rule (DESIGN section 6), for request_slots.enabled: on only if on/off CPU per request
# (median of pairs) is <= 1.02 on every throughput cell, idle RssAnon per connection is lower with
# slots on, and median peak RssAnon on every C256 cell is no higher with slots on than off.
# Usage: table.rb <session dir>... (writes table.json and table.md next to this script)
require "json"
median = ->(xs) { s = xs.compact.sort; s.empty? ? nil : (s.size.odd? ? s[s.size / 2] : (s[s.size / 2 - 1] + s[s.size / 2]) / 2.0) }
BUILDS = %w[base off on].freeze
TAG = /-(base|off|on)(?=-KX|\z)/
rows = []
idle = {}
ARGV.each do |dir|
  summary = JSON.parse(File.read(File.join(dir, "summary.json")))
  summary["cells"].keys.group_by { |name| name.sub(TAG, "") }.each do |group, names|
    by_build = names.to_h { |n| [n[TAG, 1], summary["cells"][n]["runs"]] }
    kept = by_build.transform_values { |runs| runs.reject { |r| r["excluded"] } }
    excluded = by_build.flat_map { |build, runs| runs.select { |r| r["excluded"] }.map { |r| {"build" => build, "run" => r["run"], "reasons" => r["exclusion_reasons"]} } }
    pairs = kept.values.flatten.map { |r| r["run"][/pair\d+/] }.uniq.sort
    cpu_per_pair = pairs.to_h do |pair|
      [pair, kept.transform_values { |runs| median.(runs.select { |r| r["run"].start_with?(pair + "-") }.map { |r| r["cpu_us_per_request"] }) }]
    end
    ratio = lambda do |num, den|
      per_pair = cpu_per_pair.values.map { |v| v[num] && v[den] ? v[num] / v[den] : nil }.compact
      run_by_run = kept.fetch(num, []).map do |r|
        twin = kept.fetch(den, []).find { |x| x["run"] == r["run"] }
        twin ? r["cpu_us_per_request"] / twin["cpu_us_per_request"] : nil
      end.compact
      {"per_pair" => per_pair.map { |x| x.round(3) }, "median_of_pairs" => median.(per_pair)&.round(3), "median_run_by_run" => median.(run_by_run)&.round(3)}
    end
    metric = ->(key, digits = 1) { kept.transform_values { |runs| median.(runs.map { |r| r[key] })&.round(digits) } }
    rows << {"cell" => group, "session" => File.basename(dir), "kept_runs" => kept.transform_values(&:size), "excluded_runs" => excluded,
             "requests_per_second" => metric.("requests_per_second", 0), "cpu_us_per_request" => metric.("cpu_us_per_request", 2),
             "cpu_us_per_pair" => cpu_per_pair, "alloc_bytes_per_request" => metric.("alloc_bytes_per_request", 0),
             "collections_per_second" => metric.("collections_per_second", 2), "p99_ms" => metric.("p99_ms", 2),
             "peak_anonymous_kb" => metric.("peak_anonymous_kb", 0), "steady_anonymous_kb" => metric.("steady_anonymous_kb", 0),
             "slot_miss_per_run" => metric.("slot_miss", 0), "slot_miss_total" => kept.transform_values { |runs| runs.map { |r| r["slot_miss"] }.compact.sum },
             "off_vs_base" => ratio.("off", "base"), "on_vs_base" => ratio.("on", "base"), "on_vs_off" => ratio.("on", "off")}
  end
  summary.fetch("idle_cells", {}).each do |name, cell|
    build = name[TAG, 1]
    level = cell["by_level"].find { |label, _| label.start_with?("AT ") }
    next unless build && level
    idle[build] = {"cell" => name, "session" => File.basename(dir), "level" => level[0], "pairs" => level[1]["pairs"],
                   "held_by_client" => level[1]["held_by_client"],
                   "process_anonymous_bytes_per_connection" => level[1]["per_connection_bytes_median"]["process_anonymous"],
                   "process_rss_bytes_per_connection" => level[1]["per_connection_bytes_median"]["process_rss"],
                   "process_anonymous_range" => level[1]["per_connection_bytes_range"]["process_anonymous"],
                   "process_rss_range" => level[1]["per_connection_bytes_range"]["process_rss"],
                   "kernel_tcp_buffers_bytes_per_connection" => level[1]["per_connection_bytes_median"]["kernel_tcp_buffers"]}
  end
end
rows.sort_by! { |r| [r["cell"].start_with?("T2") ? 1 : 0, r["cell"][/P\d/], r["cell"][/C(\d+)/, 1].to_i] }

cpu_fails = rows.select { |r| r["on_vs_off"]["median_of_pairs"].nil? || r["on_vs_off"]["median_of_pairs"] > 1.02 }
idle_on = idle.dig("on", "process_anonymous_bytes_per_connection")
idle_off = idle.dig("off", "process_anonymous_bytes_per_connection")
idle_pass = idle_on && idle_off ? idle_on < idle_off : nil
peak_fails = rows.select { |r| r["cell"].include?("-C256-") && (r["peak_anonymous_kb"]["on"].nil? || r["peak_anonymous_kb"]["off"].nil? || r["peak_anonymous_kb"]["on"] > r["peak_anonymous_kb"]["off"]) }
decision = {"rule" => "DESIGN section 6: on only if on/off CPU per request <= 1.02 on every cell (median of pairs), idle RssAnon per connection lower, and peak RssAnon at C256 no higher",
            "cpu_cells_over_2_percent" => cpu_fails.map { |r| {"cell" => r["cell"], "on_vs_off" => r["on_vs_off"]["median_of_pairs"]} },
            "idle_anonymous_bytes_per_connection" => {"off" => idle_off, "on" => idle_on, "pass" => idle_pass},
            "c256_cells_with_higher_peak" => peak_fails.map { |r| {"cell" => r["cell"], "peak_anonymous_kb" => r["peak_anonymous_kb"]} },
            "default_enabled" => cpu_fails.empty? && idle_pass == true && peak_fails.empty?}
File.write(File.join(__dir__, "table.json"), JSON.pretty_generate({"cells" => rows, "idle" => idle, "decision" => decision}) + "\n")

fmt = ->(x) { x.nil? ? "n/a" : (x.is_a?(Float) && x >= 1000 || x.is_a?(Integer) ? x.round.to_s.reverse.scan(/\d{1,3}/).join(",").reverse.then { |s| x.negative? ? "-" + s : s } : x.to_s) }
trio = ->(h) { BUILDS.map { |b| fmt.(h[b]) }.join(" / ") }
md = +"### Ratios of CPU per request (median of the three pairs' medians; run-by-run median in parentheses)\n\n"
md << "| Cell | off/base, per pair | off/base | on/base, per pair | on/base | on/off, per pair | on/off |\n|---|---|---:|---|---:|---|---:|\n"
rows.each do |r|
  md << "| #{r["cell"]} | #{r["off_vs_base"]["per_pair"].join(", ")} | #{r["off_vs_base"]["median_of_pairs"]} (#{r["off_vs_base"]["median_run_by_run"]}) | " \
        "#{r["on_vs_base"]["per_pair"].join(", ")} | #{r["on_vs_base"]["median_of_pairs"]} (#{r["on_vs_base"]["median_run_by_run"]}) | " \
        "#{r["on_vs_off"]["per_pair"].join(", ")} | **#{r["on_vs_off"]["median_of_pairs"]}** (#{r["on_vs_off"]["median_run_by_run"]}) |\n"
end
md << "\n### Medians over every kept run, base / off / on\n\n"
md << "| Cell | Kept runs | req/s | CPU µs/req | Alloc B/req | Collections/s | p99 ms | Peak RssAnon KiB | Steady RssAnon KiB | Slot misses per run |\n|---|---|---|---|---|---|---|---|---|---|\n"
rows.each do |r|
  md << "| #{r["cell"]} | #{trio.(r["kept_runs"])} | #{trio.(r["requests_per_second"])} | #{trio.(r["cpu_us_per_request"])} | #{trio.(r["alloc_bytes_per_request"])} | " \
        "#{trio.(r["collections_per_second"])} | #{trio.(r["p99_ms"])} | #{trio.(r["peak_anonymous_kb"])} | #{trio.(r["steady_anonymous_kb"])} | #{trio.(r["slot_miss_per_run"])} |\n"
end
md << "\n### CPU µs per request, median per pair (base / off / on)\n\n| Cell | Pair 1 | Pair 2 | Pair 3 |\n|---|---|---|---|\n"
rows.each { |r| md << "| #{r["cell"]} | #{%w[pair1 pair2 pair3].map { |p| trio.(r["cpu_us_per_pair"].fetch(p, {})) }.join(" | ")} |\n" }
unless idle.empty?
  md << "\n### Idle: process bytes per held HTTP/1.1-over-TLS connection at #{idle.values.first["level"].split.last} (median of pairs; range)\n\n"
  md << "| Build | Pairs | RssAnon per connection | range | Rss per connection | range | Kernel TCP buffers per connection |\n|---|---:|---:|---|---:|---|---:|\n"
  BUILDS.each do |b|
    idle_row = idle[b] or next
    md << "| #{b} | #{idle_row["pairs"]} | #{fmt.(idle_row["process_anonymous_bytes_per_connection"])} | #{(idle_row["process_anonymous_range"] || []).map { |x| fmt.(x) }.join(" to ")} | " \
          "#{fmt.(idle_row["process_rss_bytes_per_connection"])} | #{(idle_row["process_rss_range"] || []).map { |x| fmt.(x) }.join(" to ")} | #{fmt.(idle_row["kernel_tcp_buffers_bytes_per_connection"])} |\n"
  end
end
md << "\n### Default rule\n\n- CPU (on/off <= 1.02 on every cell): #{cpu_fails.empty? ? "met" : "missed on " + cpu_fails.map { |r| "#{r["cell"]} (#{r["on_vs_off"]["median_of_pairs"]})" }.join(", ")}\n"
md << "- Idle RssAnon per connection lower with slots on: #{idle_pass.nil? ? "not measured" : (idle_pass ? "met" : "missed")} (off #{fmt.(idle_off)} B, on #{fmt.(idle_on)} B)\n"
md << "- Peak RssAnon at C256 no higher with slots on: #{peak_fails.empty? ? "met" : "missed on " + peak_fails.map { |r| "#{r["cell"]} (off #{fmt.(r["peak_anonymous_kb"]["off"])} KiB, on #{fmt.(r["peak_anonymous_kb"]["on"])} KiB)" }.join(", ")}\n"
md << "- `request_slots.enabled` default: **#{decision["default_enabled"] ? "true" : "false"}**\n"
File.write(File.join(__dir__, "table.md"), md)
puts md
