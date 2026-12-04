require "json"
# Writes AC3's cells files into the harness's cells/ folder (run from the harness folder):
#   /usr/bin/ruby cells/make_ac3_cells.rb
#
# AC3 (HTTP/2 over TLS 1.3 with post-quantum key exchange; PLAN section 7 "AC3" and Seth's
# 2026-12-04 addendum in chunks/AC3.md). Transports: T1 HTTP/1.1 over TLS 1.3 (oha), T2 HTTP/2 over
# TLS 1.3 with ALPN h2 (h2load), T2c prior-knowledge HTTP/2 cleartext (h2load, diagnostic). Chains:
# D-old is AC1's dold binary and flags (stock Crystal 1.22.3, OpenSSL, X25519 then P-256); D-new is
# crystal-alpha 1.22.3-incremental-8_2 with Beryl main 7ae0e3b (shards/dnew-beryl-7ae0e3b) and
# Amber's HTTP/2 server, one binary run with two key-exchange settings: KXmlkem (X25519MLKEM768,
# then X25519) and KXx25519 (X25519 only). Every D-new cell serves through
# Amber::HTTP2::DualProtocolServer, as an Amber app does, so its T1 and T2 cells with the same
# setting share one server process (AC1's D-new T1 cells used stdlib's HTTP::Server).
#
# THE TRIM, and why. The full sweep is 36 T2 cells (2 groups x P0, P1, P2 x S1, S10, S100 x C16,
# C256), 12 T2c, 12 T1 and the HPACK cells: about 64 cells, six or seven sessions of AC1's size
# (about 10 cells, 3 pairs, 5 runs of 60 s, about an hour each), more than about four parallel
# sessions of about an hour hold. So, as the card allows: P1 keeps every stream level (1, 10,
# 100); P0 and P2 keep S1 and S100; T2c keeps S1 and S100 for P0 and P1. S10 for P0 stays only in
# the HPACK cells (4,096 against 0, which need it). That is 54 throughput cells in five sessions
# plus one idle session; run them as two waves of three (`--alongside`).
#
# Profiles (perf record -g, folded and SVG): every P1 cell at C256, T1 and T2, each group, D-old
# included. Full handshakes (16 clients, a new connection each): every P0 cell at T1 (openssl
# s_time -new) and T2 (run_full_handshakes, ALPN h2).
COMMON = {
  "card" => "AC3",
  "pairs" => 3,
  "runs_per_cell" => 5,
  "warmup_seconds" => 15,
  "measured_seconds" => 60,
  "handshake_seconds" => 10,
  "profile_seconds" => 20,
  "target_size" => "s-1vcpu-512mb-10gb",
  "loadgen_size" => "s-8vcpu-16gb-intel",
  "loadgen_size_note" => "As AC0 and AC1: the 8-vCPU Premium Intel shared size; calibration and per-run load-generator CPU prove its headroom. h2load runs 4 threads (-t 4, at most half the load generator's vCPUs), so it stays under the 70% exclusion line.",
  "calibration_size" => "s-4vcpu-8gb-intel",
  "region" => "nyc1",
  "h2tools" => true,
  "h2load_threads" => 4,
  "max_concurrent_streams" => 256,
  "full_handshake_clients" => 16,
  "kx_groups" => {"mlkem" => ["X25519MLKEM768", "X25519"], "x25519" => ["X25519"]},
}
BASE_FLAGS = ["--release", "--mcpu=x86-64-v2", "-Dbenchmark_diagnostics"]
BINARIES = {
  "dold" => {"commit" => "HEAD", "compiler" => "D-old", "build_flags" => BASE_FLAGS + ["-Dbenchmark_tls_openssl"], "tls_library" => "OpenSSL (Ubuntu libssl3 3.0.13)",
             "note" => "D-old, as AC1: stock Crystal 1.22.3; TLS on OpenSSL through stdlib HTTP::Server#bind_tls (handshake in the connection fiber), TLS 1.3 only, groups X25519 then P-256; HTTP/1.1 only. Shards from the repository's shard.lock (Beryl 0.2.6, Mica 0.4.0)."},
  "dnew" => {"commit" => "HEAD", "compiler" => "D-new", "build_flags" => BASE_FLAGS + ["-Dbenchmark_tls_beryl"], "shards" => "dnew-beryl-7ae0e3b",
             "tls_library" => "Beryl main 7ae0e3b93e1d15bb7630d90341044ee85892a7ca (X25519MLKEM768 first), amber/tls",
             "note" => "D-new: crystal-alpha 1.22.3-incremental-8_2 (Mica, Beryl); TLS through Amber's Beryl listener with the cell's --tls-groups; HTTP/1.1 and HTTP/2 through Amber::HTTP2::DualProtocolServer (--http2)."},
}

