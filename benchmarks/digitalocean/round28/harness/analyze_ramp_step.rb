#!/usr/bin/ruby
# Every pair and cell of an AC11 session side by side at one player count, so CPU per message and
# memory per player compare at equal load (held holds run at each cell's own ceiling, and CPU per
# message falls as load rises).
#   /usr/bin/ruby analyze_ramp_step.rb SESSION_DIR [PLAYERS]   # default 700; writes SESSION_DIR/ramp_<PLAYERS>.md and .json
#
# A session with an equal-load phase at PLAYERS (remote/run_ac11_cells.rb, 5 minutes a cell) is read
# from that phase: CPU and memory are the median of its minutes, p99 the worst minute, collections the
# sum. A cell still disturbed by load-generator steal after its repeats is shown, and its pair is left
# out of every median. An older session is read from the ramp's one-minute step, as H2F-5 and H2F-6
# published it; a disturbed step is marked and stays in the medians.
# An HTTP/2 cell is also given against the HTTP/1.1 cell of the same kit build, per pair and at the median.
require "json"
require_relative "remote/ac11_measures"

PLAYERS_PER_GAME = 4
COLUMNS = {"relay_cpu_us_per_message_handled" => ["CPU µs per message handled", 2], "process_kb_per_player" => ["KiB per player above rest", 1],
           "delivery_p99_ms" => ["p99 ms", 1], "gc_collections" => ["Collections", 0]}.freeze
COMPARED = %w[relay_cpu_us_per_message_handled process_kb_per_player].freeze

def median(list_of_values)
  sorted = list_of_values.compact.sort
  return nil if sorted.empty?
  middle = sorted.size / 2
  sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
end

def shown(value, digits)
  value.nil? ? "n/a" : format("%.#{digits}f", value)
end

# The deciding equal-load phase of a cell: [folder, record] of its last run, or nil without one.
def equal_load_phase(cell_dir, players)
  name = "equal-load-#{players / PLAYERS_PER_GAME}games"
  paths = Dir[File.join(cell_dir, "#{name}{,-repeat*}", "steps.json")]
  path = paths.max_by { |candidate| candidate[/-repeat(\d+)/, 1].to_i }
  path && [File.dirname(path), JSON.parse(File.read(path))]
end

def equal_load_row(record)
  steps = record.fetch("steps")
  steal = record.fetch("loadgen_steal")
  is_complete = steps.size == record.fetch("list_of_steps").size
  {"source" => "equal load", "reached" => is_complete, "minutes" => steps.size, "passed" => is_complete && steps.all? { |step| step["passed"] },
   "fail_reasons" => steps.flat_map { |step| Array(step["fail_reasons"]) } + Array(record["phase_fail_reasons"]),
   "disturbed_minutes" => Ac11Measures.describe_disturbed_minutes(steal), "is_counted" => is_complete && steal["disturbed_minutes"].empty?,
   "relay_cpu_us_per_message_handled" => median(steps.map { |step| step["relay_cpu_us_per_message_handled"] }),
   "process_kb_per_player" => median(steps.map { |step| step["process_kb_per_player"] }),
   "delivery_p99_ms" => steps.map { |step| step["delivery_p99_ms"] }.compact.max, "gc_collections" => steps.map { |step| step["gc_collections"] }.compact.sum}
end

def ramp_row(cell_dir, players)
  dir = File.join(cell_dir, "ramp")
  record = File.exist?(File.join(dir, "steps.json")) ? JSON.parse(File.read(File.join(dir, "steps.json"))) : {"steps" => []}
  steps = record.fetch("steps")
  index = steps.index { |candidate| candidate["players"] == players }
  step = index && steps[index]
  steal = record["loadgen_steal"]
  steal ||= Ac11Measures.loadgen_steal(dir, Ac11Measures::LOADGEN_STEAL_LIMIT, record["list_of_steps"].size) if File.exist?(File.join(dir, "loadgen_proc_stat.tsv"))
  {"source" => "ramp step", "reached" => !step.nil?, "minutes" => step ? 1 : 0, "last_step_players" => steps.map { |candidate| candidate["players"].to_i }.max,
   "passed" => step && step["passed"], "fail_reasons" => step && step["fail_reasons"], "is_counted" => !step.nil?,
   "disturbed_minutes" => step && Ac11Measures.describe_disturbed_minutes(steal && steal.merge("minutes" => [steal["minutes"][index]]))}
    .merge(COLUMNS.keys.to_h { |key| [key, step && step[key]] })
