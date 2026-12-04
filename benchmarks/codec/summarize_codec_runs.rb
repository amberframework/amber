#!/usr/bin/ruby
# Summarizes AC4 codec runs into one table per message size and place.
#
#   /usr/bin/ruby benchmarks/codec/summarize_codec_runs.rb OUT_DIR RUN_DIR...
#
# RUN_DIR holds *.jsonl files written by cbor_json_codec_bench.cr (or the browser worker):
# a droplet session's codec/pair<k>/ folders, or run_codec_on_mac.rb's --out folder. A droplet
# pass with a `<name>-proc_stat.txt` beside it is excluded when CPU steal, averaged over the whole pass, was
# above 10%, and the exclusion is listed. Writes OUT_DIR/codec_summary.json and codec_tables.md.
#
# Per place, message and operation: the median of the per-pass medians, the range of every
# sample from every kept pass, the pass count, and the median allocated bytes per operation.
require "json"
require "fileutils"

STEAL_LIMIT = 0.10
LIST_OF_OPERATIONS = %w[json_decode_tree json_decode_typed cbor_decode_tree cbor_decode_typed json_encode_tree json_encode_typed cbor_encode_tree cbor_encode_typed].freeze
LIST_OF_MESSAGES = %w[game_update_200b record_2kb list_50kb].freeze
LIST_OF_PLACES = %w[droplet-dnew droplet-dold macos-arm64-native chrome-wasm32 chrome-javascript].freeze
PLACE_LABEL = {
  "droplet-dnew" => "$4 droplet, Linux x86_64, crystal-alpha (D-new)",
  "droplet-dold" => "$4 droplet, Linux x86_64, stock Crystal (D-old)",
  "macos-arm64-native" => "Mac mini M4, macOS arm64, crystal-alpha",
  "chrome-wasm32" => "Chrome for Testing 158, game kit wasm32 build",
  "chrome-javascript" => "Chrome for Testing 158, the browser's own JSON",
}.freeze
OPERATION_LABEL = {
  "json_decode_tree" => "JSON decode (tree)", "json_decode_typed" => "JSON decode (typed)", "cbor_decode_tree" => "CBOR decode (tree)", "cbor_decode_typed" => "CBOR decode (typed)",
  "json_encode_tree" => "JSON encode (tree)", "json_encode_typed" => "JSON encode (typed)", "cbor_encode_tree" => "CBOR encode (tree)", "cbor_encode_typed" => "CBOR encode (typed)",
}.freeze

def median(list)
  sorted = list.sort
  middle = sorted.size / 2
  sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
end

# Steal share of all CPU time between the two `cpu ` lines of /proc/stat.
def steal_share(proc_stat_path)
  first, last = File.readlines(proc_stat_path).map { |line| line.split[1..].map(&:to_i) }
  return nil unless first && last
  deltas = last.zip(first).map { |after, before| after - before }
  total = deltas.sum
  total.positive? ? deltas[7].to_f / total : nil
end

out_dir = ARGV.shift or abort File.read(__FILE__).lines[1, 9].join
list_of_run_dirs = ARGV
abort "name at least one RUN_DIR" if list_of_run_dirs.empty?

list_of_exclusions = []
list_of_passes = []
list_of_messages = {}
list_of_run_dirs.each do |run_dir|
  Dir[File.join(run_dir, "**", "*.jsonl")].sort.each do |path|
    steal_path = path.sub(/\.jsonl\z/, "-proc_stat.txt")
    if File.exist?(steal_path)
      steal = steal_share(steal_path)
      if steal && steal > STEAL_LIMIT
        list_of_exclusions << { "file" => path, "reason" => format("CPU steal %.1f%% over the pass (limit 10%%)", steal * 100) }
        next
      end
    end
    lines = File.readlines(path).map { |line| JSON.parse(line) }
    unless lines.any? { |line| line["line"] == "done" }
      list_of_exclusions << { "file" => path, "reason" => "the pass has no done line (it did not finish)" }
      next
    end
    lines.select { |line| line["line"] == "message" }.each do |line|
      list_of_messages[line["message"]] ||= { "json_bytes" => line["json_text"].bytesize, "cbor_bytes" => line["cbor_hex"].size / 2 }
    end
    measurements = lines.select { |line| line["line"] == "measurement" }
    measurements.group_by { |line| line["place"] }.each do |place, rows|
      list_of_passes << { "file" => path, "place" => place, "rows" => rows }
    end
  end
