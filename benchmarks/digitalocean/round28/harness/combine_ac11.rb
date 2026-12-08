#!/usr/bin/ruby
# AC11: combines the pairs of one or more sessions run with the same cells file (each pair's
# summary-pair<k>.json from remote/run_ac11_cells.rb) into the comparison the AC11 done-test reads:
# players held per pair for each transport cell, and per cell the lowest pair, median and best, with
# the held minutes' relay CPU per message handled, memory per player, GC pause p99, and bytes per
# player per second. Writes combined.json and combined_table.md into OUT.
#   /usr/bin/ruby combine_ac11.rb OUT SESSION_DIR...
require "json"

def median(list_of_values)
  sorted = list_of_values.compact.sort
  return nil if sorted.empty?
  middle = sorted.size / 2
  sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
end

def rounded(value, digits = 1)
  value.is_a?(Float) ? value.round(digits) : value
end

def shown(value, digits = 1)
  value.nil? ? "n/a" : rounded(value, digits).to_s
end

# Wire bytes per player per second over a passed hold: the target interface's bytes both ways over
# the hold's seconds, per player held.
def wire_per_player(hold)
  wire = hold["wire"]
  players = (hold["steps"] || []).map { |step| step["players"] }.max.to_i
  return nil unless wire && players.positive? && wire["phase_seconds"].to_f.positive?
  (wire["target_rx_bytes"] + wire["target_tx_bytes"]) / wire["phase_seconds"].to_f / players
end

def list_of_phases(result)
  [*Array(result["equal_load"]), result["ramp"], *Array(result["holds"])].compact
end

# Whether every measured phase of a cell proved its transport (ALPN and the generator's report).
def transport_verified?(result)
  phases = list_of_phases(result)
  !phases.empty? && phases.all? { |phase| phase.dig("transport", "verified") }
end

