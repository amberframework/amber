require "json"
# Writes AC12's three cells files (run from the harness folder). Three builds take turns run by run
# on the same droplets: v2-dev before AC12 (base, df7850f71) and AC12 (the commit given) with request
# slots off (off, the safety fixes alone) and on (on), the setting by environment override. All are
# D-new (crystal-alpha) on Beryl main 7ae0e3b (TLS 1.3, X25519MLKEM768 first), served with --http2,
# so HTTP/1.1 goes through Amber::HTTP2::DualProtocolServer as an app's does (AC12/DESIGN.md
# section 5). Each build gets an env_tag, which names its cells; base sets no environment.
# Three sessions so each stays near an hour of wall time; they can run --alongside each other.
#   /usr/bin/ruby cells/make_ac12_cells.rb [AC12 commit]   # default 1f012a5f9 (the measured sessions; the smoke ran 66d1beea1)
#   /usr/bin/ruby cells/make_ac12_cells.rb <sha> --suffix final   # writes cells/AC12-final-*.json
AC12_COMMIT = ARGV[0] || "1f012a5f97a7ced9e006e92b8c91976c6fc70e3f"
SUFFIX = (i = ARGV.index("--suffix")) ? "-" + ARGV.fetch(i + 1) : ""
FLAGS = ["--release", "--mcpu=x86-64-v2", "-Dbenchmark_diagnostics", "-Dbenchmark_tls_beryl"]
DNEW = {"compiler" => "D-new", "build_flags" => FLAGS, "shards" => "dnew-beryl-7ae0e3b",
        "tls_library" => "Beryl main 7ae0e3b93e1d15bb7630d90341044ee85892a7ca (X25519MLKEM768 first), amber/tls"}
BINARIES = {
  "base" => DNEW.merge("commit" => "df7850f71f129009380d716ffe932ce836b6ac13",
                       "note" => "amberframework/amber v2-dev before AC12 (merge of #1518), its own benchmark server; --http2 so HTTP/1.1 runs through DualProtocolServer"),
  "ac12" => DNEW.merge("commit" => AC12_COMMIT,
                       "note" => "perf/ac12-request-slots: Amber's own request loop on HTTP/1.1, the HTTP/2 lease, request slots by AMBER_SERVER_REQUEST_SLOTS_ENABLED"),
}
BUILDS = {
  "base" => {"binary" => "base", "env_tag" => "base"},
  "off" => {"binary" => "ac12", "env_tag" => "off", "server_env" => {"AMBER_SERVER_REQUEST_SLOTS_ENABLED" => "false"}},
  "on" => {"binary" => "ac12", "env_tag" => "on", "server_env" => {"AMBER_SERVER_REQUEST_SLOTS_ENABLED" => "true"}},
}
COMMON = {
  "card" => "AC12",
  "pairs" => 3,
  "runs_per_cell" => 5,
  "warmup_seconds" => 15,
  "measured_seconds" => 30,
  "handshake_seconds" => 5,
  "profile_seconds" => 20,
  "target_size" => "s-1vcpu-512mb-10gb",
  "loadgen_size" => "s-8vcpu-16gb-intel",
  "loadgen_size_note" => "As AC0, AC1, AC3 and AC9: the 8-vCPU Premium Intel shared size; calibration and per-run load-generator CPU prove its headroom.",
  "calibration_size" => "s-4vcpu-8gb-intel",
  "region" => "nyc1",
  "max_concurrent_streams" => 256,
  "h2load_threads" => 4,
  "kx_groups" => {"mlkem" => ["X25519MLKEM768", "X25519"]},
  "full_handshake_runs" => false,
  "binaries" => BINARIES,
}

def cell(transport, payload, connections, build, extra = {})
  spec = BUILDS.fetch(build)
  {"transport" => transport, "dependency_chain" => "D-new", "payload" => payload, "connections" => connections,
   "routes" => "R1002", "binary" => spec["binary"], "kx" => "mlkem", "http2_server" => true, "env_tag" => spec["env_tag"]}
    .merge(spec.key?("server_env") ? {"server_env" => spec["server_env"]} : {}).merge(extra)
end

# Each measurement cell lists its three builds side by side; run_cells.rb rotates the list one
# place per run, so each build goes first in turn and the three alternate run by run.
def throughput(transport, payload, list_of_connections, extra = {})
  list_of_connections.flat_map do |connections|
    BUILDS.keys.map { |build| cell(transport, payload, connections, build, extra.merge(connections == 256 && payload == "P1" ? {"profile" => true} : {})) }
  end
end

sessions = {
  "AC12-t1-p0" => {"purpose" => "AC12 T1 (HTTP/1.1 over TLS 1.3, oha) P0 empty GET at 16 and 256 connections: base, off and on alternating run by run.",
                   "cells" => throughput("T1", "P0", [16, 256])},
  "AC12-t1-p1" => {"purpose" => "AC12 T1 (HTTP/1.1 over TLS 1.3, oha) P1 schema JSON at 16 and 256 connections: base, off and on alternating run by run; profiles at 256.",
                   "cells" => throughput("T1", "P1", [16, 256])},
  "AC12-t2" => {"purpose" => "AC12 T2 (HTTP/2 over TLS 1.3, ALPN h2, h2load) P1 at 10 streams, 16 and 256 connections, base, off and on alternating run by run, profiles at 256; then memory per held idle HTTP/1.1-over-TLS connection at 1,000, read 35 s after the level is reached (past the 10 s slot trim interval twice over) for each build.",
                "h2tools" => true, "full_handshake_clients" => 16,
                "idle_levels" => [1_000], "idle_pause_seconds" => 60, "idle_batch" => 250,
                "idle_settle_seconds" => 25, "idle_read_delay_seconds" => 35,
                "cells" => throughput("T2", "P1", [16, 256], "streams" => 10) +
                           BUILDS.keys.map { |build| cell("T1", nil, nil, build, "kind" => "idle") }},
}
sessions.each do |name, extra|
  plan = COMMON.merge(extra)
  file = "cells/#{name.sub("AC12-", "AC12#{SUFFIX}-")}.json"
  File.write(file, JSON.pretty_generate(plan) + "\n")
  puts "#{file}: #{plan["cells"].size} cells (ac12 at #{AC12_COMMIT[0, 12]})"
end