end

# "+7.8%" of VALUES against BASE for each compared column, or nil without a base.
def changes(values, base)
  COMPARED.to_h { |key| [key, base && base[key] && values[key] ? ((values[key] / base[key].to_f - 1) * 100).round(1) : nil] }
end

def shown_changes(change)
  change.values.any? ? change.values.map { |value| value ? format("%+.1f%%", value) : "n/a" }.join(", ") : ""
end

session_dir = File.expand_path(ARGV.fetch(0))
players = Integer(ARGV[1] || 700)
list_of_cells = JSON.parse(File.read(File.join(session_dir, "session", "session.json"))).fetch("plan").fetch("transport_cells")
cells = list_of_cells.map { |cell| cell["label"] }
base_of = list_of_cells.select { |cell| cell["transport"] == "h2" }.to_h do |cell|
  base = list_of_cells.find { |candidate| candidate["transport"] == "h1" && candidate["kit"] == cell["kit"] }
  [cell["label"], base && base["label"]]
end
pairs = Dir[File.join(session_dir, "pair[0-9]*")].map { |dir| dir[/\d+\z/].to_i }.sort
has_equal_load = pairs.any? { |pair| cells.any? { |cell| equal_load_phase(File.join(session_dir, "pair#{pair}", cell), players) } }
rows = pairs.flat_map do |pair|
  cells.map do |cell|
    cell_dir = File.join(session_dir, "pair#{pair}", cell)
    _, record = equal_load_phase(cell_dir, players)
    row = if record then equal_load_row(record)
          elsif has_equal_load then {"source" => "equal load", "reached" => false, "minutes" => 0, "is_counted" => false}
          else ramp_row(cell_dir, players)
          end
    {"pair" => pair, "cell" => cell}.merge(row)
  end
end
rows.each do |row|
  base = rows.find { |candidate| candidate["pair"] == row["pair"] && candidate["cell"] == base_of[row["cell"]] }
  row["percent_against_h1"] = changes(row, base)
end
# Medians use only the pairs where every cell counts, so each cell's median covers the same pairs.
shared_pairs = pairs.select { |pair| rows.select { |row| row["pair"] == pair }.all? { |row| row["is_counted"] } }
medians = cells.to_h { |cell| [cell, COLUMNS.keys.to_h { |key| [key, median(rows.select { |row| row["cell"] == cell && shared_pairs.include?(row["pair"]) }.map { |row| row[key] })] }] }
medians.each { |cell, values| values["percent_against_h1"] = changes(values, medians[base_of[cell]]) }

table = +"# #{has_equal_load ? "Equal load" : "Ramp step"} at #{players} players, session #{File.basename(session_dir)}\n\n"
table << "| Pair | Cell | #{COLUMNS.values.map(&:first).join(" | ")} | Against h1: CPU, KiB | Minutes | Disturbed minutes (steal) | Result |\n|---|---|#{"---:|" * COLUMNS.size}---|---:|---|---|\n"
rows.each do |row|
  verdict = !row["reached"] ? "not measured in full (#{row["source"] == "ramp step" ? "last step #{row["last_step_players"] || "none"}" : "#{row["minutes"]} minutes"})" : row["passed"] ? "passed" : "failed: #{Array(row["fail_reasons"]).join("; ")}"
  verdict += "; pair left out of the medians" if row["reached"] && !row["is_counted"]
  table << "| #{row["pair"]} | #{row["cell"]} | #{COLUMNS.map { |key, (_, digits)| shown(row[key], digits) }.join(" | ")} | #{shown_changes(row["percent_against_h1"])} | #{row["minutes"]} | #{row["disturbed_minutes"] || "n/a"} | #{verdict} |\n"
end
medians.each do |cell, values|
  table << "| median | #{cell} | #{COLUMNS.map { |key, (_, digits)| shown(values[key], digits) }.join(" | ")} | #{shown_changes(values["percent_against_h1"])} | | | #{shared_pairs.empty? ? "no pair measured every cell undisturbed" : "pairs #{shared_pairs.join(", ")}"} |\n"
end
File.write(File.join(session_dir, "ramp_#{players}.md"), table)
File.write(File.join(session_dir, "ramp_#{players}.json"), JSON.pretty_generate("players" => players, "rows" => rows, "median_pairs" => shared_pairs, "medians" => medians) + "\n")
puts table
