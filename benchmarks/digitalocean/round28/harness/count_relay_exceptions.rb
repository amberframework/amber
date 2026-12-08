#!/usr/bin/ruby
# Exceptions in each cell's relay log. The phase journals (relay_journal.txt) accumulate across phases,
# so this reads each target's whole boot journal and assigns lines by relay pid (steps.json relay_pid).
#   /usr/bin/ruby count_relay_exceptions.rb SESSION_DIR      # writes SESSION_DIR/relay_exceptions.md and .json
require "json"
require "zlib"

EXCEPTION_LINE = /Unhandled exception|KeyWiped|\([A-Z][\w:]*(?:Error|Exception|Wiped)\w*\)|Invalid memory access|\b(?:ERROR|FATAL)\b/.freeze

session_dir = File.expand_path(ARGV.fetch(0))
rows = Dir[File.join(session_dir, "pair[0-9]*")].sort.flat_map do |pair_dir|
  pair = pair_dir[/\d+\z/].to_i
  journal = File.join(session_dir, "target-journals", "p#{pair}-target.journal.txt.gz")
  lines = File.exist?(journal) ? Zlib::GzipReader.open(journal) { |io| io.read.force_encoding("UTF-8").scrub.lines } : nil
  warn "pair #{pair}: no target journal" unless lines
  warn "pair #{pair}: journald dropped lines" if lines && lines.any? { |line| line =~ /Suppressed \d+ messages|journal.*(?:rotat|vacuum).*delet/i }
  Dir[File.join(pair_dir, "*", "*", "steps.json")].sort.map do |path|
    pid = JSON.parse(File.read(path))["relay_pid"]
    phase = File.dirname(path)
    of_relay = lines && lines.select { |line| line.include?("[#{pid}]: ") && line.include?("game_relay") }
    matches = (of_relay || []).grep(EXCEPTION_LINE).map { |line| line.split("[#{pid}]: ", 2).last.strip }
    {"pair" => pair, "cell" => File.basename(File.dirname(phase)), "phase" => File.basename(phase), "relay_pid" => pid,
     "relay_log_lines" => of_relay && of_relay.size, "key_wiped" => matches.count { |line| line.include?("KeyWiped") },
     "unhandled" => matches.count { |line| line.include?("Unhandled exception") }, "all_exception_lines" => matches.size,
     "distinct" => matches.map { |line| line.gsub(/\d{4}-\d\d-\d\dT\S+|0x\h+|\d+/, "N")[0, 200] }.group_by(&:itself).transform_values(&:size)}
  end
end

table = +"# Exceptions in each cell's relay log, session #{File.basename(session_dir)}\n\n| Pair | Cell | Phases | Relay log lines read | KeyWiped | Unhandled exception | All exception or error lines |\n|---|---|---:|---:|---:|---:|---:|\n"
rows.group_by { |row| row.values_at("pair", "cell") }.each do |(pair, cell), phases|
  table << "| #{pair} | #{cell} | #{phases.size} | #{%w[relay_log_lines key_wiped unhandled all_exception_lines].map { |key| phases.sum { |row| row[key].to_i } }.join(" | ")} |\n"
end
File.write(File.join(session_dir, "relay_exceptions.md"), table)
File.write(File.join(session_dir, "relay_exceptions.json"), JSON.pretty_generate(rows) + "\n")
puts table
rows.flat_map { |row| row["distinct"].to_a }.group_by(&:first).each { |text, counts| puts "#{counts.sum(&:last)} x #{text}" }
