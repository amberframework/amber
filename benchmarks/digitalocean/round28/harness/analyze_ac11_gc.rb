#!/usr/bin/ruby
# AC11 collector sessions (cells/AC11-gc-*.json): one row per phase (a fresh relay at one fixed
# count), from the phase directory remote/run_ac11_cells.rb wrote, and one row per cell and count
# (the median of its phases).
#
#   /usr/bin/ruby analyze_ac11_gc.rb SESSION_DIR [SESSION_DIR...] [--json OUT.json] [--markdown OUT.md]
#
# Every figure is taken over the measured window: from the latest first-step measured_from_unix_s
# to the earliest last-step measured_to_unix_s of the generator processes (relay_load.g*.jsonl),
# matched to the relay's collector record (collector.jsonl) by unix_ms.
# - bytes per relayed message: the change in GC.stats total_bytes between the first and last
#   collector samples in the window, over the relayed messages in the same seconds (the summed
#   relay_in_messages_per_s of the processes, averaged over the steps, times the seconds);
# - collections per minute: the change in gc_no over those seconds;
# - pauses: pre_stop_world to post_start_world for every collection inside the window, from the
#   collector's own events; the GC_PRINT_STATS journal count is kept beside them as a check;
# - delivery p99: per step the highest of the processes' p99s (as AC5); the phase's figure is
#   the worst step (minute);
# - CPU per relayed message: the change in utime + stime ticks (100 a second) over the messages;
# - settings taking effect: gc_no per minute, the heap at start (gc_initial_heap_mib) and the
#   GC_PRINT_STATS "Marked from N dirty pages" lines that only incremental mode prints;
# - memory: the relay's peak RSS and heap in the window, and the machine's memory per player
#   (steps.json machine_kb_per_player, the drop in MemAvailable from the relay at rest) projected
#   to 1,000 players from MemAvailable at rest.
require "json"

P99_BUDGET_MS = 50.0
PROJECTED_PLAYERS = 1_000

def percentile(list, fraction)
  return nil if list.empty?
  sorted = list.sort
  sorted[[(fraction * sorted.size).ceil - 1, 0].max]
end

def median(list)
  list = list.compact
  return nil if list.empty?
  sorted = list.sort
  sorted.size.odd? ? sorted[sorted.size / 2] : (sorted[sorted.size / 2 - 1] + sorted[sorted.size / 2]) / 2.0
end

def read_jsonl(path)
  File.exist?(path) ? File.readlines(path).map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) rescue nil }.compact : []
end

def tsv_first(path)
  return nil unless File.exist?(path)
  rows = File.readlines(path)
  header = rows.shift.chomp.split("\t")
  header.zip(rows.first.chomp.split("\t").map(&:to_f)).to_h
end

