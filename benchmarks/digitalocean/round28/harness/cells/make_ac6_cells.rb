require "json"
# Writes AC6's cells files into the harness's cells/ folder (run from the harness folder):
#   /usr/bin/ruby cells/make_ac6_cells.rb            # every framework whose frameworks/<name>/build.sh is committed
#   /usr/bin/ruby cells/make_ac6_cells.rb go-nethttp kemal   # only these (plus amber)
#
# cells/AC6-smoke.json: every framework, 1 pair, 1 short run per cell, to find what breaks
#   before measured money is spent.
# cells/AC6-amber.json: the amber row (D-new, Beryl, as AC1 built it), own front and behind
#   Caddy, plus 1,000 held idle TLS connections; with amber-premium when its compiler is pinned.
# cells/AC6-<framework>.json: one framework per session (own front, Caddy front, idle), plus
#   the amber row's own-front cells as a same-droplet reference, so each peer is also compared
#   with Amber on the same three droplet pairs (hosts differ by up to about 1.5x, AC1).
# Each session's estimate (printed) stays under MAX_SESSION_HOURS droplet hours per droplet.
ROUND28 = File.expand_path("../..", __dir__)
FRAMEWORKS_DIR = File.join(ROUND28, "frameworks")
LOCK = JSON.parse(File.read(File.join(__dir__, "..", "tools.lock.json")))
MAX_SESSION_HOURS = 3.0
# Timings from AC1's sessions: about 85 s per measured run with its new-connection run and the
# snapshots, about 25 s per server switch (start, warmup), about 30 minutes of setup, builds and
# calibration, about 5 minutes per idle cell and about 1 minute per profile.
SECONDS_PER_RUN = 88
SECONDS_PER_SWITCH = 25
SETUP_SECONDS = 35 * 60
IDLE_SECONDS = 5 * 60
PROFILE_SECONDS = 60

COMMON = {
  "card" => "AC6",
  "pairs" => 3,
  "runs_per_cell" => 5,
  "warmup_seconds" => 15,
  "measured_seconds" => 60,
  "handshake_seconds" => 10,
  "profile_seconds" => 20,
  "target_size" => "s-1vcpu-512mb-10gb",
  "loadgen_size" => "c2-8vcpu-16gb",
  "loadgen_size_note" => "On 2026-12-04 the Premium Intel sizes AC1 used were not available in nyc1 (droplet create: 'Size is not available in this region'), so the load generator is the 8-vCPU dedicated CPU-Optimized size, which PLAN 11a.1 prefers anyway; calibration and per-run load-generator CPU prove its headroom. It is also the build machine for every framework.",
  "calibration_size" => "s-4vcpu-8gb-amd",
  "region" => "nyc1",
  "idle_levels" => [1_000],
  "idle_pause_seconds" => 30,
  "idle_batch" => 250,
}
BASE_FLAGS = ["--release", "--mcpu=x86-64-v2", "-Dbenchmark_diagnostics"]
# The amber row: the Round 27 schema_contract server as AC1's D-new built it (crystal-alpha,
# Beryl TLS through amber/tls). amber-premium is the same source built with the premium compiler
# once its tarball is pinned in tools.lock.json as the compiler "D-premium".
AMBER_BINARIES = {
  "amber" => {"binary" => "dnew", "spec" => {"commit" => "HEAD", "compiler" => "D-new", "build_flags" => BASE_FLAGS + ["-Dbenchmark_tls_beryl"],
                                              "tls_library" => "Beryl (Amber's vendored copy, amber/tls)",
                                              "note" => "amber: crystal-alpha 1.22.3-incremental-8_2 (Mica, Beryl); TLS through Amber's own listener, as AC1's D-new"}},
  "amber-premium" => {"binary" => "premium", "spec" => {"commit" => "HEAD", "compiler" => "D-premium", "build_flags" => BASE_FLAGS + ["-Dbenchmark_tls_beryl"],
                                                         "tls_library" => "Beryl (Amber's vendored copy, amber/tls)",
                                                         "note" => "amber-premium: the same source and TLS as amber"}},
}
PEERS = %w[go-nethttp node-fastify rails-puma phoenix-bandit kemal].freeze
TARBALL_ORDER = (["amber-generated"] + PEERS).freeze

def landed?(name)
  File.exist?(File.join(FRAMEWORKS_DIR, name, "build.sh")) && File.exist?(File.join(FRAMEWORKS_DIR, name, "run.sh"))
end

def amber_rows
  rows = ["amber"]
  rows << "amber-premium" if LOCK.fetch("compilers").key?("D-premium")
  rows
end

def cell(framework, front, payload, connections, kind: "throughput", profile: false)
  c = {"framework" => framework, "front" => front, "transport" => "T1", "routes" => "R1002", "kind" => kind}
  c.merge!("payload" => payload, "connections" => connections) unless kind == "idle"
  if (amber = AMBER_BINARIES[framework])
    c.merge!("binary" => amber["binary"], "dependency_chain" => amber["spec"]["compiler"])
  end
  c["profile"] = true if profile
  c
