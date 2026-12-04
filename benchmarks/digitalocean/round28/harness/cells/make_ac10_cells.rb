# Card AC10 (Beryl memory per TLS connection) cells files:
#   AC10-profile.json  one pair: T0 and T1 idle at 1,000 with the memory census, Beryl main
#                      7ae0e3b (before), to itemize the bytes each idle connection holds.
#
#   /usr/bin/ruby cells/make_ac10_cells.rb
require "json"

BASE = JSON.parse(File.read(File.join(__dir__, "AC1-idle-soak.json")))
  .slice("runs_per_cell", "warmup_seconds", "measured_seconds", "handshake_seconds", "profile_seconds",
         "target_size", "loadgen_size", "loadgen_size_note", "calibration_size", "region")

def binary(shards, note)
  {"commit" => "HEAD", "compiler" => "D-new",
   "build_flags" => ["--release", "--mcpu=x86-64-v2", "-Dbenchmark_diagnostics", "-Dbenchmark_tls_beryl", "-Dbenchmark_memory_census"],
   "shards" => shards, "tls_library" => note,
   "note" => "D-new: crystal-alpha 1.22.3-incremental-8_2; Amber's Beryl listener; memory census on SIGUSR2"}
end

def idle(transport, binary, extra = {})
  {"transport" => transport, "dependency_chain" => "D-new", "payload" => nil, "connections" => nil, "routes" => "R1002",
   "binary" => binary, "kind" => "idle", "census" => true}.merge(extra)
end

profile = BASE.merge(
  "card" => "AC10", "pairs" => 1,
  "purpose" => "AC10 profile: itemize memory per idle connection, T0 against T1 on Beryl main 7ae0e3b, census at 0 and 1,000 held.",
  "binaries" => {"before" => binary("dnew-beryl-7ae0e3b", "Beryl main 7ae0e3b93e1d15bb7630d90341044ee85892a7ca, amber/tls")},
  "cells" => [idle("T0", "before"), idle("T1", "before")],
  "idle_levels" => [1000], "idle_pause_seconds" => 30, "idle_batch" => 250)
File.write(File.join(__dir__, "AC10-profile.json"), JSON.pretty_generate(profile) + "\n")
puts "wrote AC10-profile.json"