def cell(transport, binary, payload, connections, streams: nil, kx: nil, profile: false, **extra)
  chain = BINARIES.fetch(binary)["compiler"]
  row = {"transport" => transport, "dependency_chain" => chain, "payload" => payload, "connections" => connections, "routes" => "R1002", "binary" => binary}
  row["streams"] = streams if streams
  row["kx"] = kx if kx
  row["http2_server"] = true if binary == "dnew"
  row["keeps_library_groups"] = true if binary == "dold"
  row["profile"] = true if profile
  row.merge(extra.map { |key, value| [key.to_s, value] }.to_h)
end

# Droplet hours and dollars for one session, from AC1's timings: about 20 minutes of setup, builds
# and calibration (the HTTP/2 tools build beside the Crystal builds); per cell and run the measured
# seconds plus about 12 s of snapshots and switches, 15 s more for T1's new-connection run, 12 s
# more for a P0 full-handshake run, and a warmup on about half the runs (server switches); a
# minute per profile; per idle level its pause plus about two minutes. Three targets and three
# load generators; the calibration droplet for 10 minutes. Hourly prices from DigitalOcean's
# size list on 2026-12-03.
HOURLY = {"s-1vcpu-512mb-10gb" => 0.00595, "s-8vcpu-16gb-intel" => 0.16667, "s-4vcpu-8gb-intel" => 0.08333,
          "s-2vcpu-4gb" => 0.03571, "s-4vcpu-8gb" => 0.07143}
def estimate(plan)
  per_run = plan["cells"].select { |c| c.fetch("kind", "throughput") == "throughput" }.sum do |c|
    plan["measured_seconds"] + 12 + plan["warmup_seconds"] / 2.0 + (c["transport"] == "T1" ? plan["handshake_seconds"] + 5 : 0) +
      (c["payload"] == "P0" && %w[T1 T2].include?(c["transport"]) ? plan["handshake_seconds"] + 2 : 0)
  end
  idle = plan["cells"].count { |c| c["kind"] == "idle" }
  profiles = plan["cells"].count { |c| c["profile"] }
  levels = plan.fetch("idle_levels", [1_000, 10_000, 50_000]).size
  seconds = 20 * 60 + per_run * plan["runs_per_cell"] + profiles * 60 + idle * (levels * (plan.fetch("idle_pause_seconds", 30) + 120) + 60)
  hours = seconds / 3600.0
  pairs = plan["pairs"]
  extra = plan["extra_loadgens"]
  extra_count = extra ? extra["count"] : 0
  extra_hourly = extra ? extra["count"] * HOURLY.fetch(extra["size"]) : 0
  {"wall_hours" => hours.round(2), "droplet_hours" => (hours * pairs * (2 + extra_count) + 10 / 60.0).round(2),
   "dollars" => (hours * pairs * (HOURLY[plan["target_size"]] + HOURLY[plan["loadgen_size"]] + extra_hourly) + HOURLY[plan["calibration_size"]] * 10 / 60.0).round(2)}
end

def write(name, purpose, binaries, cells, extra = {})
  plan = COMMON.merge("purpose" => purpose, "binaries" => BINARIES.select { |k, _| binaries.include?(k) }, "cells" => cells).merge(extra)
  plan["estimate"] = estimate(plan)
  File.write("cells/#{name}.json", JSON.pretty_generate(plan) + "\n")
  puts "cells/#{name}.json: #{cells.size} cells, about #{plan["estimate"]["wall_hours"]} h wall, #{plan["estimate"]["droplet_hours"]} droplet hours, $#{plan["estimate"]["dollars"]}"
