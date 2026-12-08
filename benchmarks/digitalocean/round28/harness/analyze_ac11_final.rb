#!/usr/bin/ruby
# AC11 done-test figures, per cell and pair, from one session's fetched results (remote/run_ac11_cells.rb):
# for the hold that passed (the pair's ceiling), the players held, the relay's CPU per relayed message,
# its resident memory per player, the collector's pause p99 and collections per minute over the held
# minutes (GC_PRINT_STATS=1, gc_events.tsv), generator_errors summed over every phase of the cell, and
# the transport evidence (ALPN answers and each generator process's sockets over h1 and h2).
# Per cell: lowest pair, median and best; per pair: each cell side by side.
#   /usr/bin/ruby analyze_ac11_final.rb SESSION_DIR      # writes SESSION_DIR/final_figures.json and final_table.md
#
# Load-generator steal (Ac11Measures.loadgen_steal): every hold's disturbed minutes are tabled, and a
# hold with any is undecided. A pair with undecided counts above what it held gives a range, and so can
# the median. Sessions from before the rule keep their recorded verdicts; their disturbed minutes are
# worked out from the saved samples.
require "json"
require_relative "remote/ac11_measures"

def median(list_of_values)
  sorted = list_of_values.compact.sort
  return nil if sorted.empty?
  middle = sorted.size / 2
  sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
end

def percentile(list_of_values, quantile)
  sorted = list_of_values.compact.sort
  return nil if sorted.empty?
  sorted[[(quantile * sorted.size).ceil - 1, 0].max]
end

def shown(value, digits = 1)
  return "n/a" if value.nil?
  value.is_a?(Float) ? value.round(digits).to_s : value.to_s
end

def read_lines(path)
  return [] unless File.exist?(path)
  File.readlines(path).map { |line| JSON.parse(line) rescue nil }.compact
end

def gc_events(dir)
  path = File.join(dir, "gc_events.tsv")
  return [] unless File.exist?(path)
  File.readlines(path).drop(1).map do |line|
    unix_s, _collection, pause_ms = line.split("\t")
    {"unix_s" => unix_s.to_f, "pause_ms" => pause_ms.to_f}
  end
end

# Every generator line of a phase (all processes), for generator_errors and the socket counts.
def generator_step_lines(dir)
  Dir[File.join(dir, "relay_load.g*.jsonl")].sort.flat_map { |path| read_lines(path).select { |line| line.key?("games") } }
end

def phase_dirs(cell_dir)
  %w[equal-load-* ramp* hold-*].flat_map { |pattern| Dir[File.join(cell_dir, pattern)].sort }.select { |dir| File.directory?(dir) }
end

# A phase's load-generator steal: as recorded, or from its saved samples, or nil without either.
def phase_steal(session_dir, pair, phase)
  return phase["loadgen_steal"] if phase["loadgen_steal"]
  dir = File.join(session_dir, "pair#{pair}", phase["phase"].to_s)
  return nil unless File.exist?(File.join(dir, "loadgen_proc_stat.tsv"))
  Ac11Measures.loadgen_steal(dir, Ac11Measures::LOADGEN_STEAL_LIMIT, Array(phase["list_of_steps"]).size)
end

# The median the pairs give, as [lowest, highest]: equal unless an undecided count could move it.
def players_median_range(cell_rows)
  [median(cell_rows.map { |row| row["ceiling_players"] || 0 }),
   median(cell_rows.map { |row| [row["ceiling_players"] || 0, *row["undecided_players"]].max })]
end

# "800", or "700 to 800 (undecided)" when steal left a higher count open.
def shown_range(low, high)
  low == high ? shown(low, 0) : "#{shown(low, 0)} to #{shown(high, 0)} (undecided)"
end