def analyze_phase(dir, cell, kit)
  name = "#{cell}/#{File.basename(dir)}"
  list_of_processes = Dir[File.join(dir, "relay_load.g*.jsonl")].sort.map { |path| read_jsonl(path).select { |line| line.key?("games") } }
  list_of_processes.reject!(&:empty?)
  return {"phase" => name, "error" => "no generator steps"} if list_of_processes.empty?
  steps = list_of_processes.map(&:size).min
  list_of_samples = read_jsonl(File.join(dir, "collector.jsonl"))
  return {"phase" => name, "error" => "no collector record"} if list_of_samples.empty?
  from_ms = list_of_processes.map { |lines| lines.first["measured_from_unix_s"] }.max * 1000
  to_ms = list_of_processes.map { |lines| lines[steps - 1]["measured_to_unix_s"] }.min * 1000
  inside = list_of_samples.select { |sample| sample["unix_ms"] >= from_ms && sample["unix_ms"] <= to_ms }
  return {"phase" => name, "error" => "fewer than 2 collector samples in the window"} if inside.size < 2
  first = inside.first
  last = inside.last
  seconds = (last["ns"] - first["ns"]) / 1.0e9
  rate = (0...steps).map { |index| list_of_processes.sum { |lines| lines[index]["relay_in_messages_per_s"].to_f } }.sum / steps
  messages = rate * seconds
  list_of_events = inside[1..-1].flat_map { |sample| sample["list_of_events"] || [] }.select { |(_event, at)| at >= first["ns"] && at <= last["ns"] }
  list_of_pauses = []
  stop_at = nil
  list_of_events.each do |(event, at)|
    if event == "pre_stop_world"
      stop_at = at
    elsif event == "post_start_world" && stop_at
      list_of_pauses << (at - stop_at) / 1.0e6
      stop_at = nil
    end
  end
  ticks = (last["utime_ticks"] + last["stime_ticks"]) - (first["utime_ticks"] + first["stime_ticks"])
  minute_p99 = (0...steps).map { |index| list_of_processes.map { |lines| lines[index]["delivery_p99_ms"].to_f }.max }
  record = File.exist?(File.join(dir, "steps.json")) ? JSON.parse(File.read(File.join(dir, "steps.json"))) : {}
  list_of_steps = record.fetch("steps", [])
  at_rest = tsv_first(File.join(dir, "relay.tsv"))
  machine_kb_per_player = median(list_of_steps.map { |step| step["machine_kb_per_player"] })
  rest_available_kb = at_rest && at_rest["mem_available_kb"]
  projected = rest_available_kb && machine_kb_per_player ? (rest_available_kb - machine_kb_per_player * PROJECTED_PLAYERS) / 1024.0 : nil
  journal = File.exist?(File.join(dir, "gc_events.tsv")) ? File.readlines(File.join(dir, "gc_events.tsv")).size - 1 : nil
  # Incremental (generational) mode shows in GC_PRINT_STATS as "Marked from N dirty pages" lines.
  journal_text = File.exist?(File.join(dir, "relay_gc_journal.txt")) ? File.read(File.join(dir, "relay_gc_journal.txt")) : ""
  relay_environment = (JSON.parse(File.read(File.join(dir, "phase_environment.json")))["relay"] rescue {})
  {
    "phase" => name, "cell" => cell, "kit" => kit, "games" => list_of_processes.sum { |lines| lines.first["games"].to_i },
    "players" => list_of_processes.sum { |lines| lines.first["games"].to_i } * 4,
    "relay_environment" => relay_environment.reject { |key, _| %w[GC_PRINT_STATS RELAY_COLLECTOR_RECORD].include?(key) },
    "window_s" => seconds.round(1), "relayed_messages_per_s" => rate.round(1),
    "bytes_per_message" => ((last["total_bytes"] - first["total_bytes"]) / messages).round(1),
    "collections_per_min" => ((last["gc_no"] - first["gc_no"]) / seconds * 60).round(1),
    "pauses" => list_of_pauses.size,
    "pause_p50_ms" => percentile(list_of_pauses, 0.50)&.round(2), "pause_p99_ms" => percentile(list_of_pauses, 0.99)&.round(2),
    "pause_max_ms" => list_of_pauses.max&.round(2),
    "stopped_share_percent" => (list_of_pauses.sum / (seconds * 1000) * 100).round(3),
    "delivery_p99_ms_by_minute" => minute_p99, "delivery_p99_ms" => minute_p99.max,
    "delivery_p99_budget_share_percent" => (minute_p99.max / P99_BUDGET_MS * 100).round(1),
    "messages_lost" => list_of_processes.sum { |lines| lines.first(steps).sum { |line| line["messages_lost"].to_i } },
    "messages_undelivered" => list_of_processes.sum { |lines| lines.first(steps).sum { |line| line["messages_undelivered"].to_i } },
    "phones_gone" => list_of_processes.sum { |lines| lines.first(steps).sum { |line| line["phones_gone"].to_i } },
    "heap_at_start_mib" => (list_of_samples.first["heap_size"] / 1048576.0).round(1),
    "heap_max_mib" => (inside.map { |sample| sample["heap_size"] }.max / 1048576.0).round(1),
    "rss_max_mib" => (inside.map { |sample| sample["rss_kib"] }.max / 1024.0).round(1),
    "relay_cpu_percent" => (ticks / 100.0 / seconds * 100).round(1),
    "cpu_us_per_message" => (ticks / 100.0 / messages * 1.0e6).round(2),
    "machine_kb_per_player" => machine_kb_per_player,
    "mem_available_at_rest_mib" => rest_available_kb && (rest_available_kb / 1024.0).round(1),
    "mem_available_min_mib" => list_of_steps.map { |step| step["mem_available_kb_min"] }.compact.min&.then { |kb| (kb / 1024.0).round(1) },
    "projected_mem_available_mib_at_1000_players" => projected&.round(1),
    "steal_share_max" => list_of_steps.map { |step| step["target_steal_share"] }.compact.max,
    "loadgen_busy_max" => list_of_steps.map { |step| step["loadgen_busy_share"] }.compact.max,
    "gc_print_stats_collections" => journal,
    "gc_print_stats_dirty_page_marks" => journal_text.scan("dirty pages").size,
    "collector_events_lost" => inside[1..-1].sum { |sample| sample["events_lost"].to_i },
    "phase_passed" => record["passed"],
  }
