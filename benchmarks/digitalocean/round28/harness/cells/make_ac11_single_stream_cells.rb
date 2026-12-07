require "json"
# Writes AC11's single-stream cells file into the harness's cells/ folder (run from the harness folder):
#   /usr/bin/ruby cells/make_ac11_single_stream_cells.rb [after-label=commit ...]
#
# AC11 piece 2 (card plans/week-relay-2026-11-28/chunks/AC11.md): one HTTP/2 stream per
# connection should cost no more server CPU per request than HTTP/1.1. AC3 measured HTTP/2 at
# one stream (h2load -m 1) 39-46% above HTTP/1.1 per schema-JSON request. These cells compare
# Amber's HTTP/2 server before the change (v2-dev a601c95f) with each later commit, on AC3's
# D-new chain and settings: TLS 1.3 through Beryl main 7ae0e3b, X25519MLKEM768 first, every cell
# served by Amber::HTTP2::DualProtocolServer.
#
# Per binary: T1 (HTTP/1.1, oha) P0 and P1, T2 at one stream (h2load -m 1) P0 and P1, and T2 at
# ten streams P1 as a guard against slowing the multi-stream path; all at 16 connections. The
# binary's label goes into each cell name through "env_tag", since AC3's names carry no binary.
# Profiles: T1 P1 and T2 S1 P1 of every binary.
#
# Labels and commits default to "before" (a601c95f) and "after" (5c1dde60, the reader serving a lone request); name
# others on the command line as label=commit, or label=commit:shards to build with another
# tools.lock.json benchmark_shards entry (default dnew-beryl-7ae0e3b), e.g.
#   after2=57d2c094:dnew-beryl-7ae0e3b-mica-5882861
# "file=NAME.json" writes cells/NAME.json instead of cells/AC11-single-stream.json, and "m10=P0,P1"
# measures ten streams at those payloads (default P1). "compiler=NAME" builds every binary with that
# tools.lock.json compiler (default D-new), e.g. compiler=D-new-9 for H2F-5; "card=NAME" sets the card; "prefix=NAME" names the session id's prefix (default the card, lowercased).
COMMON = {
  "card" => "AC11",
  "pairs" => 2,
  "runs_per_cell" => 5,
  "warmup_seconds" => 15,
  "measured_seconds" => 60,
  "handshake_seconds" => 10,
  "profile_seconds" => 20,
  "target_size" => "s-1vcpu-512mb-10gb",
  "loadgen_size" => "s-8vcpu-16gb-intel",
  "loadgen_size_note" => "As AC3: the 8-vCPU Premium Intel shared size; calibration and per-run load-generator CPU prove its headroom. h2load runs 4 threads.",
  "calibration_size" => "s-4vcpu-8gb-intel",
  "region" => "nyc1",
  "h2tools" => true,
  "h2load_threads" => 4,
  "max_concurrent_streams" => 256,
  "full_handshake_clients" => 16,
  "kx_groups" => {"mlkem" => ["X25519MLKEM768", "X25519"], "x25519" => ["X25519"]},
}
FLAGS = ["--release", "--mcpu=x86-64-v2", "-Dbenchmark_diagnostics", "-Dbenchmark_tls_beryl"]

DEFAULT_SHARDS = "dnew-beryl-7ae0e3b"
list_of_commits = {"before" => `git rev-parse a601c95f`.strip}
list_of_commits["after"] = `git rev-parse 5c1dde60`.strip
list_of_shards = Hash.new(DEFAULT_SHARDS)
cells_file = "AC11-single-stream.json"
list_of_m10_payloads = ["P1"]
compiler = "D-new"
card = COMMON["card"]
session_prefix = nil
ARGV.each do |argument|
  label, target = argument.split("=", 2)
  if label == "file"
    cells_file = target
    next
  elsif label == "compiler"
    compiler = target
    next
  elsif label == "prefix"
    session_prefix = target
    next
  elsif label == "card"
    card = target
    next
  elsif label == "m10"
    list_of_m10_payloads = target.split(",")
    next
  end
  commit, shards = target.split(":", 2)
  list_of_commits[label] = `git rev-parse #{commit}`.strip
  list_of_shards[label] = shards if shards