def cell_figures(session_dir, pair, label)
  summary = JSON.parse(File.read(File.join(session_dir, "pair#{pair}", "summary-pair#{pair}.json")))
  result = summary.fetch("transports").fetch(label, {})
  cell_dir = File.join(session_dir, "pair#{pair}", label)
  figures = {"pair" => pair, "label" => label, "position" => result["position"], "ceiling_players" => result["ceiling_players"] || (Array(result["undecided_games"]).empty? ? 0 : nil),
             "undecided_players" => Array(result["undecided_games"]).map { |games| games * 4 },
             "error" => result["error"], "transport_unavailable" => result["transport_unavailable"]}
  all_lines = phase_dirs(cell_dir).flat_map { |dir| generator_step_lines(dir) }
  figures["generator_errors"] = all_lines.sum { |line| line["generator_errors"].to_i }
  figures["generator_step_lines"] = all_lines.size
  figures["sockets_over_h1_max"] = all_lines.map { |line| line["sockets_over_h1"].to_i }.max
  figures["sockets_over_h2_max"] = all_lines.map { |line| line["sockets_over_h2"].to_i }.max
  figures["generator_transports"] = all_lines.map { |line| line["transport"] }.compact.uniq
  ramp = result["ramp"] || {}
  figures["ramp_last_passing_players"] = (ramp["steps"] || []).take_while { |step| step["passed"] }.map { |step| step["players"] }.last
  figures["ramp_stop"] = ramp.dig("generator_verdict", "reason")
  figures["holds"] = Array(result["holds"]).map { |hold| "#{hold["phase"].to_s.split("/").last} #{Ac11Measures.hold_verdict(hold)}" }
  figures["hold_steal"] = Array(result["holds"]).map do |hold|
    {"hold" => hold["phase"].to_s.split("/").last, "verdict" => Ac11Measures.hold_verdict(hold), "is_rule_applied" => hold.key?("loadgen_steal"),
     "loadgen_steal" => phase_steal(session_dir, pair, hold)}
  end
  figures["ramp_stopped_while_disturbed"] = !ramp.empty? && (phase_steal(session_dir, pair, ramp) || {})["stopping_minute_disturbed"] == true
  # Each phase's memory stop, recorded apart (remote/run_ac11_cells.rb add_memory_end): the relay's
  # heap ceiling (server.gc_max_heap_mib), the kernel's out of memory killer, or the MemAvailable floor.
  list_of_phases = [*Array(result["equal_load"]), ramp, *Array(result["holds"])].reject(&:empty?)
  figures["memory_end_recorded"] = !list_of_phases.empty? && list_of_phases.all? { |phase| phase.key?("memory_end") }
  figures["memory_stops"] = list_of_phases.map do |phase|
    # A session before memory_end recorded only the floor; heap ceiling and OOM kill read as unknown.
    memory_end = phase["memory_end"] || {"memory_floor" => !phase["memory_floor"].nil?}
    causes = %w[heap_ceiling_abort oom_kill memory_floor].select { |cause| memory_end[cause] }
    causes.empty? ? nil : "#{phase["phase"].to_s.split("/").last}: #{causes.join("+")}"
  end.compact
  figures["alpn"] = ramp.dig("transport", "alpn")
  figures["transport_verified_every_phase"] = [*Array(result["equal_load"]), ramp, *Array(result["holds"])].all? { |phase| phase.dig("transport", "verified") }
  held = Array(result["holds"]).find { |hold| hold["passed"] }
  return figures unless held
  steps = held.fetch("steps")
  dir = File.join(session_dir, "pair#{pair}", held.fetch("phase"))
  lines = read_lines(File.join(dir, "relay_load.jsonl")).select { |line| line.key?("games") }
  windows = lines.map { |line| [line["measured_from_unix_s"], line["measured_to_unix_s"]] }
  events = gc_events(dir)
  in_windows = events.select { |event| windows.any? { |from, to| from && to && event["unix_s"] >= from && event["unix_s"] <= to } }
  measured_seconds = windows.sum { |from, to| from && to ? to - from : 0 }
  figures.merge!(
    "held_phase" => held["phase"],
    "held_minutes" => steps.size,
    "delivery_p99_ms_worst_minute" => steps.map { |step| step["delivery_p99_ms"] }.compact.max,
    "messages_lost" => steps.sum { |step| step["messages_lost"].to_i },
    "messages_undelivered" => steps.sum { |step| step["messages_undelivered"].to_i },
    "relay_cpu_us_per_relayed_message" => median(steps.map { |step| step["relay_cpu_us_per_relayed_message"] }),
    "relay_cpu_us_per_message_handled" => median(steps.map { |step| step["relay_cpu_us_per_message_handled"] }),
    "relay_cpu_share_of_one_vcpu" => median(steps.map { |step| step["relay_cpu_share_of_one_vcpu"] }),
    "relay_rss_kb_median" => median(steps.map { |step| step["relay_rss_kb_median"] }),
    "relay_kib_per_player" => median(steps.map { |step| step["process_kb_per_player"] }),
    "relay_rss_kib_per_player_gross" => median(steps.map { |step| step["relay_rss_kb_median"] && step["players"].to_i.positive? ? step["relay_rss_kb_median"].to_f / step["players"] : nil }),
    "gc_collections_held" => in_windows.size,
    "gc_collections_per_minute" => measured_seconds.positive? ? in_windows.size * 60.0 / measured_seconds : nil,
    "gc_pause_p99_ms" => percentile(in_windows.map { |event| event["pause_ms"] }, 0.99),
    "gc_pause_max_ms" => in_windows.map { |event| event["pause_ms"] }.max,
    "steal_share_max" => steps.map { |step| step["target_steal_share"] || step["steal_share"] }.compact.max,
    "loadgen_busy_share_max" => steps.map { |step| step["loadgen_busy_share"] }.compact.max,
    "mem_available_kb_min" => steps.map { |step| step["mem_available_kb_min"] }.compact.min,
  )
  figures