end

# Own front and Caddy front at P0 and P1 x 16 and 256 connections, and the idle cell (own front).
def framework_cells(framework, idle: true, caddy: true)
  fronts = caddy ? %w[own caddy] : %w[own]
  cells = fronts.flat_map do |front|
    %w[P0 P1].product([16, 256]).map { |payload, c| cell(framework, front, payload, c, profile: front == "own" && payload == "P1" && c == 256) }
  end
  cells << cell(framework, "own", nil, nil, kind: "idle") if idle
  cells
end

def estimate_hours(plan)
  cells = plan["cells"]
  throughput = cells.count { |c| c["kind"] == "throughput" }
  variants = cells.select { |c| c["kind"] == "throughput" }.map { |c| [c["framework"], c["front"]] }.uniq.size
  idle = cells.count { |c| c["kind"] == "idle" }
  profiles = cells.count { |c| c["profile"] }
  seconds = SETUP_SECONDS + throughput * plan["runs_per_cell"] * (plan["measured_seconds"] + SECONDS_PER_RUN - 60) +
            (variants + 1) * plan["runs_per_cell"] * (SECONDS_PER_SWITCH + plan["warmup_seconds"] - 15) + idle * IDLE_SECONDS + profiles * PROFILE_SECONDS
  (seconds / 3600.0).round(2)
end

def write(name, purpose, cells, extra = {})
  binaries = cells.map { |c| c["binary"] }.compact.uniq
  binaries = ["dnew"] if binaries.empty? # payloads, the holder and the certificate come from the workload build
  specs = AMBER_BINARIES.values.to_h { |a| [a["binary"], a["spec"]] }
  plan = COMMON.merge("purpose" => purpose, "binaries" => specs.select { |label, _| binaries.include?(label) }, "cells" => cells).merge(extra)
  hours = estimate_hours(plan)
  plan["estimated_droplet_hours_per_droplet"] = hours
  abort "cells/#{name}.json: estimate #{hours} h is above #{MAX_SESSION_HOURS} h; split it" if hours > MAX_SESSION_HOURS
  File.write(File.join(__dir__, "#{name}.json"), JSON.pretty_generate(plan) + "\n")
  puts "cells/#{name}.json: #{cells.size} cells, about #{hours} h per droplet"
end

wanted = ARGV.empty? ? TARBALL_ORDER : ARGV
tarball_rows = TARBALL_ORDER.select { |name| wanted.include?(name) && landed?(name) }
absent = TARBALL_ORDER.select { |name| wanted.include?(name) } - tarball_rows
caddy = landed?("caddy")
puts "frameworks landed: #{tarball_rows.join(", ")}; absent: #{absent.empty? ? "none" : absent.join(", ")}; caddy #{caddy ? "landed" : "absent (no Caddy rows)"}"
puts "amber rows: #{amber_rows.join(", ")}#{amber_rows.include?("amber-premium") ? "" : " (amber-premium waits for the D-premium compiler in tools.lock.json)"}"

# Smoke: every row, one pair, one 15-second run per cell, idle cells included.
smoke_cells = (amber_rows + tarball_rows).flat_map { |f| framework_cells(f, caddy: caddy) }
write("AC6-smoke", "AC6 smoke: every landed framework (#{(amber_rows + tarball_rows).join(", ")}) at P0 and P1 x 16 and 256 connections, own TLS front#{caddy ? " and behind Caddy" : ""}, and 1,000 held idle TLS connections; one pair, one short run per cell, to find what breaks before the measured sessions.",
      smoke_cells, {"pairs" => 1, "runs_per_cell" => 1, "warmup_seconds" => 5, "measured_seconds" => 15, "handshake_seconds" => 5, "profile_seconds" => 10})

amber_rows.each do |row|
  write("AC6-#{row}", "AC6 session for the #{row} row: T1 own front#{caddy ? " and behind Caddy" : ""} x P0, P1 x 16 and 256 connections on the 1,002-route table, and 1,000 held idle TLS connections; 3 pairs, 5 x 60 s runs per cell.",
        framework_cells(row, caddy: caddy))
end
tarball_rows.each do |row|
  reference = framework_cells("amber", idle: false, caddy: false).map { |c| c.reject { |k, _| k == "profile" } }
  write("AC6-#{row}", "AC6 session for #{row}: T1 own front#{caddy ? " and behind Caddy" : ""} x P0, P1 x 16 and 256 connections on the 1,002-route table, and 1,000 held idle TLS connections; plus the amber row's own-front cells on the same droplets as a reference. 3 pairs, 5 x 60 s runs per cell.",
        framework_cells(row, caddy: caddy) + reference)
end