end
abort "a commit did not resolve: #{list_of_commits.inspect}" if list_of_commits.values.any? { |sha| sha !~ /\A\h{40}\z/ }

$compiler = compiler
LOCK = JSON.parse(File.read("tools.lock.json"))
abort "compiler #{compiler} is not in tools.lock.json" unless LOCK["compilers"].key?(compiler)
compiler_version = LOCK.dig("compilers", compiler, "homebrew", "compiler_version")

# The TLS library a shard set carries, from its tools.lock.json benchmark_shards entry.
def tls_library(shards)
  beryl = LOCK.dig("benchmark_shards", shards, "beryl") || {}
  name = beryl["version"] ? "Beryl #{beryl["version"]}" : "Beryl main #{beryl["commit"] || "7ae0e3b93e1d15bb7630d90341044ee85892a7ca"}"
  "#{name} (X25519MLKEM768 first), amber/tls"
end

binaries = list_of_commits.to_h do |label, commit|
  [label, {"commit" => commit, "compiler" => compiler, "build_flags" => FLAGS, "shards" => list_of_shards[label],
           "overlay" => ["benchmarks/schema_contract_http_server.cr"],
           "tls_library" => tls_library(list_of_shards[label]),
           "note" => "AC11 #{label}: Amber at #{commit[0, 12]}, crystal-alpha #{compiler_version} (#{compiler}), shards #{list_of_shards[label]}, served by Amber::HTTP2::DualProtocolServer (--http2)."}]
end

def cell(transport, label, payload, streams: nil, profile: false)
  row = {"transport" => transport, "dependency_chain" => $compiler, "payload" => payload, "connections" => 16, "routes" => "R1002",
         "binary" => label, "env_tag" => label, "kx" => "mlkem", "http2_server" => true}
  row["streams"] = streams if streams
  row["profile"] = true if profile
  row
end

cells = binaries.keys.flat_map do |label|
  [cell("T1", label, "P0"), cell("T1", label, "P1", profile: true),
   cell("T2", label, "P0", streams: 1), cell("T2", label, "P1", streams: 1, profile: true)] +
    list_of_m10_payloads.map { |payload| cell("T2", label, payload, streams: 10) }
end

HOURLY = {"s-1vcpu-512mb-10gb" => 0.00595, "s-8vcpu-16gb-intel" => 0.16667, "s-4vcpu-8gb-intel" => 0.08333}
# As make_ac3_cells.rb: setup about 20 minutes; per run the measured seconds plus about 12 s of
# snapshots, half a warmup, T1's new-connection run and P0's full-handshake run; a minute per profile.
per_run = cells.sum do |cell_row|
  COMMON["measured_seconds"] + 12 + COMMON["warmup_seconds"] / 2.0 + (cell_row["transport"] == "T1" ? COMMON["handshake_seconds"] + 5 : 0) +
    (cell_row["payload"] == "P0" ? COMMON["handshake_seconds"] + 2 : 0)
end
hours = (20 * 60 + per_run * COMMON["runs_per_cell"] + cells.count { |cell_row| cell_row["profile"] } * 60) / 3600.0
estimate = {"wall_hours" => hours.round(2), "droplet_hours" => (hours * COMMON["pairs"] * 2 + 10 / 60.0).round(2),
            "dollars" => (hours * COMMON["pairs"] * (HOURLY[COMMON["target_size"]] + HOURLY[COMMON["loadgen_size"]]) + HOURLY[COMMON["calibration_size"]] * 10 / 60.0).round(2)}

purpose = "AC11 single stream: Amber's HTTP/2 at one stream per connection against HTTP/1.1, " \
          "#{binaries.map { |label, spec| "#{label} #{spec["commit"][0, 12]}" }.join(", ")}; #{compiler}, TLS 1.3 (Beryl), P0 and P1, C16."
plan = COMMON.merge("card" => card, "purpose" => purpose, "binaries" => binaries, "cells" => cells, "estimate" => estimate)
plan["session_prefix"] = session_prefix if session_prefix
File.write("cells/#{cells_file}", JSON.pretty_generate(plan) + "\n")
puts "cells/#{cells_file}: #{cells.size} cells, about #{estimate["wall_hours"]} h wall, #{estimate["droplet_hours"]} droplet hours, $#{estimate["dollars"]}"