end

def list_of_phase_rows(session_dir)
  Dir[File.join(session_dir, "pair*", "summary-pair*.json")].sort.flat_map do |summary_path|
    pair_dir = File.dirname(summary_path)
    summary = JSON.parse(File.read(summary_path))
    summary.fetch("transports").values.flat_map do |cell|
      Dir[File.join(pair_dir, cell["label"], "*games-r*")].sort.map do |dir|
        analyze_phase(dir, cell["label"], cell["kit"]).merge("session" => File.basename(session_dir), "pair" => summary["pair"])
      end
    end
  end
end

COLUMNS = %w[players bytes_per_message collections_per_min pause_p50_ms pause_p99_ms pause_max_ms stopped_share_percent delivery_p99_ms
             messages_lost rss_max_mib heap_max_mib cpu_us_per_message projected_mem_available_mib_at_1000_players]

def table(list_of_rows, key_columns)
  columns = key_columns + COLUMNS
  text = "| " + columns.join(" | ") + " |\n|" + columns.map { "---" }.join("|") + "|\n"
  list_of_rows.each { |row| text << "| " + columns.map { |column| row[column].to_s }.join(" | ") + " |\n" }
  text
end

args = ARGV.dup
json_out = (index = args.index("--json")) ? args.slice!(index, 2).last : nil
markdown_out = (index = args.index("--markdown")) ? args.slice!(index, 2).last : nil
abort "usage: analyze_ac11_gc.rb SESSION_DIR... [--json OUT] [--markdown OUT]" if args.empty?
list_of_rows = args.flat_map { |dir| list_of_phase_rows(dir) }
good = list_of_rows.reject { |row| row["error"] }
list_of_medians = good.group_by { |row| [row["cell"], row["players"]] }.sort_by { |(cell, players), _| [players, cell] }.map do |(cell, players), rows|
  row = {"cell" => cell, "players" => players, "phases" => rows.size}
  (COLUMNS - %w[players]).each { |column| row[column] = median(rows.map { |phase_row| phase_row[column] })&.then { |value| value.is_a?(Float) ? value.round(2) : value } }
  row["messages_lost"] = rows.sum { |phase_row| phase_row["messages_lost"].to_i + phase_row["messages_undelivered"].to_i }
  row
end
markdown = +"## Per phase\n\n" << table(list_of_rows.map { |row| row.merge("phase" => "#{row["session"]}/p#{row["pair"]}/#{row["phase"]}#{row["error"] ? " (#{row["error"]})" : ""}") }, %w[phase])
markdown << "\n## Per cell and count (median of phases; lost is lost + undelivered summed)\n\n" << table(list_of_medians, %w[cell phases])
File.write(json_out, JSON.pretty_generate({"phases" => list_of_rows, "medians" => list_of_medians})) if json_out
File.write(markdown_out, markdown) if markdown_out
puts markdown