end

KX = %w[mlkem x25519].freeze
CONNECTIONS = [16, 256].freeze

t1 = []
CONNECTIONS.each do |c|
  %w[P0 P1].each { |payload| t1 << cell("T1", "dold", payload, c, kx: "x25519", profile: payload == "P1" && c == 256) }
end
KX.each do |kx|
  %w[P0 P1].each do |payload|
    CONNECTIONS.each { |c| t1 << cell("T1", "dnew", payload, c, kx: kx, profile: payload == "P1" && c == 256) }
  end
end
write("AC3-t1", "AC3 T1 (HTTP/1.1 over TLS 1.3, oha): D-old (OpenSSL, X25519) and D-new with each key-exchange setting, P0 and P1, C16 and C256. Each run is followed by a new-connection run; P0 cells add full handshakes (openssl s_time -new, 16 clients).",
      %w[dold dnew], t1)

p1 = []
KX.each do |kx|
  [1, 10, 100].each do |streams|
    CONNECTIONS.each { |c| p1 << cell("T2", "dnew", "P1", c, streams: streams, kx: kx, profile: c == 256) }
  end
end
write("AC3-t2-p1", "AC3 T2 (HTTP/2 over TLS 1.3, ALPN h2, h2load) P1 schema JSON: each key-exchange setting x 1, 10 and 100 streams per connection x C16 and C256; profiles at C256.",
      %w[dnew], p1)

p0 = []
KX.each do |kx|
  [1, 100].each do |streams|
    CONNECTIONS.each { |c| p0 << cell("T2", "dnew", "P0", c, streams: streams, kx: kx) }
  end
end
CONNECTIONS.each do |c|
  [4_096, 0].each { |size| p0 << cell("T2", "dnew", "P0", c, streams: 10, kx: "mlkem", hpack_table_size: size) }
end
write("AC3-t2-p0", "AC3 T2 P0 (empty-body GET on a filler route): each key-exchange setting x 1 and 100 streams x C16 and C256, plus the HPACK cells (X25519MLKEM768, 10 streams, C16 and C256, dynamic table 4,096 against 0 in both directions). Every cell adds full handshakes with ALPN h2 (run_full_handshakes, 16 clients).",
      %w[dnew], p0)

p2 = []
KX.each do |kx|
  [1, 100].each do |streams|
    CONNECTIONS.each { |c| p2 << cell("T2", "dnew", "P2", c, streams: streams, kx: kx) }
  end
end
write("AC3-t2-p2", "AC3 T2 P2 schema CBOR: each key-exchange setting x 1 and 100 streams x C16 and C256.", %w[dnew], p2)

t2c = []
%w[P0 P1].each do |payload|
  [1, 100].each do |streams|
    CONNECTIONS.each { |c| t2c << cell("T2c", "dnew", payload, c, streams: streams) }
  end
end
# The smallest reply (PLAN section 6's 122 bytes): the trimmed health check at 100 streams per
# connection over TLS, with the dynamic table at 4,096 and at 0.
[4_096, 0].each { |size| t2c << cell("T2", "dnew", "P0", 16, streams: 100, kx: "mlkem", hpack_table_size: size, trim_response_headers: true) }
write("AC3-t2c-smallest", "AC3 T2c (prior-knowledge HTTP/2 cleartext, diagnostic; no key exchange) P0 and P1 x 1 and 100 streams x C16 and C256, plus the smallest-reply cells: T2 P0 trimmed headers (HEADERS.md), 100 streams, C16, HPACK table 4,096 and 0.",
      %w[dnew], t2c)

idle = [cell("T2", "dnew", nil, nil, kx: "mlkem", kind: "idle"), cell("T2", "dnew", nil, nil, kx: "x25519", kind: "idle"),
        cell("T1", "dnew", nil, nil, kx: "mlkem", kind: "idle")]
