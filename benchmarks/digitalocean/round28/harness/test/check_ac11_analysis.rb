#!/usr/bin/ruby
# Laptop check of AC11's measures and combine step, with no droplet: the transport order per pair,
# the ALPN and generator transport checks, the relay's GC pauses per minute from a hand-made
# GC_PRINT_STATS journal, and combine_ac11.rb on a hand-made two-pair session.
#   /usr/bin/ruby test/check_ac11_analysis.rb [FOLDER]   (FOLDER is emptied and reused)
require "json"
require "fileutils"
require_relative "../remote/ac11_measures"
require_relative "../combine_ac11"

FOLDER = File.expand_path(ARGV[0] || File.join(ENV.fetch("CLAUDE_JOB_DIR", "/tmp") + "/tmp", "ac11-analysis-fixture"))
$failures = []

def check(label, actual, expected)
  if actual == expected
    puts "ok    #{label}: #{actual.inspect}"
  else
    puts "FAIL  #{label}: got #{actual.inspect}, want #{expected.inspect}"
    $failures << label
  end
end

# --- order ------------------------------------------------------------------------------------
cells = [{"label" => "h1"}, {"label" => "h2"}]
check("pair 1 runs the cells as listed", Ac11Measures.transport_order(cells, 1).map { |cell| cell["label"] }, %w[h1 h2])
check("pair 2 runs h2 first", Ac11Measures.transport_order(cells, 2).map { |cell| cell["label"] }, %w[h2 h1])
check("pair 3 runs h1 first", Ac11Measures.transport_order(cells, 3).map { |cell| cell["label"] }, %w[h1 h2])
four = %w[h1 h2 h1-tuned h2-tuned].map { |label| {"label" => label} }
check("four cells rotate by one per pair", Ac11Measures.transport_order(four, 2).map { |cell| cell["label"] }, %w[h2 h1-tuned h2-tuned h1])

# --- ALPN probe output (openssl 3.0 s_client, as on Ubuntu 24.04) -------------------------------
h2_probe = "CONNECTED(00000003)\n---\nNew, TLSv1.3, Cipher is TLS_AES_128_GCM_SHA256\nProtocol: TLSv1.3\nALPN protocol: h2\nVerify return code: 0 (ok)\n"
none_probe = "CONNECTED(00000003)\nNew, TLSv1.3, Cipher is TLS_AES_128_GCM_SHA256\nNo ALPN negotiated\nVerify return code: 0 (ok)\n"
check("ALPN h2 parsed", Ac11Measures.parse_alpn_probe(h2_probe), {"alpn" => "h2", "tls_version" => "TLSv1.3", "connected" => true})
check("no ALPN parsed as nil", Ac11Measures.parse_alpn_probe(none_probe)["alpn"], nil)
check("h1 is served by a server without ALPN", Ac11Measures.alpn_serves?("h1", nil), true)
check("h2 is not served by a server without ALPN", Ac11Measures.alpn_serves?("h2", nil), false)

# --- the generator's own report -----------------------------------------------------------------
settings_line = {"form" => "compact", "transport" => "h2"}
check("reported transport from the settings line", Ac11Measures.generator_reported_transport([settings_line]),
      {"key" => "transport", "value" => "h2", "transport" => "h2"})
check("HTTP/1.1 normalizes to h1", Ac11Measures.normalize_transport("HTTP/1.1"), "h1")
check("no report field gives nil", Ac11Measures.generator_reported_transport([{"form" => "compact"}]), nil)
agreeing = Ac11Measures.transport_check("h2", "h2", [{"transport" => "h2"}] * 4, true)
check("h2 asked, ALPN h2, four processes report h2: verified", [agreeing["verified"], agreeing["fail_reasons"]], [true, []])
mismatch = Ac11Measures.transport_check("h2", "h2", [{"transport" => "h2"}, {"transport" => "h1"}], true)
check("a process that fell back to h1 fails the phase", mismatch["fail_reasons"], ["generator g1 negotiated h1, asked h2"])
silent = Ac11Measures.transport_check("h1", nil, [nil], true)
check("a silent generator fails when the report is required", silent["fail_reasons"], ["generator g0 did not report its transport"])
check("a silent generator is a note when it is not", Ac11Measures.transport_check("h1", nil, [nil], false).values_at("verified", "fail_reasons", "notes"),
      [false, [], ["generator g0 did not report its transport"]])
