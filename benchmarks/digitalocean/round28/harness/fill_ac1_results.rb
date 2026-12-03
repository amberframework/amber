#!/usr/bin/ruby
# Fills AC1/RESULTS.md's table placeholders from each session's summary_table.md and summary.json,
# so every number in the report comes from analyze.rb's output. Run from the harness folder after
# analyze.rb has run on every AC1 session:
#   /usr/bin/ruby fill_ac1_results.rb
# It replaces each placeholder once (P0_TABLE, KEPT_P1, ...); the committed RESULTS.md is already
# filled, so a rerun stops at the first missing placeholder and changes nothing.
require "json"

AC1 = File.expand_path("../AC1", __dir__)
SESSIONS = {
  "P0" => "ac1-202612032143", "P1" => "ac1-202612032002", "P2" => "ac1-202612032035",
  "P3" => "ac1-202612032200", "routes" => "ac1-202612032033", "idle" => "ac1-202612032149",
}.freeze

def summary(session)
  JSON.parse(File.read(File.join(AC1, session, "summary.json")))
end

def table_lines(session)
  File.readlines(File.join(AC1, session, "summary_table.md"), chomp: true)
end

# The throughput table is the first block of the summary table; the idle table (if any) follows a blank line.
def throughput_table(session)
  table_lines(session).take_while { |line| !line.strip.empty? }.join("\n")
end

def idle_table(session)
  lines = table_lines(session)
  start = lines.index { |line| line.start_with?("| Idle cell") }
  lines[start..-1].take_while { |line| line.start_with?("|") }.join("\n")
end

def all_runs(session)
  summary(session)["cells"].values.flat_map { |cell| cell["runs"] }
end

def kept(session)
  runs = all_runs(session)
  "#{runs.count { |run| !run["excluded"] }}/#{runs.size}"
end

def excluded(session)
  all_runs(session).count { |run| run["excluded"] }
end

def median(values)
  sorted = values.compact.sort
  return nil if sorted.empty?
  middle = sorted.size / 2
  sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
end

def cell_cpu(session, name)
  runs = summary(session)["cells"].fetch(name)["runs"].reject { |run| run["excluded"] }
  median(runs.map { |run| run["cpu_us_per_request"] })
end

def cost(session)
  format("$%.2f", JSON.parse(File.read(File.join(AC1, session, "session", "session.json")))["estimated_cost_usd"])
end

diff_rows = ["| Payload | Connections | D-old (OpenSSL) | D-new (Beryl) | D-new against D-old | D-old + Beryl (attribution) |",
             "|---|---:|---:|---:|---:|---:|"]
%w[P0 P1 P2 P3].each do |payload|
  session = SESSIONS.fetch(payload)
  [16, 256].each do |connections|
    old_cpu = cell_cpu(session, "T1-Dold-#{payload}-C#{connections}-R1002-dold")
    new_cpu = cell_cpu(session, "T1-Dnew-#{payload}-C#{connections}-R1002-dnew")
    attribution = payload == "P1" ? format("%.1f", cell_cpu(session, "T1-Dold-P1-C#{connections}-R1002-dmid")) : ""
    diff_rows << format("| %s | %d | %.1f | %.1f | %+.1f%% | %s |", payload, connections, old_cpu, new_cpu, (new_cpu / old_cpu - 1) * 100, attribution)
  end
end

path = File.join(AC1, "RESULTS.md")
text = File.read(path)
fills = {
  "P0_TABLE" => throughput_table(SESSIONS["P0"]),
  "P1_TABLE" => throughput_table(SESSIONS["P1"]),
  "P2_TABLE" => throughput_table(SESSIONS["P2"]),
  "P3_TABLE" => throughput_table(SESSIONS["P3"]),
  "ROUTE_TABLE" => throughput_table(SESSIONS["routes"]),
  "IDLE_TABLE" => idle_table(SESSIONS["idle"]),
  "DIFF_TABLE" => diff_rows.join("\n"),
  "EXCL_COUNTS" => SESSIONS.map { |kind, session| "#{excluded(session)} runs in #{%w[routes idle].include?(kind) ? "the #{kind} session" : kind}" }.join(", "),
}
SESSIONS.each do |kind, session|
  fills["KEPT_#{kind}"] = kept(session)
  fills["COST_#{kind}"] = cost(session)
end
fills.each do |placeholder, value|
  abort("#{placeholder} placeholder missing") unless text.include?(placeholder)
  text = text.sub(placeholder) { value }
end
File.write(path, text)
SESSIONS.each { |kind, session| puts "#{kind} #{session}: kept #{kept(session)}, cost #{cost(session)}" }
