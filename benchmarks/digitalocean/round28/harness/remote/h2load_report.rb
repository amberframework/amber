# Turns one h2load run into load.json in oha's shape (card AC3). Required by run_cells.rb on the
# load generator and by test/check_ac3_analysis.rb on the laptop; plain Ruby, no gems.
require "json"

# The latency histogram's bucket for MICROS: exact below 32 µs, then 32 buckets per doubling (each
# bucket is its lower bound, at most about 3% below any value in it), so the histograms of several
# generators merge into percentiles within 3%.
def latency_bucket(micros)
  return micros if micros < 32
  shift = Math.log2(micros).floor - 5
  (micros >> shift) << shift
end

# The percentile Q (0.5, 0.99) of a merged histogram {bucket µs => count}, in seconds.
def histogram_percentile(histogram, quantile)
  total = histogram.values.sum
  return nil if total.zero?
  rank = (quantile * total).ceil
  seen = 0
  histogram.sort_by { |bucket, _| bucket.to_i }.each do |bucket, count|
    seen += count
    return bucket.to_i / 1_000_000.0 if seen >= rank
  end
  nil
end

# Sums the load.json of several generators that drove one target at once (split_generators):
# requests per second, statuses and errors add up; latency percentiles come from the merged h2load
# histograms (within about 3%), or, for oha, are the request-weighted mean (p50) and the highest
# of the generators (p90, p99: an upper bound).
def combine_generator_loads(list_of_loads)
  statuses = Hash.new(0)
  errors = Hash.new(0)
  list_of_loads.each do |load|
    load.fetch("statusCodeDistribution", {}).each { |code, count| statuses[code] += count }
    load.fetch("errorDistribution", {}).each { |name, count| errors[name] += count }
  end
  histograms = list_of_loads.map { |load| load["latency_histogram_microseconds"] }
  percentiles = if histograms.all?
                  merged = Hash.new(0)
                  histograms.each { |h| h.each { |bucket, count| merged[bucket] += count } }
                  {"method" => "merged h2load histograms", "p50" => histogram_percentile(merged, 0.5), "p90" => histogram_percentile(merged, 0.9),
                   "p99" => histogram_percentile(merged, 0.99), "p99.9" => histogram_percentile(merged, 0.999)}
                else
                  weights = list_of_loads.map { |load| load.fetch("statusCodeDistribution", {}).values.sum.to_f }
                  p50 = weights.sum.zero? ? nil : list_of_loads.zip(weights).sum { |load, w| load.dig("latencyPercentiles", "p50").to_f * w } / weights.sum
                  {"method" => "p50: request-weighted mean of the generators; p90 and p99: the highest generator's (an upper bound)", "p50" => p50,
                   "p90" => list_of_loads.map { |load| load.dig("latencyPercentiles", "p90") }.compact.max,
                   "p99" => list_of_loads.map { |load| load.dig("latencyPercentiles", "p99") }.compact.max}
                end
  {"source" => "#{list_of_loads.size} generators at once (split_generators); per-generator files in generators/",
   "summary" => {"requestsPerSec" => list_of_loads.sum { |load| load.dig("summary", "requestsPerSec").to_f }},
   "latencyPercentiles" => percentiles,
   "statusCodeDistribution" => statuses, "errorDistribution" => errors,
   "tls" => list_of_loads.map { |load| load["tls"] }.compact.first,
   "per_generator_requests_per_second" => list_of_loads.map { |load| load.dig("summary", "requestsPerSec") }}
end

# Reads h2load's report and its per-request log (start µs, status, µs to the end of the response)
# into oha's load.json shape, so the analysis reads both tools alike. Percentiles are over every
# logged request; a status of -1 is a failed stream. The log itself is summarized into a
# histogram (latency_histogram in load.json) and deleted: at 60 s it holds millions of lines.
def h2load_load_json(raw, log_path)
  durations = []
  statuses = Hash.new(0)
  File.foreach(log_path) do |line|
    _, status, micros = line.split("\t")
    next unless micros
    statuses[status] += 1
    durations << micros.to_i if status != "-1"
  end
  durations.sort!
  pick = ->(q) { durations.empty? ? nil : durations[[(q * durations.size).ceil - 1, 0].max] / 1_000_000.0 }
  histogram = Hash.new(0)
  durations.each { |micros| histogram[latency_bucket(micros)] += 1 }
  counts = raw[/requests: (\d+) total, (\d+) started, (\d+) done, (\d+) succeeded, (\d+) failed, (\d+) errored, (\d+) timeout/] ? $~.captures.map(&:to_i) : []
  errors = {}
  %w[failed errored timeout].each_with_index { |name, i| errors[name] = counts[4 + i] if counts[4 + i].to_i.positive? }
  {"source" => "h2load (load.json written by run_cells.rb from h2load.txt and the per-request log)",
   "summary" => {"requestsPerSec" => raw[/finished in [\d.]+s, ([\d.]+) req\/s/, 1].to_f, "total" => raw[/finished in ([\d.]+)s/, 1].to_f,
                 "successRate" => counts[0].to_i.zero? ? nil : counts[3].to_f / counts[0], "average" => durations.empty? ? nil : durations.sum / durations.size / 1_000_000.0},
   "latencyPercentiles" => {"p50" => pick.(0.50), "p90" => pick.(0.90), "p99" => pick.(0.99), "p99.9" => pick.(0.999)},
   "statusCodeDistribution" => statuses.reject { |code, _| code == "-1" },
   "errorDistribution" => errors,
   "requests" => {"total" => counts[0], "started" => counts[1], "done" => counts[2], "succeeded" => counts[3]},
   "tls" => {"protocol" => raw[/TLS Protocol: (\S+)/, 1], "cipher" => raw[/Cipher: (\S+)/, 1], "negotiated_group" => raw[/Negotiated Group: (\S+)/, 1],
             "server_temp_key" => raw[/Server Temp Key: (.+)/, 1], "alpn" => raw[/Application protocol: (\S+)/, 1]},
   "traffic" => raw[/^traffic: .+$/], "header_space_savings_percent" => raw[/headers \(space savings ([\d.]+)%\)/, 1]&.to_f,
   "latency_histogram_microseconds" => histogram.sort.to_h { |bucket, count| [bucket.to_s, count] }}
end

