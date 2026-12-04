#!/usr/bin/ruby
# Writes AC3/RESULTS.md from AC3/RESULTS.template.md, filling each placeholder from the sessions'
# summary_table.md and summary.json (written by analyze.rb) and from AC3/profile_buckets.json
# (written by profile_buckets.rb), so every generated table comes from those files. Run from the
# harness folder after analyze.rb has run on every AC3 session:
#   /usr/bin/ruby profile_buckets.rb ../AC3/ac3-202612041401 ../AC3/ac3-202612041506 --detail \
#     --json ../AC3/profile_buckets.json > ../AC3/profile_buckets.md
#   /usr/bin/ruby fill_ac3_results.rb
# Placeholders: {{COMPARISON}}, {{IDLE}}, {{BUCKETS}}, {{TABLE:<session id>}}.
# Edit the prose in RESULTS.template.md, then rerun this; RESULTS.md is generated.
require "json"

AC3 = File.expand_path("../AC3", __dir__)

def summary_cells(session)
  @summary_cells ||= {}
  @summary_cells[session] ||= JSON.parse(File.read(File.join(AC3, session, "summary.json")))["cells"]
end

def table_text(session)
  File.read(File.join(AC3, session, "summary_table.md")).strip
end

def median_of(cell, key)
  value = cell[key]
  value.is_a?(Hash) ? value["median"] : value
end

def with_commas(number)
  number.round.to_s.reverse.scan(/\d{1,3}/).join(",").reverse
end

# D-old first in each group: every later row shows its multiple of that row.
COMPARISON_ROWS = [
  ["P1, C16", [["D-old T1 X25519", "ac3-202612041506", "T1-Dold-P1-C16-R1002-KXx25519"],
               ["D-new T1 X25519", "ac3-202612041506", "T1-Dnew-P1-C16-R1002-KXx25519"],
               ["D-new T1 X25519MLKEM768", "ac3-202612041506", "T1-Dnew-P1-C16-R1002-KXmlkem"],
               ["D-new T2 S10 X25519", "ac3-202612041401", "T2-Dnew-P1-C16-S10-R1002-KXx25519"],
               ["D-new T2 S10 X25519MLKEM768", "ac3-202612041401", "T2-Dnew-P1-C16-S10-R1002-KXmlkem"]]],
  ["P1, C256", [["D-old T1 X25519", "ac3-202612041506", "T1-Dold-P1-C256-R1002-KXx25519"],
                ["D-new T1 X25519", "ac3-202612041506", "T1-Dnew-P1-C256-R1002-KXx25519"],
                ["D-new T1 X25519MLKEM768", "ac3-202612041506", "T1-Dnew-P1-C256-R1002-KXmlkem"],
                ["D-new T2 S10 X25519", "ac3-202612041401", "T2-Dnew-P1-C256-S10-R1002-KXx25519"],
                ["D-new T2 S10 X25519MLKEM768", "ac3-202612041401", "T2-Dnew-P1-C256-S10-R1002-KXmlkem"]]],
  ["P0, C16", [["D-old T1 X25519", "ac3-202612041506", "T1-Dold-P0-C16-R1002-KXx25519"],
               ["D-new T1 X25519", "ac3-202612041506", "T1-Dnew-P0-C16-R1002-KXx25519"],
               ["D-new T1 X25519MLKEM768", "ac3-202612041506", "T1-Dnew-P0-C16-R1002-KXmlkem"],
               ["D-new T2 S100 X25519", "ac3-202612041605", "T2-Dnew-P0-C16-S100-R1002-KXx25519"],
               ["D-new T2 S100 X25519MLKEM768", "ac3-202612041605", "T2-Dnew-P0-C16-S100-R1002-KXmlkem"]]],
  ["P0, C256", [["D-old T1 X25519", "ac3-202612041506", "T1-Dold-P0-C256-R1002-KXx25519"],
                ["D-new T1 X25519", "ac3-202612041506", "T1-Dnew-P0-C256-R1002-KXx25519"],
                ["D-new T1 X25519MLKEM768", "ac3-202612041506", "T1-Dnew-P0-C256-R1002-KXmlkem"],
                ["D-new T2 S100 X25519", "ac3-202612041605", "T2-Dnew-P0-C256-S100-R1002-KXx25519"],
                ["D-new T2 S100 X25519MLKEM768", "ac3-202612041605", "T2-Dnew-P0-C256-S100-R1002-KXmlkem"]]],
].freeze