wrong_alpn = Ac11Measures.transport_check("h2", "http/1.1", [{"transport" => "h2"}], true)
check("ALPN answering http/1.1 to an h2 offer fails", wrong_alpn["fail_reasons"], ["ALPN probe offering only h2 got \"http/1.1\""])

# --- GC_PRINT_STATS journal, journalctl -o short-unix --------------------------------------------
def collection(stamp, number, heap_kib, marking, pause)
  host = "1796349400.000000 amber-capacity-target game_relay[4046]:"
  ["#{format("%.6f", stamp - 0.002)} amber-capacity-target game_relay[4046]: Initiating full world-stop collection!",
   "#{format("%.6f", stamp - 0.002)} amber-capacity-target game_relay[4046]: --> Marking for collection ##{number} after 1758544 allocated bytes",
   "#{format("%.6f", stamp - 0.001)} amber-capacity-target game_relay[4046]: GC ##{number} freed 701104 bytes, heap #{heap_kib} KiB (+ 0 KiB unmapped + 1024 KiB internal)",
   "#{format("%.6f", stamp - 0.001)} amber-capacity-target game_relay[4046]: World-stopped marking took #{marking} (0 ms in average)",
   "#{format("%.6f", stamp)} amber-capacity-target game_relay[4046]: Finalize and initiate sweep took 0 ms 15515 ns + 0 ms 47345 ns",
   "#{format("%.6f", stamp)} amber-capacity-target game_relay[4046]: Complete collection took #{pause}",
   "#{host} Grow heap to 4476 KiB after 563344 bytes allocated"].join("\n")
end
journal = ["-- Boot 1 --", "1796349399.000000 amber-capacity-target systemd[1]: Started game-relay.service.",
           collection(1796349401.5, 1, 3356, "1 ms 169219 ns", "1 ms 346949 ns"),
           collection(1796349410.0, 2, 8000, "18 ms 0 ns", "19 ms 500000 ns"),
           collection(1796349430.0, 3, 9000, "40 ms 0 ns", "41 ms 0 ns"),
           collection(1796349470.0, 4, 9100, "60 ms 0 ns", "61 ms 250000 ns"),
           "1796349471.000000 amber-capacity-target game_relay[4046]: --> Marking for collection #5 after 1 allocated bytes"].join("\n")
events = Ac11Measures.parse_gc_journal(journal)
check("one event per completed collection (the unfinished #5 is left out)", events.map { |event| event["collection"] }, [1, 2, 3, 4])
check("pause from 'Complete collection took'", events.map { |event| event["pause_ms"] }, [1.347, 19.5, 41.0, 61.25])
check("marking from 'World-stopped marking took'", events[1]["marking_ms"], 18.0)
check("heap from 'GC #N freed'", events.map { |event| event["heap_kib"] }, [3356, 8000, 9000, 9100])
minute = Ac11Measures.gc_figures(events, 1796349405.0, 1796349465.0)
check("a minute counts the collections that finished in it", minute["gc_collections"], 2)
check("pause p50, p99 and max of the minute (nearest rank)", minute.values_at("gc_pause_p50_ms", "gc_pause_p99_ms", "gc_pause_max_ms"), [19.5, 41.0, 41.0])
check("stopped share of the minute", minute["gc_stopped_share"], 0.00101)
check("an empty minute has no pauses", Ac11Measures.gc_figures(events, 1796349480.0, 1796349540.0).values_at("gc_collections", "gc_pause_p99_ms"), [0, nil])

# --- combine_ac11.rb on a two-pair session --------------------------------------------------------
FileUtils.rm_rf(FOLDER)
session = File.join(FOLDER, "ac11-202612050000")

