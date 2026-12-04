require "json"
# Writes AC9's two cells files (run from the harness folder): Round 27's commit, v2-dev before
# AC9 (base) and v2-dev with AC9 (ac9), all built the same way and run on the same droplets,
# alternating run by run. T0 and T1 are separate sessions so each stays near an hour of droplet time.
BASE_FLAGS = ["--release", "--mcpu=x86-64-v2", "-Dbenchmark_diagnostics", "-Dbenchmark_tls_openssl"]
BINARIES = {
  "r27" => {"commit" => "36bbceac51ee641082c1955c547caa941b93ff28", "compiler" => "D-old", "build_flags" => BASE_FLAGS,
            "overlay" => ["benchmarks/schema_contract_http_server.cr"], "tls_library" => "OpenSSL (Ubuntu libssl3)",
            "note" => "Round 27 source with today's benchmark server file (it adds the diagnostics hook and the OpenSSL listener, which stock Crystal provides)"},
  "base" => {"commit" => "8ff6fd60a74d53079422380081d61f0214898605", "compiler" => "D-old", "build_flags" => BASE_FLAGS, "tls_library" => "OpenSSL (Ubuntu libssl3)",
             "note" => "v2-dev before AC9 (merge of #1508)"},
  "ac9" => {"commit" => "HEAD", "compiler" => "D-old", "build_flags" => BASE_FLAGS, "tls_library" => "OpenSSL (Ubuntu libssl3)",
            "note" => "v2-dev with AC9's request-path change"},
}
COMMON = {
  "card" => "AC9",
  "pairs" => 3,
  "runs_per_cell" => 5,
  "warmup_seconds" => 15,
  "measured_seconds" => 30,
  "handshake_seconds" => 5,
  "profile_seconds" => 20,
  "target_size" => "s-1vcpu-512mb-10gb",
  "loadgen_size" => "s-8vcpu-16gb-intel",
  "loadgen_size_note" => "As AC0 and AC1: no dedicated-CPU size in nyc1, so the load generator is the 8-vCPU Premium Intel shared size; calibration and per-run load-generator CPU prove its headroom.",
  "calibration_size" => "s-4vcpu-8gb-intel",
  "region" => "nyc1",
  "binaries" => BINARIES,
}
%w[T0 T1].each do |transport|
  cells = []
  %w[P0 P1].each do |payload|
    [16, 256].each do |connections|
      BINARIES.each_key do |binary|
        cells << {"transport" => transport, "dependency_chain" => "D-old", "payload" => payload, "connections" => connections,
                  "routes" => "R1002", "binary" => binary}.merge(connections == 256 && payload == "P1" ? {"profile" => true} : {})
      end
    end
  end
  plan = COMMON.merge("purpose" => "AC9 #{transport}: Round 27 (r27), v2-dev before AC9 (base) and with it (ac9) on the same droplets, P0 and P1 at 16 and 256 connections, 1,002 routes, stock Crystal 1.22.3, TLS (T1) on OpenSSL for all three so only Amber's request path differs.",
                      "cells" => cells)
  File.write("cells/AC9-#{transport.downcase}.json", JSON.pretty_generate(plan) + "\n")
  puts "cells/AC9-#{transport.downcase}.json: #{cells.size} cells"
end