def comparison_table
  lines = ["| Payload, connections | Chain, transport, group | req/s (x D-old) | CPU µs/req (x D-old) | Full-handshake CPU µs (x D-old) | Peak RssAnon MiB (x D-old) | Steady RssAnon MiB (x D-old) |",
           "|---|---|---:|---:|---:|---:|---:|"]
  COMPARISON_ROWS.each do |group_label, rows|
    baseline = nil
    rows.each do |label, session, cell_name|
      cell = summary_cells(session).fetch(cell_name)
      values = [median_of(cell, "requests_per_second"), median_of(cell, "cpu_us_per_request"),
                median_of(cell, "full_handshake_cpu_us_per_connection"),
                median_of(cell, "peak_anonymous_kb") && median_of(cell, "peak_anonymous_kb") / 1024.0,
                median_of(cell, "steady_anonymous_kb") && median_of(cell, "steady_anonymous_kb") / 1024.0]
      baseline ||= values
      multiple = lambda do |index|
        values[index] && baseline[index] ? " (#{format("%.2f", values[index] / baseline[index])})" : ""
      end
      handshake = values[2] ? "#{with_commas(values[2])}#{multiple.call(2)}" : "n/a (measured at P0)"
      lines << "| #{group_label} | #{label} | #{with_commas(values[0])}#{multiple.call(0)} | #{format("%.1f", values[1])}#{multiple.call(1)} | #{handshake} | #{format("%.1f", values[3])}#{multiple.call(3)} | #{format("%.1f", values[4])}#{multiple.call(4)} |"
    end
  end
  lines.join("\n")
end

def idle_table
  lines = File.readlines(File.join(AC3, "ac3-202612041753", "summary_table.md"), chomp: true)
  start = lines.index { |line| line.start_with?("| Idle cell") }
  lines[start..-1].take_while { |line| line.start_with?("|") }.join("\n")
end

# Columns of the bucket table: the cell, its label, and the session whose measured CPU per request
# converts the share into microseconds.
BUCKET_COLUMNS = [
  ["T2-Dnew-P1-C256-S10-R1002-KXmlkem", "T2 S10 X25519MLKEM768", "ac3-202612041401"],
  ["T2-Dnew-P1-C256-S10-R1002-KXx25519", "T2 S10 X25519", "ac3-202612041401"],
  ["T2-Dnew-P1-C256-S1-R1002-KXmlkem", "T2 S1 X25519MLKEM768", "ac3-202612041401"],
  ["T1-Dnew-P1-C256-R1002-KXmlkem", "T1 D-new X25519MLKEM768", "ac3-202612041506"],
  ["T1-Dnew-P1-C256-R1002-KXx25519", "T1 D-new X25519", "ac3-202612041506"],
  ["T1-Dold-P1-C256-R1002-KXx25519", "T1 D-old X25519", "ac3-202612041506"],
].freeze

def bucket_table
  buckets = JSON.parse(File.read(File.join(AC3, "profile_buckets.json")))["cells"]
  header = "| Bucket | " + BUCKET_COLUMNS.map { |_, label, _| "#{label}: % (µs)" }.join(" | ") + " |"
  lines = [header, "|---|" + ("---:|" * BUCKET_COLUMNS.size)]
  cpu = BUCKET_COLUMNS.map { |cell, _, session| median_of(summary_cells(session).fetch(cell), "cpu_us_per_request") }
  names = buckets.fetch(BUCKET_COLUMNS.first.first)["buckets"].keys
  names.sort_by { |name| -buckets.fetch(BUCKET_COLUMNS.first.first)["buckets"][name]["median"] }.each do |name|
    shares = BUCKET_COLUMNS.each_with_index.map do |(cell, _, _), index|
      share = buckets.fetch(cell)["buckets"].fetch(name)["median"]
      "#{format("%.1f", share)}% (#{format("%.1f", share * cpu[index] / 100.0)})"
    end
    lines << "| #{name} | #{shares.join(" | ")} |"
  end
  lines << "| CPU µs per request (measured cell median) | " + cpu.map { |value| format("%.1f", value) }.join(" | ") + " |"
  lines << "| Droplets profiled | " + BUCKET_COLUMNS.map { |cell, _, _| buckets.fetch(cell)["pairs"].size.to_s }.join(" | ") + " |"
  lines.join("\n")
end

template = File.read(File.join(AC3, "RESULTS.template.md"))
output = template.gsub("{{COMPARISON}}") { comparison_table }
                 .gsub("{{IDLE}}") { idle_table }
                 .gsub("{{BUCKETS}}") { bucket_table }
                 .gsub(/\{\{TABLE:(ac3-\d+)\}\}/) { table_text(Regexp.last_match(1)) }
abort "unfilled placeholder: #{output[/\{\{[^}]+\}\}/]}" if output =~ /\{\{[^}]+\}\}/
File.write(File.join(AC3, "RESULTS.md"), output)
puts "wrote #{File.join(AC3, "RESULTS.md")}"
