#!/usr/bin/ruby
# Pairs a single-stream session's runs: same pair, same repetition. Reads analyze.rb's summary.json.
#   /usr/bin/ruby paired_single_stream.rb ../H2F-6/<session id>
# Prints CPU µs per request and allocated bytes per request for each cell, then the paired
# differences (median, mean, 95% t interval of the mean, range, and each run's difference).
require "json"
cells = JSON.parse(File.read(File.join(ARGV.fetch(0), "summary.json"))).fetch("cells")
T95 = {4 => 2.776, 5 => 2.571, 6 => 2.447, 7 => 2.365, 8 => 2.306, 9 => 2.262}.freeze

def median(values)
  sorted = values.sort
  (sorted[(sorted.size - 1) / 2] + sorted[sorted.size / 2]) / 2.0
end

runs = cells.to_h { |name, cell| [name, cell["runs"].reject { |run| run["excluded"] }.to_h { |run| [run["run"], run] }] }
name = ->(kind, payload, label) { {"h1" => "T1-Dnew9-#{payload}-C16", "m1" => "T2-Dnew9-#{payload}-C16-S1", "m10" => "T2-Dnew9-#{payload}-C16-S10"}.fetch(kind) + "-R1002-#{label}-KXmlkem" }

puts "| Cell | CPU µs/req, median (range) | pair 1 | pair 2 | B/req | req/s | runs | max steal % |\n|---|---:|---:|---:|---:|---:|---:|---:|"
%w[P0 P1].product(%w[h1 m1 m10], %w[before after]).each do |payload, kind, label|
  kept = runs.fetch(name.(kind, payload, label))
  cpu = kept.transform_values { |run| run["cpu_us_per_request"] }
  by_pair = %w[pair1 pair2].map { |pair| median(cpu.select { |run, _| run.start_with?(pair) }.values).round(2) }
  puts format("| %s %s %s | %.2f (%.2f-%.2f) | %.2f | %.2f | %.0f | %.0f | %d | %.2f |", payload, kind, label, median(cpu.values), *cpu.values.minmax, *by_pair,
              median(kept.values.map { |run| run["alloc_bytes_per_request"] }), median(kept.values.map { |run| run["requests_per_second"] }), kept.size,
              kept.values.map { |run| run["target_steal_mean_percent"] }.max)
end

puts "\n| Difference | median | mean | 95% interval of mean | range | pair 1 median | pair 2 median | pair medians' difference (1 / 2) | 10-run medians' difference | each run |\n|---|---:|---:|---:|---:|---:|---:|---:|---:|---|"
comparisons = %w[P0 P1].flat_map do |payload|
  %w[before after].map { |label| ["#{payload} m1 - h1, #{label}", name.("m1", payload, label), name.("h1", payload, label)] } +
    %w[h1 m1 m10].map { |kind| ["#{payload} #{kind}, after - before", name.(kind, payload, "after"), name.(kind, payload, "before")] }
end
comparisons.each do |title, left, right|
  shared = (runs[left].keys & runs[right].keys).sort
  cpu = ->(cell, run) { runs[cell][run]["cpu_us_per_request"] }
  deltas = shared.to_h { |run| [run, cpu.(left, run) - cpu.(right, run)] }
  values = deltas.values
  mean = values.sum / values.size
  half = T95.fetch(values.size - 1) * Math.sqrt(values.sum { |v| (v - mean)**2 } / (values.size - 1)) / Math.sqrt(values.size)
  pairs = %w[pair1 pair2].map { |pair| deltas.select { |run, _| run.start_with?(pair) }.values }
  pair_medians = %w[pair1 pair2].map { |pair| median(runs[left].keys.grep(/^#{pair}/).map { |r| cpu.(left, r) }) - median(runs[right].keys.grep(/^#{pair}/).map { |r| cpu.(right, r) }) }
  overall = median(runs[left].keys.map { |r| cpu.(left, r) }) - median(runs[right].keys.map { |r| cpu.(right, r) })
  puts format("| %s | %+.2f | %+.2f | %+.2f to %+.2f | %+.2f to %+.2f | %+.2f | %+.2f | %+.2f / %+.2f | %+.2f | %s |", title, median(values), mean, mean - half, mean + half,
              *values.minmax, median(pairs[0]), median(pairs[1]), *pair_medians, overall, values.map { |v| format("%+.1f", v) }.join(" "))
end
