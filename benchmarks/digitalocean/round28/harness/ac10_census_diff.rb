# Card AC10: itemizes memory per held connection from two census lines (level 0 and held N),
# for each census file given. Prints a table per file and, with two files, TLS minus plain.
#
#   /usr/bin/ruby ac10_census_diff.rb census-plain.jsonl census-tls.jsonl [--json OUT]
require "json"

def flat(census)
  rows = {}
  census["heap"]["typed"].each { |name, v| rows["heap: #{name}"] = v["bytes"] }
  census["heap"]["untyped_by_size"].each { |name, v| rows["heap untyped: #{name}"] = v["bytes"] }
  census["fibers"]["live_by_name"].each { |name, v| rows["stack (live fiber, mincore): #{name}"] = v["resident_bytes"] }
  sm = census["fibers"]["stack_mappings"]
  rows["stack mappings (smaps): pooled"] = sm["pooled_rss_kb"].to_i * 1024 if sm["pooled_count"].to_i > 0
  census["malloc"].each { |k, v| rows["malloc: #{k}"] = v if k == "in_use" || k == "mmapped" }
  census["beryl_buffers"].each { |k, v| rows["beryl buffer (requested): #{k}"] = v unless %w(record_layers sockets).include?(k) }
  rows["collector: heap_size - free"] = census["collector"]["heap_size"] - census["collector"]["free_bytes"]
  census["smaps_rollup"].each { |k, v| rows["process: #{k}"] = v * 1024 }
  rows
end

def per_connection(path)
  lines = File.readlines(path).map { |l| JSON.parse(l) }
  base, held = lines.first, lines.last
  count = held["label"][/\d+/].to_i
  a, b = flat(base), flat(held)
  keys = (a.keys | b.keys)
  [count, keys.map { |k| [k, ((b[k] || 0) - (a[k] || 0)).to_f / count] }.to_h]
end

json_out = ARGV.index("--json") ? ARGV.delete_at(ARGV.index("--json") + 1).tap { ARGV.delete("--json") } : nil
results = ARGV.map { |p| [p.split("/").last(3).join("/"), per_connection(p)] }.to_h
results.each do |name, (count, rows)|
  puts "== #{name}: bytes per connection at #{count}"
  rows.select { |_, v| v.abs >= 8 }.sort_by { |_, v| -v.abs }.each { |k, v| puts format("%10.0f  %s", v, k) }
end
if results.size == 2
  (pn, (_, plain)), (tn, (_, tls)) = results.to_a
  puts "== #{tn} minus #{pn}, bytes per connection"
  (plain.keys | tls.keys).map { |k| [k, (tls[k] || 0) - (plain[k] || 0)] }.select { |_, v| v.abs >= 8 }
    .sort_by { |_, v| -v.abs }.each { |k, v| puts format("%10.0f  %s", v, k) }
end
File.write(json_out, JSON.pretty_generate(results)) if json_out
