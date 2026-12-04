# Turns one h2load run into load.json in oha's shape (card AC3). Required by run_cells.rb on the
# load generator and by test/check_ac3_analysis.rb on the laptop; plain Ruby, no gems.
require "json"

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
  durations.each { |micros| histogram[micros.zero? ? 0 : 2**Math.log2(micros).floor] += 1 }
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