end

session_dir = File.expand_path(ARGV.fetch(0))
pairs = Dir[File.join(session_dir, "pair*", "summary-pair*.json")].map { |path| path[/summary-pair(\d+)\.json\z/, 1].to_i }.sort
abort "no summary-pair<k>.json under #{session_dir}" if pairs.empty?
labels = JSON.parse(File.read(File.join(session_dir, "pair#{pairs.first}", "summary-pair#{pairs.first}.json"))).fetch("transport_order").sort_by { |label| %w[before after-h1 after-h2].index(label) || 99 }
rows = pairs.flat_map { |pair| labels.map { |label| cell_figures(session_dir, pair, label) } }
per_cell = labels.map do |label|
  cell_rows = rows.select { |row| row["label"] == label }
  ceilings = cell_rows.map { |row| row["ceiling_players"] }
  median_low, median_high = players_median_range(cell_rows)
  {"label" => label, "players_lowest" => ceilings.compact.min, "players_median" => median_low == median_high ? median_low : nil,
   "players_median_range" => [median_low, median_high], "players_best" => ceilings.compact.max,
   "generator_errors_total" => cell_rows.sum { |row| row["generator_errors"] },
   "medians_over_pairs" => %w[relay_cpu_us_per_relayed_message relay_cpu_us_per_message_handled relay_kib_per_player relay_rss_kib_per_player_gross
                              gc_pause_p99_ms gc_collections_per_minute delivery_p99_ms_worst_minute].to_h { |key| [key, median(cell_rows.map { |row| row[key] })] }}
end
File.write(File.join(session_dir, "final_figures.json"), JSON.pretty_generate({"session" => File.basename(session_dir), "per_cell" => per_cell, "rows" => rows}) + "\n")

table = +"# AC11 final figures, session #{File.basename(session_dir)}\n\n"
table << "## Players held for 10 minutes (p99 <= 50 ms, 0 lost)\n\n| Cell | Lowest pair | Median | Best | generator_errors (all phases) |\n|---|---:|---:|---:|---:|\n"
per_cell.each { |cell| table << "| #{cell["label"]} | #{shown(cell["players_lowest"], 0)} | #{shown_range(*cell["players_median_range"])} | #{shown(cell["players_best"], 0)} | #{cell["generator_errors_total"]} |\n" }
table << "\n## Per pair and cell (the held hold)\n\n| Pair | Cell | Order | Held players | Holds | Worst minute p99 ms | Relay CPU µs per relayed message | per message handled | Relay CPU share | Relay RSS MiB | KiB per player (above rest) | KiB per player (gross RSS) | GC pause p99 ms | GC max ms | Collections per minute | Steal max | Loadgen busy max | generator_errors | Transport (h1/h2 sockets max) |\n" \
         "|---|---|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|\n"
rows.each do |row|
  table << "| #{row["pair"]} | #{row["label"]} | #{row["position"]} | #{shown_range(row["ceiling_players"] || 0, [row["ceiling_players"] || 0, *row["undecided_players"]].max)} | #{row["holds"].join(", ")} | #{shown(row["delivery_p99_ms_worst_minute"])} | " \
           "#{shown(row["relay_cpu_us_per_relayed_message"])} | #{shown(row["relay_cpu_us_per_message_handled"])} | #{shown(row["relay_cpu_share_of_one_vcpu"] && row["relay_cpu_share_of_one_vcpu"] * 100)}% | " \
           "#{shown(row["relay_rss_kb_median"] && row["relay_rss_kb_median"] / 1024.0)} | #{shown(row["relay_kib_per_player"])} | #{shown(row["relay_rss_kib_per_player_gross"])} | #{shown(row["gc_pause_p99_ms"])} | #{shown(row["gc_pause_max_ms"])} | " \
           "#{shown(row["gc_collections_per_minute"])} | #{shown(row["steal_share_max"] && row["steal_share_max"] * 100, 2)}% | #{shown(row["loadgen_busy_share_max"] && row["loadgen_busy_share_max"] * 100)}% | #{row["generator_errors"]} | " \
           "#{row["generator_transports"].join("/")} (#{row["sockets_over_h1_max"]}/#{row["sockets_over_h2_max"]})#{row["transport_verified_every_phase"] ? ", verified" : ", NOT verified"} |\n"
