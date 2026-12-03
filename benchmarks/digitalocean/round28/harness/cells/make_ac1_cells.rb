require "json"
# Writes AC1's three cells files into the harness's cells/ folder (run from the harness folder).
COMMON = {
  "card" => "AC1",
  "pairs" => 3,
  "runs_per_cell" => 5,
  "warmup_seconds" => 15,
  "measured_seconds" => 60,
  "handshake_seconds" => 10,
  "profile_seconds" => 20,
  "target_size" => "s-1vcpu-512mb-10gb",
  "loadgen_size" => "s-8vcpu-16gb-intel",
  "loadgen_size_note" => "As AC0: DigitalOcean offers no dedicated-CPU size in nyc1 on 2026-12-03, so the load generator is the 8-vCPU Premium Intel shared size; calibration and per-run load-generator CPU prove its headroom.",
  "calibration_size" => "s-4vcpu-8gb-intel",
  "region" => "nyc1",
}
BASE_FLAGS = ["--release", "--mcpu=x86-64-v2", "-Dbenchmark_diagnostics"]
BINARIES = {
  "dold" => {"commit" => "HEAD", "compiler" => "D-old", "build_flags" => BASE_FLAGS + ["-Dbenchmark_tls_openssl"], "tls_library" => "OpenSSL (Ubuntu libssl3)",
             "note" => "D-old: stock Crystal 1.22.3; TLS on OpenSSL through stdlib HTTP::Server#bind_tls (handshake in the connection fiber), TLS 1.3 only"},
  "dnew" => {"commit" => "HEAD", "compiler" => "D-new", "build_flags" => BASE_FLAGS + ["-Dbenchmark_tls_beryl"], "tls_library" => "Beryl (Amber's vendored copy, amber/tls)",
             "note" => "D-new: crystal-alpha 1.22.3-incremental-8_2 (Mica, Beryl); TLS through Amber's own listener, Amber::TLS::Backend"},
  "dmid" => {"commit" => "HEAD", "compiler" => "D-old", "build_flags" => BASE_FLAGS + ["-Dbenchmark_tls_beryl"], "tls_library" => "Beryl (Amber's vendored copy, amber/tls)",
             "note" => "Attribution cell: stock Crystal 1.22.3 with Amber's Beryl listener, what a stock-Crystal Amber app gets today; separates the compiler from the TLS library"},
}

def cell(transport, binary, payload, connections, routes: "R1002", profile: false, **extra)
  chain = BINARIES.fetch(binary)["compiler"]
  {"transport" => transport, "dependency_chain" => chain, "payload" => payload, "connections" => connections,
   "routes" => routes, "binary" => binary}.merge(profile ? {"profile" => true} : {}).merge(extra.transform_keys(&:to_s))
end

def write(name, purpose, binaries, cells, extra = {})
  plan = COMMON.merge("purpose" => purpose, "binaries" => BINARIES.select { |k, _| binaries.include?(k) }, "cells" => cells).merge(extra)
  File.write("cells/#{name}.json", JSON.pretty_generate(plan) + "\n")
  puts "cells/#{name}.json: #{cells.size} cells"
end

# Throughput sessions, one payload each so every session stays well inside three droplet hours
# (AC0: about 100 s per measured run with its new-connection run and overhead). Up to three run
# at once (round28.rb session ... --alongside).
PAYLOAD_NAMES = {"P0" => "empty-body GET on a filler route", "P1" => "schema JSON", "P2" => "schema CBOR", "P3" => "COSE"}
%w[P1 P2 P0 P3].each do |payload|
  cells = []
  %w[dold dnew].each do |binary|
    %w[T0 T1].each do |transport|
      [16, 256].each { |c| cells << cell(transport, binary, payload, c, profile: %w[P0 P1].include?(payload) && c == 256) }
    end
  end
  binaries = %w[dold dnew]
  if payload == "P1"
    [16, 256].each { |c| cells << cell("T1", "dmid", "P1", c, profile: c == 256) }
    binaries << "dmid"
  end
  write("AC1-#{payload.downcase}", "AC1 throughput session for #{payload} (#{PAYLOAD_NAMES[payload]}): T0 and T1 x D-old and D-new x 16 and 256 connections on the 1,002-route table#{payload == "P1" ? ", plus the D-old+Beryl attribution cells" : ""}. Each run is followed by a new-connection run (a TLS 1.3 handshake per request at T1).",
        binaries, cells)
end

memory = []
%w[dold dnew].each do |binary|
  %w[T0 T1].each { |transport| memory << cell(transport, binary, nil, nil, kind: "idle") }
end
%w[R1002 R1002D1000 R10k].each do |routes|
  %w[P0 P1].each { |payload| memory << cell("T1", "dnew", payload, 256, routes: routes) }
end
memory << cell("T1", "dnew", "P1", 256, kind: "soak", measured_seconds: 1800)
write("AC1-memory", "AC1 memory session: memory per held idle connection at 1,000, 10,000 and 50,000 (T0 and T1 x D-old and D-new); route tables R1002, R1002D1000 (R1002 plus 1,000 shadowed routes, so R1002 is its pruned form) and R10k at T1/D-new, P0 and P1, 256 connections; one 30-minute T1/D-new/P1/C256 run with memory sampled every second.",
      %w[dold dnew], memory, {"idle_levels" => [1_000, 10_000, 50_000], "idle_pause_seconds" => 30})

# Rerun of the idle-connection cells and the soak with the review-1 fixes (the holder opens in
# batches the harness approves; readings are saved as taken). AC1-memory ran them with the first holder.
rerun = memory.select { |c| c["kind"] == "idle" } + memory.select { |c| c["kind"] == "soak" }
write("AC1-idle-soak", "AC1 rerun of memory per held idle connection (T0 and T1 x D-old and D-new at 1,000, 10,000 and 50,000) and the 30-minute T1/D-new/P1/C256 soak, with the holder opening in harness-approved batches.",
      %w[dold dnew], rerun, {"idle_levels" => [1_000, 10_000, 50_000], "idle_pause_seconds" => 30, "idle_batch" => 250})
