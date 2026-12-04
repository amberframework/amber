#!/usr/bin/ruby
# AC5: combines the pairs of several sessions run with the same cells file (each session's
# summary-pair<k>.json) into one ceiling distribution, one ramp curve table (players against
# p99 delivery, every pair a column) and the held medians across every passed hold. Writes
# combined.json and combined_table.md into OUT.
#   /usr/bin/ruby combine_ac5.rb OUT SESSION_DIR...
require "json"

out_dir = File.expand_path(ARGV.fetch(0))
list_of_session_dirs = ARGV.drop(1).map { |path| File.expand_path(path) }
abort "usage: combine_ac5.rb OUT SESSION_DIR..." if list_of_session_dirs.empty?

def median(list_of_values)
  sorted = list_of_values.compact.sort
  return nil if sorted.empty?
  middle = sorted.size / 2
  sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
end

def rounded(value, digits = 1)
  value.is_a?(Float) ? value.round(digits) : value
end

list_of_pairs = list_of_session_dirs.flat_map do |session_dir|
  Dir[File.join(session_dir, "pair*", "summary-pair*.json")].sort.map do |path|
    pair = JSON.parse(File.read(path))
    pair.merge("label" => "#{File.basename(session_dir)}/pair#{pair["pair"]}", "pair_dir" => File.dirname(path))
  end
end
abort "no pair summaries found" if list_of_pairs.empty?

list_of_ceilings = list_of_pairs.map { |pair| pair["ceiling_players"] || 0 }
held_steps = list_of_pairs.flat_map { |pair| (pair["holds"] || []).select { |hold| hold["passed"] }.flat_map { |hold| hold["steps"] } }
ramp_steps = list_of_pairs.flat_map { |pair| pair.dig("ramp", "steps") || [] }
held = ->(key) { rounded(median(held_steps.map { |step| step[key] }), 2) }
ramp = ->(key) { rounded(median(ramp_steps.map { |step| step[key] }), 2) }
result = {
  "sessions" => list_of_session_dirs.map { |dir| File.basename(dir) },
  "pairs" => list_of_pairs.size,
  "ceilings_players_by_pair" => list_of_pairs.to_h { |pair| [pair["label"], pair["ceiling_players"]] },
  "ceiling_players_median" => median(list_of_ceilings),
  "ceiling_players_min" => list_of_ceilings.min,
  "ceiling_players_max" => list_of_ceilings.max,
  "held_measured_minutes" => (held_steps.sum { |step| step["measured_seconds"].to_f } / 60.0).round(2),
  "held_p99_ms_max" => held_steps.map { |step| step["delivery_p99_ms"] }.compact.max,
  "held_messages_lost" => held_steps.sum { |step| step["messages_lost"].to_i },
  "held_messages_undelivered" => held_steps.sum { |step| step["messages_undelivered"].to_i },
  "held_phones_gone" => held_steps.sum { |step| step["phones_gone"].to_i },
  "held_relay_cpu_us_per_message_handled_median" => held.("relay_cpu_us_per_message_handled"),
  "held_relay_cpu_us_per_relayed_message_median" => held.("relay_cpu_us_per_relayed_message"),
  "held_machine_cpu_us_per_message_handled_median" => held.("machine_cpu_us_per_message_handled"),
  "ramp_relay_cpu_us_per_message_handled_median" => ramp.("relay_cpu_us_per_message_handled"),
  "held_process_kb_per_room_median" => held.("process_kb_per_room"),
  "held_process_kb_per_player_median" => held.("process_kb_per_player"),
  "held_machine_kb_per_player_median" => held.("machine_kb_per_player"),
  "ramp_kernel_slab_kb_per_player_median" => ramp.("kernel_slab_kb_per_player"),
  "relay_rss_kb_at_rest_median" => rounded(median(ramp_steps.map { |step| step["relay_rss_kb_at_rest"] }), 0),
  "held_mem_available_kb_min" => held_steps.map { |step| step["mem_available_kb_min"] }.compact.min,
  "held_payload_bytes_per_player_per_s_median" => held.("payload_bytes_per_player_per_s"),
  "held_loadgen_busy_share_max" => held_steps.map { |step| step["loadgen_busy_share"] }.compact.max,
  "ramp_limited_by_generator" => list_of_pairs.any? { |pair| pair["ramp_limited_by_generator"] },
}
File.write(File.join(out_dir, "combined.json"), JSON.pretty_generate(result) + "\n")

# The ramp step on which one generator process strained before the others finished it is not in
# the merged report (it keeps only steps every process finished). Its p99 comes from the processes
# that did report it: the highest of them, a lower bound on the merged figure.
def strained_step(pair, list_of_ramp_games)
  merged_count = (pair.dig("ramp", "steps") || []).size
  list_of_p99 = Dir[File.join(pair["pair_dir"], "ramp", "relay_load.g*.jsonl")].map do |path|
    list_of_steps = File.readlines(path).map { |line| JSON.parse(line) rescue nil }.compact.select { |line| line.key?("games") }
    list_of_steps[merged_count]&.dig("delivery_p99_ms")
  end.compact
  games = list_of_ramp_games[merged_count]
  return nil if list_of_p99.empty? || games.nil?
  {"players" => games * 4, "delivery_p99_ms" => list_of_p99.max, "processes" => list_of_p99.size}
end

list_of_strained = list_of_pairs.map { |pair| strained_step(pair, pair.dig("ramp", "list_of_steps") || []) }
list_of_counts = (ramp_steps.map { |step| step["players"] } + list_of_strained.compact.map { |step| step["players"] }).uniq.sort
table = +"| Players | " + list_of_pairs.map { |pair| pair["label"].sub(/\Aac5-/, "") }.join(" | ") + " |\n"
table << "|---:|" + ("---:|" * list_of_pairs.size) + "\n"
list_of_counts.each do |players|
  cells = list_of_pairs.each_with_index.map do |pair, index|
    step = (pair.dig("ramp", "steps") || []).find { |candidate| candidate["players"] == players }
    strained = list_of_strained[index]
    next "**#{format("%.1f", strained["delivery_p99_ms"])}**†" if step.nil? && strained && strained["players"] == players
    next "" unless step
    text = format("%.1f", step["delivery_p99_ms"])
    step["passed"] ? text : "**#{text}**"
  end
  table << "| #{players} | #{cells.join(" | ")} |\n"
end
table << "| **Held 10 min** | " + list_of_pairs.map { |pair| pair["ceiling_players"] || "none" }.join(" | ") + " |\n"
table << "\nBold: the step failed the pass rule. †: one generator process strained before the others finished the step; the figure is the highest p99 of the processes that reported it.\n"
File.write(File.join(out_dir, "combined_table.md"), table)
puts JSON.pretty_generate(result)
puts
puts table
