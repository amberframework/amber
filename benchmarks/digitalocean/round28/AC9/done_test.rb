#!/usr/bin/ruby
# AC9 done-test: for each transport x payload x connections cell, compares ac9 (and base) with Round 27
# (r27) on the same droplet pair. CPU: median over runs per pair and binary, then the ratio per pair;
# also the ratio of run n against run n on the same pair (the harness alternates binaries run by run),
# summarized by its median. Allocation: median bytes per request over every kept run.
# Pass: ac9/r27 CPU ratio <= 1.03 (median of per-pair ratios) and ac9 - r27 allocation <= 512 B.
# Usage: done_test.rb <session dir>... (writes done_test.json and done_test.md next to this script)
require "json"
median = ->(xs) { s = xs.compact.sort; s.empty? ? nil : (s.size.odd? ? s[s.size / 2] : (s[s.size / 2 - 1] + s[s.size / 2]) / 2.0) }
rows = []
ARGV.each do |dir|
  cells = JSON.parse(File.read(File.join(dir, "summary.json")))["cells"]
  groups = cells.keys.group_by { |name| name.sub(/-(r27|base|ac9)\z/, "") }
  groups.each do |group, names|
    by_binary = names.to_h { |n| [n[/-(r27|base|ac9)\z/, 1], cells[n]["runs"].reject { |r| r["excluded"] }] }
    pairs = by_binary.values.flatten.map { |r| r["run"][/pair\d+/] }.uniq.sort
    per_pair = pairs.to_h do |pair|
      [pair, by_binary.transform_values { |runs| median.(runs.select { |r| r["run"].start_with?(pair + "-") }.map { |r| r["cpu_us_per_request"] }) }]
    end
    ratio = ->(label) do
      pair_ratios = per_pair.values.map { |v| v[label] && v["r27"] ? v[label] / v["r27"] : nil }.compact
      run_ratios = by_binary.fetch(label, []).map do |r|
        twin = by_binary["r27"].find { |x| x["run"] == r["run"] }
        twin ? r["cpu_us_per_request"] / twin["cpu_us_per_request"] : nil
      end.compact
      {"per_pair" => pair_ratios.map { |x| x.round(3) }, "median_of_pairs" => median.(pair_ratios)&.round(3), "median_run_by_run" => median.(run_ratios)&.round(3)}
    end
    alloc = by_binary.transform_values { |runs| median.(runs.map { |r| r["alloc_bytes_per_request"] })&.round }
    busy = by_binary.transform_values { |runs| [runs.map { |r| r["target_busy_mean_percent"] }.min, runs.map { |r| r["target_busy_mean_percent"] }.max] }
    kept = by_binary.transform_values(&:size)
    ac9 = ratio.("ac9")
    rows << {"cell" => group, "kept_runs" => kept, "cpu_us_per_pair" => per_pair, "ac9_vs_r27" => ac9, "base_vs_r27" => ratio.("base"),
             "alloc_b_per_request" => alloc, "alloc_ac9_minus_r27" => alloc["ac9"] - alloc["r27"], "target_busy_range" => busy,
             "cpu_pass" => ac9["median_of_pairs"] <= 1.03, "alloc_pass" => alloc["ac9"] - alloc["r27"] <= 512}
  end
end
File.write(File.join(__dir__, "done_test.json"), JSON.pretty_generate(rows) + "\n")
md = +"| Cell | ac9/r27 CPU, per pair | median of pairs | run-by-run median | base/r27 (median of pairs) | Alloc B/req r27 / base / ac9 | ac9 - r27 | Pass |\n|---|---|---:|---:|---:|---|---:|---|\n"
rows.each do |r|
  md << "| #{r["cell"]} | #{r["ac9_vs_r27"]["per_pair"].join(", ")} | #{r["ac9_vs_r27"]["median_of_pairs"]} | #{r["ac9_vs_r27"]["median_run_by_run"]} | #{r["base_vs_r27"]["median_of_pairs"]} | " \
        "#{r["alloc_b_per_request"].values_at("r27", "base", "ac9").join(" / ")} | #{format("%+d", r["alloc_ac9_minus_r27"])} | #{r["cpu_pass"] && r["alloc_pass"] ? "yes" : "NO"} |\n"
end
File.write(File.join(__dir__, "done_test.md"), md)
puts md
