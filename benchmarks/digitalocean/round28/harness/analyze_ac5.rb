#!/usr/bin/ruby
# AC5: reads one session's pair summaries (run_game_cells.rb's summary-pair<k>.json and each
# phase's steps.json) and writes summary.json and summary_table.md beside them: the ramp curve
# per pair (players against p99 delivery, with losses, CPU and memory), every hold minute, and
# the ceiling (median and range across pairs, and the lowest pair).
#   /usr/bin/ruby analyze_ac5.rb ../AC5/<session id>
require "json"

session_dir = File.expand_path(ARGV.fetch(0))
list_of_pair_dirs = Dir[File.join(session_dir, "pair*")].select { |path| File.directory?(path) && File.basename(path).match?(/\Apair\d+\z/) }.sort
abort "no pair folders in #{session_dir}" if list_of_pair_dirs.empty?

def median(list_of_values)
  sorted = list_of_values.compact.sort
  return nil if sorted.empty?
  middle = sorted.size / 2
  sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
end

def number(value, digits = 0)
  return "n/a" if value.nil?
  rounded = digits.zero? ? value.round : value.round(digits)
  whole, fraction = rounded.to_s.split(".")
  whole = whole.reverse.scan(/\d{1,3}/).join(",").reverse.then { |text| rounded.negative? ? "-#{text}" : text }
  fraction ? "#{whole}.#{fraction}" : whole
end

def percent(share)
  share.nil? ? "n/a" : "#{(share * 100).round(1)}%"
end

STEP_HEADER = "| Players | Rooms | p50 ms | p99 ms | max ms | Lost | Undelivered | Relay CPU (of 1 vCPU) | Machine busy | softirq | steal | Relay CPU µs per message handled | Relay CPU µs per relayed message | Msgs/s in + out | Relay RSS MiB | Relay KiB/room | Relay KiB/player | Kernel slab KiB/player | Machine KiB/player | Payload B/player/s | MemAvailable min MiB | Load gen busy | Result |\n" \
              "|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|\n"

def step_row(step)
  result = step["passed"] ? "pass" : "**fail**: #{step["fail_reasons"].join("; ")}"
  "| #{number(step["players"])} | #{number(step["games_running"])} | #{number(step["delivery_p50_ms"], 1)} | #{number(step["delivery_p99_ms"], 1)} | " \
  "#{number(step["delivery_max_ms"], 1)} | #{number(step["messages_lost"])} | #{number(step["messages_undelivered"])} | #{percent(step["relay_cpu_share_of_one_vcpu"])} | " \
  "#{percent(step["target_busy_share"])} | #{percent(step["target_softirq_share"])} | #{percent(step["target_steal_share"])} | " \
  "#{number(step["relay_cpu_us_per_message_handled"], 1)} | #{number(step["relay_cpu_us_per_relayed_message"], 1)} | " \
  "#{number(step["relay_messages_in_per_s"].to_f + step["relay_messages_out_per_s"].to_f)} | " \
  "#{number(step["relay_rss_kb_median"] && step["relay_rss_kb_median"] / 1024.0, 1)} | #{number(step["process_kb_per_room"], 1)} | " \
  "#{number(step["process_kb_per_player"], 1)} | #{number(step["kernel_slab_kb_per_player"], 1)} | #{number(step["machine_kb_per_player"], 1)} | " \
  "#{number(step["payload_bytes_per_player_per_s"])} | " \
  "#{number(step["mem_available_kb_min"] && step["mem_available_kb_min"] / 1024.0, 1)} | #{percent(step["loadgen_busy_share"])} | #{result} |\n"
end

# The ramp step at GAMES rooms, or nil.
def ramp_step_at(pair, games)
  return nil unless games
  (pair.dig("ramp", "steps") || []).find { |step| step["games"] == games }
end

def wire_per_player(phase)
  wire = phase["wire"]
  steps = phase["steps"]
  return nil unless wire && steps && !steps.empty?
  players = steps.map { |step| step["players"] }.max
  return nil if players.to_i.zero?
  seconds = wire["phase_seconds"].to_f
  {"rx" => wire["target_rx_bytes"] / seconds / players, "tx" => wire["target_tx_bytes"] / seconds / players}
end

pairs = list_of_pair_dirs.map do |pair_dir|
  summary_file = Dir[File.join(pair_dir, "summary-pair*.json")].first
  abort "no summary in #{pair_dir}" unless summary_file
  JSON.parse(File.read(summary_file))
end

markdown = +""
pairs.each do |pair|
  ramp = pair["ramp"] || {}
  markdown << "### Pair #{pair["pair"]}: ramp\n\n"
  stop_reason = ramp.dig("generator_verdict", "reason") || (ramp["memory_floor"] && "memory floor") || (ramp["relay_alive_at_end"] == false && "relay process lost")
  markdown << "Stopped: #{stop_reason || "steps ran out"}.#{pair["ramp_limited_by_generator"] ? " **The load generator, not the relay, limited this ramp.**" : ""}\n\n" << STEP_HEADER
  (ramp["steps"] || []).each { |step| markdown << step_row(step) }
  markdown << "\n"
  (pair["holds"] || []).each do |hold|
    markdown << "### Pair #{pair["pair"]}: hold `#{hold["phase"]}` (#{hold["passed"] ? "held" : "failed"})\n\n"
    markdown << "Kernel slab per player is not measurable in a hold (slab pages kept from the ramp absorb its sockets); use the ramp's figure at the same count.\n\n" << STEP_HEADER
    hold["steps"].each { |step| markdown << step_row(step) }
    wire = wire_per_player(hold)
    markdown << "\nWire, target interface over the whole hold: #{number(wire["rx"])} B/player/s in, #{number(wire["tx"])} B/player/s out.\n" if wire
    markdown << "\n"
  end