def combine_ac11(out_dir, list_of_session_dirs)
  list_of_pairs = list_of_session_dirs.flat_map do |session_dir|
    Dir[File.join(session_dir, "pair*", "summary-pair*.json")].sort.map do |path|
      pair = JSON.parse(File.read(path))
      pair.merge("label" => "#{File.basename(session_dir)}/pair#{pair["pair"]}")
    end
  end
  abort "no pair summaries found" if list_of_pairs.empty?
  list_of_labels = list_of_pairs.flat_map { |pair| pair.fetch("transports", {}).keys }.uniq.sort

  by_cell = list_of_labels.to_h do |cell|
    results = list_of_pairs.map { |pair| [pair, pair.dig("transports", cell)] }.select { |_, result| result }
    # A pair that held nothing because load-generator steal left its counts undecided is no measurement.
    measured = results.reject { |_, result| result["transport_unavailable"] || (result["ceiling_players"].nil? && !Array(result["undecided_games"]).empty?) }
    # A measured pair with no held count (every hold failed, or it errored) counts as 0, as in AC5.
    ceilings = measured.map { |_, result| result["ceiling_players"] || 0 }
    held_steps = measured.flat_map { |_, result| Array(result["holds"]).select { |hold| hold["passed"] }.flat_map { |hold| hold["steps"] } }
    held_wire = measured.flat_map { |_, result| Array(result["holds"]).select { |hold| hold["passed"] }.map { |hold| wire_per_player(hold) } }.compact
    held = ->(key) { rounded(median(held_steps.map { |step| step[key] }), 2) }
    first, second = [1, 2].map { |position| measured.select { |_, result| result["position"] == position }.map { |_, result| result["ceiling_players"] || 0 } }
    figures = {
      "transport" => results.map { |_, result| result["transport"] }.uniq.join(","),
      "pairs_measured" => measured.size,
      "pairs_unavailable" => results.select { |_, result| result["transport_unavailable"] }.to_h { |pair, result| [pair["label"], result["transport_unavailable"]] },
      "held_players_by_pair" => results.to_h { |pair, result| [pair["label"], measured.any? { |measured_pair, _| measured_pair.equal?(pair) } ? (result["ceiling_players"] || 0) : nil] },
      "undecided_players_by_pair" => results.to_h { |pair, result| [pair["label"], Array(result["undecided_games"]).map { |games| games * 4 }] },
      "held_players_lowest" => ceilings.min, "held_players_median" => median(ceilings), "held_players_best" => ceilings.max,
      "held_players_median_when_first" => median(first), "held_players_median_when_second" => median(second),
      "transport_verified_by_pair" => measured.to_h { |pair, result| [pair["label"], transport_verified?(result)] },
      "held_measured_minutes" => (held_steps.sum { |step| step["measured_seconds"].to_f } / 60.0).round(2),
      "held_p99_ms_max" => held_steps.map { |step| step["delivery_p99_ms"] }.compact.max,
      "held_messages_lost" => held_steps.sum { |step| step["messages_lost"].to_i },
      "held_messages_undelivered" => held_steps.sum { |step| step["messages_undelivered"].to_i },
      "held_relay_cpu_us_per_message_handled_median" => held.("relay_cpu_us_per_message_handled"),
      "held_relay_cpu_share_median" => held.("relay_cpu_share_of_one_vcpu"),
      "held_process_kb_per_player_median" => held.("process_kb_per_player"),
      "held_machine_kb_per_player_median" => held.("machine_kb_per_player"),
      "held_relay_rss_kb_median" => held.("relay_rss_kb_median"),
      "held_mem_available_kb_min" => held_steps.map { |step| step["mem_available_kb_min"] }.compact.min,
      "held_gc_collections_per_minute_median" => rounded(median(held_steps.map { |step| step["gc_collections_per_s"] && step["gc_collections_per_s"] * 60 }), 1),
      "held_gc_pause_p50_ms_median" => held.("gc_pause_p50_ms"),
      "held_gc_pause_p99_ms_median" => held.("gc_pause_p99_ms"),
      "held_gc_pause_p99_ms_max" => held_steps.map { |step| step["gc_pause_p99_ms"] }.compact.max,
      "held_gc_pause_max_ms" => held_steps.map { |step| step["gc_pause_max_ms"] }.compact.max,
      "held_gc_stopped_share_median" => rounded(median(held_steps.map { |step| step["gc_stopped_share"] }), 4),
      "held_wire_bytes_per_player_per_s_median" => rounded(median(held_wire), 0),
      "held_payload_bytes_per_player_per_s_median" => held.("payload_bytes_per_player_per_s"),
      "held_loadgen_busy_share_max" => held_steps.map { |step| step["loadgen_busy_share"] }.compact.max,
      "ramp_limited_by_generator" => measured.any? { |_, result| result["ramp_limited_by_generator"] },
      "errors" => measured.map { |pair, result| result["error"] && "#{pair["label"]}: #{result["error"]}" }.compact,
    }
    [cell, figures]
  end

  sessions = list_of_session_dirs.map do |dir|
    path = File.join(dir, "session", "session.json")
    record = File.exist?(path) ? JSON.parse(File.read(path)) : {}
    {"session" => File.basename(dir), "estimated_cost_usd" => record["estimated_cost_usd"], "wall_hours" => record["wall_hours"],
     "droplet_hours" => record["droplet_hours"], "droplet_sizes" => record["droplets"]&.transform_values { |droplet| droplet["size"] },
     "cleanup_listing" => File.exist?(File.join(dir, "cleanup", "doctl-after.txt")) ? "#{File.basename(dir)}/cleanup/doctl-after.txt" : nil}
  end
  result = {"sessions" => sessions, "pairs" => list_of_pairs.size, "cells" => by_cell,
            "pair_order" => list_of_pairs.to_h { |pair| [pair["label"], pair["transport_order"]] },
            "total_estimated_cost_usd" => sessions.sum { |session| session["estimated_cost_usd"].to_f }.round(4)}
  File.write(File.join(out_dir, "combined.json"), JSON.pretty_generate(result) + "\n")

  table = +"### Players held for 10 minutes, per pair\n\n"
  table << "| Pair | Order | " + list_of_labels.map { |cell| "#{cell} held" }.join(" | ") + " | " + list_of_labels.map { |cell| "#{cell} transport proven" }.join(" | ") + " |\n"
  table << "|---|---|" + ("---:|" * list_of_labels.size) + ("---|" * list_of_labels.size) + "\n"
  list_of_pairs.each do |pair|
    held_cells = list_of_labels.map do |cell|
      cell_result = pair.dig("transports", cell)
      next "" unless cell_result
      cell_result["transport_unavailable"] ? "unavailable" : (cell_result["ceiling_players"] || "none").to_s
    end
    proven_cells = list_of_labels.map do |cell|
      cell_result = pair.dig("transports", cell)
      next "" if cell_result.nil? || cell_result["transport_unavailable"]
      transport_verified?(cell_result) ? "yes" : "**no**"
    end
    table << "| #{pair["label"]} | #{Array(pair["transport_order"]).join(" then ")} | #{held_cells.join(" | ")} | #{proven_cells.join(" | ")} |\n"
  end
  table << "\n### Per transport (held minutes of passed holds)\n\n"
  rows = [
    ["Pairs measured", "pairs_measured", 0], ["Players held, lowest pair", "held_players_lowest", 0], ["Players held, median", "held_players_median", 0],
    ["Players held, best pair", "held_players_best", 0], ["Median when run first", "held_players_median_when_first", 0],
    ["Median when run second", "held_players_median_when_second", 0], ["Relay CPU µs per message handled", "held_relay_cpu_us_per_message_handled_median", 2],
    ["Relay KiB per player (RSS growth)", "held_process_kb_per_player_median", 1], ["Machine KiB per player (MemAvailable drop)", "held_machine_kb_per_player_median", 1],
    ["GC collections per minute", "held_gc_collections_per_minute_median", 1], ["GC pause p99 ms (median minute)", "held_gc_pause_p99_ms_median", 2],
    ["GC pause p99 ms (worst minute)", "held_gc_pause_p99_ms_max", 2], ["GC pause max ms", "held_gc_pause_max_ms", 2],
    ["Wire bytes per player per second", "held_wire_bytes_per_player_per_s_median", 0], ["Payload bytes per player per second", "held_payload_bytes_per_player_per_s_median", 0],
    ["Delivery p99 ms (worst held minute)", "held_p99_ms_max", 1], ["Held minutes", "held_measured_minutes", 1],
    ["Load generator busy (max)", "held_loadgen_busy_share_max", 3],
  ]
  table << "| Figure | " + list_of_labels.join(" | ") + " |\n|---|" + ("---:|" * list_of_labels.size) + "\n"
  rows.each { |name, key, digits| table << "| #{name} | #{list_of_labels.map { |cell| shown(by_cell[cell][key], digits) }.join(" | ")} |\n" }
  table << "\nA measured pair whose holds all failed counts as 0 players; an unavailable transport is not counted. " \
           "Transport proven: every phase's ALPN probe and every generator process's report agree with the cell's transport.\n"
  table << "\nCost: " + sessions.map { |session| "#{session["session"]} $#{session["estimated_cost_usd"] || "n/a"}" }.join(", ") + "; total $#{result["total_estimated_cost_usd"]}.\n"
  File.write(File.join(out_dir, "combined_table.md"), table)
  [result, table]
end

if __FILE__ == $PROGRAM_NAME
  out_dir = File.expand_path(ARGV.fetch(0) { abort "usage: combine_ac11.rb OUT SESSION_DIR..." })
  list_of_session_dirs = ARGV.drop(1).map { |path| File.expand_path(path) }
  abort "usage: combine_ac11.rb OUT SESSION_DIR..." if list_of_session_dirs.empty?
  result, table = combine_ac11(out_dir, list_of_session_dirs)
  puts JSON.pretty_generate(result)
  puts
  puts table
end