end

summary = { "steal_limit" => STEAL_LIMIT, "list_of_exclusions" => list_of_exclusions, "messages" => list_of_messages, "cells" => {} }
LIST_OF_PLACES.each do |place|
  passes = list_of_passes.select { |pass| pass["place"] == place }
  next if passes.empty?
  LIST_OF_MESSAGES.each do |message|
    LIST_OF_OPERATIONS.each do |operation|
      rows = passes.flat_map { |pass| pass["rows"].select { |row| row["message"] == message && row["operation"] == operation } }
      next if rows.empty?
      list_of_samples = rows.flat_map { |row| row["list_of_ns_per_operation"] }
      list_of_allocations = rows.map { |row| row["allocated_bytes_per_operation"] }.compact
      summary["cells"]["#{place}|#{message}|#{operation}"] = {
        "place" => place, "message" => message, "operation" => operation, "passes" => rows.size,
        "median_ns" => median(rows.map { |row| row["median_ns_per_operation"] }).round(1),
        "min_ns" => list_of_samples.min.round(1), "max_ns" => list_of_samples.max.round(1),
        "allocated_bytes" => list_of_allocations.empty? ? nil : median(list_of_allocations).round,
      }
    end
  end
end

def cell(summary, place, message, operation)
  summary["cells"]["#{place}|#{message}|#{operation}"]
end

def microseconds(nanoseconds)
  value = nanoseconds / 1000.0
  value >= 100 ? value.round.to_s : format("%.2f", value)
end

markdown = +""
LIST_OF_MESSAGES.each do |message|
  sizes = list_of_messages[message] || {}
  markdown << "### #{message} (JSON #{sizes["json_bytes"]} bytes, CBOR #{sizes["cbor_bytes"]} bytes)\n\n"
  markdown << "Time per message, microseconds: median of pass medians (range of all samples), passes.\n\n"
  markdown << "| Place | #{LIST_OF_OPERATIONS.map { |operation| OPERATION_LABEL[operation] }.join(" | ")} | CBOR decode vs JSON decode (tree) |\n"
  markdown << "|---|#{"---|" * LIST_OF_OPERATIONS.size}---|\n"
  LIST_OF_PLACES.each do |place|
    next unless LIST_OF_OPERATIONS.any? { |operation| cell(summary, place, message, operation) }
    columns = LIST_OF_OPERATIONS.map do |operation|
      found = cell(summary, place, message, operation)
      found ? "#{microseconds(found["median_ns"])} (#{microseconds(found["min_ns"])}-#{microseconds(found["max_ns"])}), #{found["passes"]}" : "n/a"
    end
    json_decode = cell(summary, place, message, "json_decode_tree")
    cbor_decode = cell(summary, place, message, "cbor_decode_tree")
    ratio = json_decode && cbor_decode ? format("%+.0f%%", (cbor_decode["median_ns"] / json_decode["median_ns"] - 1) * 100) : "n/a"
    markdown << "| #{PLACE_LABEL[place]} | #{columns.join(" | ")} | #{ratio} |\n"
  end
  markdown << "\nAllocated bytes per message (Crystal GC heap; the browser's own JSON has no allocation counter).\n\n"
  markdown << "| Place | #{LIST_OF_OPERATIONS.map { |operation| OPERATION_LABEL[operation] }.join(" | ")} |\n"
  markdown << "|---|#{"---|" * LIST_OF_OPERATIONS.size}\n"
  LIST_OF_PLACES.each do |place|
    next if place == "chrome-javascript"
    next unless LIST_OF_OPERATIONS.any? { |operation| cell(summary, place, message, operation) }
    columns = LIST_OF_OPERATIONS.map do |operation|
      found = cell(summary, place, message, operation)
      found && found["allocated_bytes"] ? found["allocated_bytes"].to_s : "n/a"
    end
    markdown << "| #{PLACE_LABEL[place]} | #{columns.join(" | ")} |\n"
  end
  markdown << "\n"
end
unless list_of_exclusions.empty?
  markdown << "Excluded passes:\n\n"
  list_of_exclusions.each { |exclusion| markdown << "- `#{exclusion["file"]}`: #{exclusion["reason"]}\n" }
end

FileUtils.mkdir_p(out_dir)
File.write(File.join(out_dir, "codec_summary.json"), JSON.pretty_generate(summary) + "\n")
File.write(File.join(out_dir, "codec_tables.md"), markdown)
puts markdown