end

# A pair with no held count (every hold failed, or it errored) counts as 0, so it pulls the median
# and the lowest pair down instead of dropping out.
list_of_ceilings = pairs.map { |pair| pair["ceiling_players"] || 0 }
held_steps = pairs.flat_map { |pair| (pair["holds"] || []).select { |hold| hold["passed"] }.flat_map { |hold| hold["steps"] } }
held_wire = pairs.flat_map { |pair| (pair["holds"] || []).select { |hold| hold["passed"] }.map { |hold| wire_per_player(hold) } }.compact
result = {
  "session" => File.basename(session_dir),
  "ceilings_players_by_pair" => pairs.to_h { |pair| ["pair#{pair["pair"]}", pair["ceiling_players"]] },
  "ceiling_players_median" => median(list_of_ceilings),
  "ceiling_players_min" => list_of_ceilings.compact.min,
  "ceiling_players_max" => list_of_ceilings.compact.max,
  "held_measured_minutes" => (held_steps.sum { |step| step["measured_seconds"].to_f } / 60.0).round(2),
  "held_p99_ms_max" => held_steps.map { |step| step["delivery_p99_ms"] }.compact.max,
  "held_messages_lost" => held_steps.sum { |step| step["messages_lost"].to_i },
  "held_relay_cpu_us_per_message_handled_median" => median(held_steps.map { |step| step["relay_cpu_us_per_message_handled"] }),
  "held_relay_cpu_us_per_relayed_message_median" => median(held_steps.map { |step| step["relay_cpu_us_per_relayed_message"] }),
  "held_machine_cpu_us_per_message_handled_median" => median(held_steps.map { |step| step["machine_cpu_us_per_message_handled"] }),
  "held_relay_cpu_share_median" => median(held_steps.map { |step| step["relay_cpu_share_of_one_vcpu"] }),
  "held_machine_busy_share_median" => median(held_steps.map { |step| step["target_busy_share"] }),
  "held_messages_undelivered" => held_steps.sum { |step| step["messages_undelivered"].to_i },
  "held_process_kb_per_room_median" => median(held_steps.map { |step| step["process_kb_per_room"] }),
  "held_process_kb_per_player_median" => median(held_steps.map { |step| step["process_kb_per_player"] }),
  # Kernel memory per player comes from the ramp only: the ramp starts on a fresh machine, while a
  # hold follows it on the same machine, whose slab pages (SUnreclaim) stay allocated after the
  # ramp's sockets close and take the hold's new sockets without growing (review 2, MAJOR).
  "held_kernel_slab_kb_per_player_median" => nil,
  "ramp_kernel_slab_kb_per_player_at_ceiling_by_pair" => pairs.to_h { |pair| ["pair#{pair["pair"]}", ramp_step_at(pair, pair["ceiling_games"])&.dig("kernel_slab_kb_per_player")] },
  "ramp_kernel_slab_kb_per_player_at_ceiling_median" => median(pairs.map { |pair| ramp_step_at(pair, pair["ceiling_games"])&.dig("kernel_slab_kb_per_player") }),
  "ramp_machine_kb_per_player_at_ceiling_median" => median(pairs.map { |pair| ramp_step_at(pair, pair["ceiling_games"])&.dig("machine_kb_per_player") }),
  "ceiling_is_lower_bound" => pairs.any? { |pair| pair["ramp_limited_by_generator"] },
  "held_machine_kb_per_player_median" => median(held_steps.map { |step| step["machine_kb_per_player"] }),
  "held_mem_available_kb_min" => held_steps.map { |step| step["mem_available_kb_min"] }.compact.min,
  "ramp_limited_by_generator" => pairs.map { |pair| pair["ramp_limited_by_generator"] },
  "held_payload_bytes_per_player_per_s_median" => median(held_steps.map { |step| step["payload_bytes_per_player_per_s"] }),
  "held_wire_rx_bytes_per_player_per_s_median" => median(held_wire.map { |wire| wire["rx"] }),
  "held_wire_tx_bytes_per_player_per_s_median" => median(held_wire.map { |wire| wire["tx"] }),
  "held_loadgen_busy_share_max" => held_steps.map { |step| step["loadgen_busy_share"] }.compact.max,
  "errors" => pairs.map { |pair| pair["error"] }.compact,
}
header = +"## Session #{result["session"]}\n\n"
header << "**The load generator limited at least one ramp, so the ceiling is a lower bound.**\n\n" if result["ceiling_is_lower_bound"]
header << "Ceiling (players held through every minute of the hold, p99 at or under the limit and no message lost): " \
          "#{list_of_ceilings.map { |ceiling| ceiling.zero? ? "none" : number(ceiling) }.join(", ")} by pair; median #{number(result["ceiling_players_median"])}, lowest #{number(result["ceiling_players_min"])}.\n\n"
rounded = result.map { |key, value| [key, value.is_a?(Float) ? value.round(3) : value] }.to_h
File.write(File.join(session_dir, "summary.json"), JSON.pretty_generate(rounded) + "\n")
File.write(File.join(session_dir, "summary_table.md"), header + markdown)
puts header
puts JSON.pretty_generate(rounded)