write("AC3-idle", "AC3 memory per held idle connection: T2 with each key-exchange setting (each connection: TLS 1.3 with ALPN h2, the preface and SETTINGS exchange, one GET on stream 1, then idle) and T1 D-new (X25519MLKEM768) for reference, at 1,000, 10,000 and 50,000 down to the 32 MiB floor.",
      %w[dnew], idle, {"idle_levels" => [1_000, 10_000, 50_000], "idle_pause_seconds" => 30, "idle_batch" => 250})

# Seth's load-generator cost comparison (2026-12-04): the same target and cells driven once by the
# Premium s-8vcpu-16gb-intel generator and once by several Basic droplets together (connections
# split evenly, started in the same second, results summed: split_generators). The goal is the
# target's CPU at 85% or more during the load with every generator under 70%; analyze.rb reports
# target_busy_during_load_percent, each generator's CPU and rate, and session.json each droplet's
# size, hours and dollars (droplet_costs, cost_by_size).
def generator_cells(size, count)
  [cell("T2", "dnew", "P1", 256, streams: 10, kx: "mlkem"),
   cell("T2", "dnew", "P1", 256, streams: 10, kx: "mlkem", split_generators: count, generator_size: size),
   cell("T1", "dnew", "P1", 256, kx: "mlkem"),
   cell("T1", "dnew", "P1", 256, kx: "mlkem", split_generators: count, generator_size: size)]
end
[["s-2vcpu-4gb", 3], ["s-4vcpu-8gb", 2]].each do |size, count|
  write("AC3-loadgen-cost-#{count}x#{size}", "Load-generator cost comparison: T2 D-new P1 C256 S10 (X25519MLKEM768) and T1 D-new P1 C256, each driven by the Premium #{COMMON["loadgen_size"]} and by #{count} Basic #{size} droplets together.",
        %w[dnew], generator_cells(size, count), {"pairs" => 1, "runs_per_cell" => 3, "extra_loadgens" => {"size" => size, "count" => count}})
end

# The smoke session (one pair, one run per cell, short runs): proves every mechanism before the
# measured sessions spend their hour each.
smoke = [
  cell("T1", "dold", "P0", 16, kx: "x25519"),
  cell("T1", "dnew", "P0", 16, kx: "mlkem"),
  cell("T1", "dnew", "P0", 16, kx: "x25519"),
  cell("T2", "dnew", "P1", 16, streams: 10, kx: "mlkem", profile: true),
  cell("T2", "dnew", "P1", 16, streams: 10, kx: "x25519"),
  cell("T2c", "dnew", "P0", 16, streams: 10, trim_response_headers: true),
  cell("T2", "dnew", "P0", 16, streams: 10, kx: "mlkem", hpack_table_size: 0),
  cell("T2", "dnew", nil, nil, kx: "mlkem", kind: "idle"),
]
write("AC3-smoke", "AC3 smoke: one pair, one run per cell, short runs; T1 D-old P0, T1 D-new P0 with each group (full handshakes), T2 P1 S10 with each group (one profiled), T2c P0 S10 with trimmed headers, T2 P0 S10 HPACK 0 (full handshakes with ALPN h2), and 1,000 held T2 connections.",
      %w[dold dnew], smoke, {"pairs" => 1, "runs_per_cell" => 1, "warmup_seconds" => 5, "measured_seconds" => 20, "handshake_seconds" => 5,
                             "profile_seconds" => 10, "idle_levels" => [1_000], "idle_pause_seconds" => 10, "idle_batch" => 250})
write("AC3-smoke-loadgen", "AC3 smoke of the load-generator cost comparison: one run per cell, short runs, three Basic s-2vcpu-4gb generators.",
      %w[dnew], generator_cells("s-2vcpu-4gb", 3), {"pairs" => 1, "runs_per_cell" => 1, "warmup_seconds" => 5, "measured_seconds" => 20, "handshake_seconds" => 5,
                                                    "profile_seconds" => 10, "extra_loadgens" => {"size" => "s-2vcpu-4gb", "count" => 3}})
