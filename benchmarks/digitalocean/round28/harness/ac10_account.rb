# Card AC10: accounts for every byte of process memory each held idle connection adds, from the
# memory census the server takes at level 0 and at the held level (`census.jsonl` in an idle
# cell's run directory). Each row is per connection; the rows sum to the change in the
# process's anonymous memory (smaps_rollup Anonymous, what an idle cell's process column reads).
#
#   /usr/bin/ruby ac10_account.rb LABEL=path/census.jsonl ... [--markdown OUT.md] [--json OUT.json]
#
# Rows:
#   fiber stacks         resident pages of every live fiber's stack (mincore), by fiber name
#   collector heap: ...  bytes of objects still reachable after a full collection, by type
#                        group (Beryl, HTTP, socket, fiber, other typed) and untyped blocks by
#                        size (byte buffers, array storage); 32 KiB IO::Buffered buffers alone
#   glibc malloc         in-use change (mallinfo2)
#   remainder            anonymous memory not in the rows above: collector pages that hold
#                        no reachable object (freed garbage still resident) less the untouched
#                        pages of reachable blocks (the 32 KiB IO buffers are allocated whole
#                        and touched only as far as a request reaches)
require "json"

IO_BUFFER_CLASS = "up_to_65536"

def per_connection(path)
  lines = File.readlines(path).map { |line| JSON.parse(line) }
  base = lines.find { |line| line["label"] == "level 0" } || abort("#{path}: no level 0 census")
  held = lines.reverse.find { |line| line["label"] =~ /\A(AT|STOPPED) / } || abort("#{path}: no census at a held level")
  count = held["label"].split.last.to_i
  delta = ->(reading) { (reading.call(held) - reading.call(base)).to_f / count }
  rows = {}
  groups = Hash.new(0.0)
  (base["heap"]["typed"].keys | held["heap"]["typed"].keys).each do |name|
    bytes = delta.call(->(census) { census["heap"]["typed"].dig(name, "bytes") || 0 })
    group = case name
            when /\ABeryl::/ then "collector heap: Beryl objects"
            when /\AHTTP::|\AURI\z/ then "collector heap: HTTP server objects"
            when /Socket/ then "collector heap: socket objects"
            when /\AFiber|Channel|Timeout/ then "collector heap: fibers, channels, timers"
            else "collector heap: other typed objects"
            end
    groups[group] += bytes
  end
  untyped = Hash.new(0.0)
  (base["heap"]["untyped_by_size"].keys | held["heap"]["untyped_by_size"].keys).each do |size_class|
    bytes = delta.call(->(census) { census["heap"]["untyped_by_size"].dig(size_class, "bytes") || 0 })
    key = size_class == IO_BUFFER_CLASS ? "collector heap: 32 KiB IO::Buffered buffers (allocated, mostly untouched)" : "collector heap: untyped blocks up to 16 KiB (byte buffers, array storage, closures)"
    untyped[key] += bytes
  end
  stacks = Hash.new(0.0)
  (base["fibers"]["live_by_name"].keys | held["fibers"]["live_by_name"].keys).each do |name|
    stacks["fiber stacks (resident): #{name}"] = delta.call(->(census) { census["fibers"]["live_by_name"].dig(name, "resident_bytes") || 0 })
  end
  stacks["fiber stacks (resident): pooled"] = delta.call(->(census) { census["fibers"]["stack_mappings"]["pooled_rss_kb"].to_i * 1024 })
  rows.merge!(stacks.select { |_, bytes| bytes.abs >= 1 })
  rows.merge!(groups)
  rows.merge!(untyped)
# Newer censuses measure the IO::Buffered buffers' resident pages; with them the row is what
# those buffers hold in memory, not their allocated size.
if held["beryl_buffers"].key?("io_buffer_resident_bytes")
  rows.delete("collector heap: 32 KiB IO::Buffered buffers (allocated, mostly untouched)")
  rows["collector heap: untyped blocks over 16 KiB other than IO buffers"] =
    delta.call(->(census) { census["heap"]["untyped_by_size"].dig(IO_BUFFER_CLASS, "bytes").to_i - census["beryl_buffers"]["io_buffer_allocated_bytes"].to_i })
  rows["IO::Buffered buffers (sockets, responses): resident pages"] = delta.call(->(census) { census["beryl_buffers"]["io_buffer_resident_bytes"].to_i })
end
  rows["glibc malloc (in use)"] = delta.call(->(census) { census["malloc"]["in_use"].to_i })
  anonymous = delta.call(->(census) { census["smaps_rollup"]["anonymous_kb"].to_i * 1024 })
  remainder_name = if held["beryl_buffers"].key?("io_buffer_resident_bytes")
                     "remainder: collector pages resident without reachable objects (freed garbage), less untouched pages of other blocks"
                   else
                     "remainder: collector pages without reachable objects, less untouched pages of reachable blocks"
                   end
  rows[remainder_name] = anonymous - rows.values.sum
  {"count" => count, "process_anonymous" => anonymous, "rows" => rows,
   "beryl_buffers_requested" => held["beryl_buffers"].transform_values { |value| value.to_f / count }}
end

markdown_out = (index = ARGV.index("--markdown")) ? ARGV.slice!(index, 2).last : nil
json_out = (index = ARGV.index("--json")) ? ARGV.slice!(index, 2).last : nil
results = ARGV.to_h { |pair| label, path = pair.split("=", 2); [label, per_connection(path)] }
labels = results.keys
names = results.values.flat_map { |result| result["rows"].keys }.uniq
lines = []
header = ["Bytes per idle connection", *labels.map { |label| "#{label} (at #{results[label]["count"]})" }]
header += labels.drop(1).map { |label| "#{label} - #{labels.first}" }
lines << "| #{header.join(" | ")} |"
lines << "|#{(["---"] + ["---:"] * (header.size - 1)).join("|")}|"
format_bytes = ->(value) { value.round.to_s.reverse.scan(/\d{1,3}/).join(",").reverse.then { |text| value.round.negative? ? "-#{text}" : text } }
names.each do |name|
  values = labels.map { |label| results[label]["rows"][name] || 0.0 }
  next if values.all? { |value| value.abs < 1 }
  differences = values.drop(1).map { |value| value - values.first }
  lines << "| #{name} | #{(values + differences).map { |value| format_bytes.call(value) }.join(" | ")} |"
end
totals = labels.map { |label| results[label]["process_anonymous"] }
lines << "| **process anonymous memory (sum of the rows)** | #{(totals + totals.drop(1).map { |value| value - totals.first }).map { |value| "**#{format_bytes.call(value)}**" }.join(" | ")} |"
puts lines
File.write(markdown_out, lines.join("\n") + "\n") if markdown_out
File.write(json_out, JSON.pretty_generate(results) + "\n") if json_out
