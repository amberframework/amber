#!/usr/bin/ruby
# For each phase folder of the given AC11 sessions and cells: per Boehm collection (GC_PRINT_STATS
# journal) the heap size, the in-use (live after marking) size, the bytes freed and the pause;
# summarized over the second half of the phase's collections, with the phase's player count and
# relay RSS. Usage: gc_heap_vs_live.rb SESSION_DIR... [--cells before,after-h1] [--phases hold|ramp|all]
require "json"

args = ARGV.dup
cells = (i = args.index("--cells")) ? args.slice!(i, 2)[1].split(",") : %w[before after-h1 after-h2]
phase_kind = (i = args.index("--phases")) ? args.slice!(i, 2)[1] : "hold"

def parse_collections(journal_path)
  list_of_collections = []
  current = nil
  File.foreach(journal_path) do |line|
    if (m = line.match(/GC #(\d+) freed (-?\d+) bytes, heap (\d+) KiB \(\+ (\d+) KiB unmapped \+ (\d+) KiB internal\)/))
      current = {"n" => m[1].to_i, "freed_kib" => m[2].to_i / 1024.0, "heap_kib" => m[3].to_i, "unmapped_kib" => m[4].to_i, "internal_kib" => m[5].to_i}
      list_of_collections << current
    elsif current && (m = line.match(/In-use heap: (\d+)% \((\d+) KiB pointers \+ (\d+) KiB other\)/))
      current["in_use_kib"] = m[2].to_i + m[3].to_i
      current["pointers_kib"] = m[2].to_i
    elsif current && (m = line.match(/(\d+) finalization entries/))
      current["finalizers"] = m[1].to_i
    elsif current && (m = line.match(/Complete collection took (\d+) ms (\d+) ns/))
      current["pause_ms"] = m[1].to_i + m[2].to_i / 1e6
    end
  end
  list_of_collections
end

def median(values)
  sorted = values.compact.sort
  return nil if sorted.empty?
  sorted[sorted.size / 2]
end

rows = []
ARGV.replace(args)
ARGV.each do |session|
  Dir.glob(File.join(session, "pair*", "{#{cells.join(",")}}", "*")).sort.each do |phase_dir|
    next unless File.directory?(phase_dir)
    kind = File.basename(phase_dir).start_with?("hold") ? "hold" : "ramp"
    next unless phase_kind == "all" || phase_kind == kind
    steps_path = File.join(phase_dir, "steps.json")
    journal = File.join(phase_dir, "relay_gc_journal.txt")
    next unless File.exist?(steps_path) && File.exist?(journal)
    steps = JSON.parse(File.read(steps_path))
    list_of_steps = steps["steps"] || []
    next if list_of_steps.empty?
    collections = parse_collections(journal)
    late = collections.last([collections.size / 2, 1].max)
    players = list_of_steps.map { |step| step["players"] }.max
    rss = median(list_of_steps.map { |step| step["relay_rss_kb_median"] })
    rest = list_of_steps.first["relay_rss_kb_at_rest"]
    minutes = list_of_steps.sum { |step| step["measured_seconds"].to_f } / 60.0
    rows << {"session" => File.basename(session), "phase" => phase_dir.split("/").last(3).join("/"), "passed" => steps["passed"],
             "players" => players, "minutes" => minutes.round(1),
             "collections" => collections.size, "per_min" => (list_of_steps.sum { |step| step["gc_collections"].to_i } / minutes).round(2),
             "heap_mib" => (median(late.map { |c| c["heap_kib"] }).to_f / 1024).round(1),
             "live_mib" => (median(late.map { |c| c["in_use_kib"] }).to_f / 1024).round(1),
             "live_kib_per_player" => (median(late.map { |c| c["in_use_kib"] }).to_f / players).round(1),
             "heap_over_live" => (median(late.map { |c| c["heap_kib"].to_f / c["in_use_kib"] if c["in_use_kib"].to_i > 0 }).to_f).round(2),
             "freed_mib" => (median(late.map { |c| c["freed_kib"] }).to_f / 1024).round(1),
             "pointers_mib" => (median(late.map { |c| c["pointers_kib"] }).to_f / 1024).round(1),
             "finalizers" => median(late.map { |c| c["finalizers"] }),
             "pause_ms_med" => median(late.map { |c| c["pause_ms"] })&.round(1),
             "pause_ms_max" => late.map { |c| c["pause_ms"].to_f }.max&.round(1),
             "rss_mib" => (rss.to_f / 1024).round(1), "rss_rest_mib" => (rest.to_f / 1024).round(1)}
  end
end
keys = rows.first&.keys || []
puts keys.join("\t")
rows.each { |row| puts row.values_at(*keys).join("\t") }
