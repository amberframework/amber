#!/usr/bin/ruby
# One ramp step of every pair and cell of an AC11 session side by side, so CPU per message compares at
# equal load (held holds run at each cell's own ceiling, and CPU per message falls as load rises).
#   /usr/bin/ruby analyze_ramp_step.rb SESSION_DIR [PLAYERS]   # default 700; writes SESSION_DIR/ramp_<PLAYERS>.md and .json
require "json"

COLUMNS = {"relay_cpu_us_per_message_handled" => ["CPU µs per message handled", 2], "delivery_p99_ms" => ["p99 ms", 1],
           "process_kb_per_player" => ["KiB per player above rest", 1], "gc_collections" => ["Collections in the step", 0]}.freeze

def median(list_of_values)
  sorted = list_of_values.compact.sort
  return nil if sorted.empty?
  middle = sorted.size / 2
  sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
end

def shown(value, digits)
  value.nil? ? "n/a" : format("%.#{digits}f", value)
end

session_dir = File.expand_path(ARGV.fetch(0))
players = Integer(ARGV[1] || 700)
cells = JSON.parse(File.read(File.join(session_dir, "session", "session.json"))).fetch("plan").fetch("transport_cells").map { |cell| cell["label"] }
pairs = Dir[File.join(session_dir, "pair[0-9]*")].map { |dir| dir[/\d+\z/].to_i }.sort
rows = pairs.flat_map do |pair|
  cells.map do |cell|
    path = File.join(session_dir, "pair#{pair}", cell, "ramp", "steps.json")
    steps = File.exist?(path) ? JSON.parse(File.read(path)).fetch("steps") : []
    step = steps.find { |candidate| candidate["players"] == players }
    {"pair" => pair, "cell" => cell, "reached" => !step.nil?, "last_step_players" => steps.map { |candidate| candidate["players"].to_i }.max,
     "passed" => step && step["passed"], "fail_reasons" => step && step["fail_reasons"]}.merge(COLUMNS.keys.to_h { |key| [key, step && step[key]] })
  end
end
# Medians use only the pairs where every cell reached the step, so each cell's median covers the same pairs.
shared_pairs = pairs.select { |pair| rows.select { |row| row["pair"] == pair }.all? { |row| row["reached"] } }
medians = cells.to_h { |cell| [cell, COLUMNS.keys.to_h { |key| [key, median(rows.select { |row| row["cell"] == cell && shared_pairs.include?(row["pair"]) }.map { |row| row[key] })] }] }

table = +"# Ramp step at #{players} players, session #{File.basename(session_dir)}\n\n"
table << "| Pair | Cell | #{COLUMNS.values.map(&:first).join(" | ")} | Step |\n|---|---|#{"---:|" * COLUMNS.size}---|\n"
rows.each do |row|
  verdict = !row["reached"] ? "not reached (last step #{row["last_step_players"] || "none"})" : row["passed"] ? "passed" : "failed: #{Array(row["fail_reasons"]).join("; ")}"
  table << "| #{row["pair"]} | #{row["cell"]} | #{COLUMNS.map { |key, (_, digits)| shown(row[key], digits) }.join(" | ")} | #{verdict} |\n"
end
medians.each { |cell, values| table << "| median | #{cell} | #{COLUMNS.map { |key, (_, digits)| shown(values[key], digits) }.join(" | ")} | pairs #{shared_pairs.join(", ")} |\n" }
File.write(File.join(session_dir, "ramp_#{players}.md"), table)
File.write(File.join(session_dir, "ramp_#{players}.json"), JSON.pretty_generate("players" => players, "rows" => rows, "median_pairs" => shared_pairs, "medians" => medians) + "\n")
puts table