end
table << "\n## Disturbed minutes per hold (load-generator steal over the limit)\n\n| Pair | Cell | Hold | Verdict | Minutes | Disturbed minutes (steal) | Highest steal |\n|---|---|---|---|---:|---|---:|\n"
rows.each do |row|
  row["hold_steal"].each do |hold|
    steal = hold["loadgen_steal"]
    is_disturbed = steal && !steal["disturbed_minutes"].empty?
    highest = steal && steal["minutes"].map { |minute| minute["steal_share"] }.compact.max
    table << "| #{row["pair"]} | #{row["label"]} | #{hold["hold"]} | #{hold["verdict"]}#{is_disturbed && !hold["is_rule_applied"] ? " (recorded before the rule; undecided under it)" : ""} | " \
             "#{steal ? steal["minutes"].size : "n/a"} | #{Ac11Measures.describe_disturbed_minutes(steal)} | #{highest ? "#{shown(highest * 100, 2)}%" : "n/a"} |\n"
  end
end
rows.select { |row| row["ramp_stopped_while_disturbed"] }.each { |row| table << "\nPair #{row["pair"]} #{row["label"]}: the ramp stopped in a disturbed minute, so counts above its last passing step are open.\n" }
table << "\n## Memory stops per pair and cell (heap ceiling abort, kernel OOM kill and MemAvailable floor, each apart)\n\n| Pair | Cell | Phases stopped by memory |\n|---|---|---|\n"
rows.each { |row| table << "| #{row["pair"]} | #{row["label"]} | #{Array(row["memory_stops"]).empty? ? "none" : row["memory_stops"].join("; ")}#{row["memory_end_recorded"] ? "" : " (heap ceiling and OOM kill not recorded in this session)"} |\n" }
table << "\n## Medians over pairs (held holds)\n\n| Cell | Relay CPU µs per relayed message | per message handled | KiB per player (above rest) | KiB per player (gross) | GC pause p99 ms | Collections per minute | Worst minute p99 ms |\n|---|---:|---:|---:|---:|---:|---:|---:|\n"
per_cell.each do |cell|
  cell_medians = cell["medians_over_pairs"]
  table << "| #{cell["label"]} | #{shown(cell_medians["relay_cpu_us_per_relayed_message"])} | #{shown(cell_medians["relay_cpu_us_per_message_handled"])} | #{shown(cell_medians["relay_kib_per_player"])} | #{shown(cell_medians["relay_rss_kib_per_player_gross"])} | " \
           "#{shown(cell_medians["gc_pause_p99_ms"])} | #{shown(cell_medians["gc_collections_per_minute"])} | #{shown(cell_medians["delivery_p99_ms_worst_minute"])} |\n"
end

# Host class: every droplet attempt the gate recorded (session.json host_class_attempts), or, for a
# session from before the gate, the CPU model and BogoMIPS in pairs/pair<k>/{target,loadgen}-host.txt.
session_record_path = File.join(session_dir, "session", "session.json")
session_record = File.exist?(session_record_path) ? JSON.parse(File.read(session_record_path)) : {}
table << "\n## Host class (CPU model and BogoMIPS of every droplet)\n\n"
if session_record["host_class_attempts"]
  gate = session_record["target_host_class"]
  replaced = session_record["host_class_attempts"].count { |attempt| attempt["verdict"] == "rejected" }
  table << (gate ? "gate: BogoMIPS #{gate["bogomips"]} ± #{(gate["tolerance"] * 100).round(2)}%, at most #{gate["max_attempts"]} droplets per target; " \
                   "#{replaced} target#{replaced == 1 ? "" : "s"} replaced, $#{session_record["rejected_droplets_cost_usd"] || 0} for the replaced droplets\n\n"
                : "no gate in this session; recorded only\n\n")
  table << "| Role | Attempt | Droplet id | CPU model | BogoMIPS | Verdict |\n|---|---:|---:|---|---:|---|\n"
  session_record["host_class_attempts"].sort_by { |attempt| [attempt["role"], attempt["attempt"]] }.each do |attempt|
    table << "| #{attempt["role"]} | #{attempt["attempt"]} | #{attempt["droplet_id"]} | #{attempt["model_name"] || "unread"} | #{attempt["bogomips"] || "unread"} | #{attempt["verdict"]} |\n"
  end
else
  table << "no host class gate in this session; from pairs/pair<k>/*-host.txt\n\n| Role | CPU model | BogoMIPS |\n|---|---|---:|\n"
  Dir[File.join(session_dir, "pairs", "pair*", "*-host.txt")].sort.each do |path|
    text = File.read(path)
    table << "| p#{path[/pair(\d+)/, 1]}-#{File.basename(path, "-host.txt")} | #{text[/^Model name:\s*(.+)$/, 1]&.strip} | #{text[/^BogoMIPS:\s*([\d.]+)/, 1]} |\n"
  end
end
File.write(File.join(session_dir, "final_table.md"), table)
puts table