def step(players, p99_gc, cpu)
  {"players" => players, "games_running" => players / 4, "measured_seconds" => 60.0, "delivery_p99_ms" => 20.0, "messages_lost" => 0,
   "messages_undelivered" => 0, "relay_cpu_us_per_message_handled" => cpu, "relay_cpu_share_of_one_vcpu" => 0.3,
   "process_kb_per_player" => 40.0, "machine_kb_per_player" => 60.0, "relay_rss_kb_median" => 30_000, "mem_available_kb_min" => 200_000,
   "gc_collections_per_s" => 1.0, "gc_pause_p50_ms" => 10.0, "gc_pause_p99_ms" => p99_gc, "gc_pause_max_ms" => p99_gc + 1,
   "gc_stopped_share" => 0.01, "payload_bytes_per_player_per_s" => 900.0, "loadgen_busy_share" => 0.2, "passed" => true}
end

def cell(transport, position, players, p99_gc, cpu, verified: true)
  proof = {"transport" => {"verified" => verified}}
  hold = proof.merge("passed" => true, "steps" => [step(players, p99_gc, cpu)] * 10,
                     "wire" => {"phase_seconds" => 600.0, "target_rx_bytes" => 600 * players * 500, "target_tx_bytes" => 600 * players * 1500})
  {"label" => transport, "transport" => transport, "position" => position, "ceiling_players" => players,
   "ramp" => proof.merge("steps" => []), "holds" => [hold]}
end

[[1, %w[h1 h2], {"h1" => cell("h1", 1, 200, 30.0, 20.0), "h2" => cell("h2", 2, 300, 20.0, 15.0)}],
 [2, %w[h2 h1], {"h2" => cell("h2", 1, 400, 22.0, 14.0, verified: false), "h1" => cell("h1", 2, 300, 35.0, 21.0)}]].each do |pair, order, transports|
  FileUtils.mkdir_p(File.join(session, "pair#{pair}"))
  File.write(File.join(session, "pair#{pair}", "summary-pair#{pair}.json"), JSON.generate({"pair" => pair, "transport_order" => order, "transports" => transports}))
end
FileUtils.mkdir_p(File.join(session, "session"))
File.write(File.join(session, "session", "session.json"), JSON.generate({"estimated_cost_usd" => 0.61, "droplets" => {"p1-target" => {"size" => "s-1vcpu-512mb-10gb"}}}))
result, table = combine_ac11(FOLDER, [session])
check("h1 held per pair", result.dig("cells", "h1", "held_players_by_pair"), {"ac11-202612050000/pair1" => 200, "ac11-202612050000/pair2" => 300})
check("h2 lowest, median, best", result.dig("cells", "h2").values_at("held_players_lowest", "held_players_median", "held_players_best"), [300, 350.0, 400])
check("h1 median when first and when second", result.dig("cells", "h1").values_at("held_players_median_when_first", "held_players_median_when_second"), [200, 300])
check("h2 GC pause p99, median minute", result.dig("cells", "h2", "held_gc_pause_p99_ms_median"), 21.0)
check("h1 CPU µs per message", result.dig("cells", "h1", "held_relay_cpu_us_per_message_handled_median"), 20.5)
check("wire bytes per player per second", result.dig("cells", "h1", "held_wire_bytes_per_player_per_s_median"), 2000.0)
check("unproven transport shows in the table", table.include?("| ac11-202612050000/pair2 | h2 then h1 | 300 | 400 | yes | **no** |"), true)
check("cost summed from session.json", result["total_estimated_cost_usd"], 0.61)
check("files written", %w[combined.json combined_table.md].all? { |name| File.exist?(File.join(FOLDER, name)) }, true)
FileUtils.rm_rf(FOLDER)

puts
puts $failures.empty? ? "all checks passed" : "#{$failures.size} FAILED: #{$failures.join("; ")}"
exit($failures.empty? ? 0 : 1)
