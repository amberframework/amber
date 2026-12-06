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

# --- memory end: heap ceiling abort, kernel OOM kill and MemAvailable floor, recorded apart ---------
unit_journal = <<~JOURNAL
  2026-12-05T09:20:01+0000 target game_relay_afte[4100]: Out of memory: failed to allocate 65536 bytes
  2026-12-05T09:28:01+0000 target game_relay_afte[8713]: GC Warning: Out of Memory! Heap size: 191 MiB. Returning NULL!
  2026-12-05T09:28:01+0000 target game_relay_afte[8713]: Out of memory: failed to allocate 4096 bytes
  2026-12-05T09:28:01+0000 target systemd[1]: amber-game-relay.service: Main process exited, code=exited, status=1/FAILURE
JOURNAL
heap = Ac11Measures.memory_end(unit_journal: unit_journal, kernel_log: "", accounting: "Result=exit-code\nExecMainCode=1\nExecMainStatus=1\n",
                               pid: 8713, memory_floor: nil, relay_alive: false)
check("Crystal's GC.oom line of this pid is a heap ceiling abort, not an OOM kill",
      heap.values_at("heap_ceiling_abort", "oom_kill", "memory_floor", "memory_stop", "exec_main_status"), [true, false, false, "heap_ceiling_abort", "1"])
check("another start's lines in the unit journal are not this phase's", heap["evidence"].none? { |line| line.include?("[4100]") }, true)
kernel = "2026-12-05T09:29:01+0000 target kernel: Out of memory: Killed process 8713 (game_relay_afte) total-vm:300000kB, anon-rss:201728kB\n"
killed = Ac11Measures.memory_end(unit_journal: "", kernel_log: kernel, accounting: "Result=oom-kill\n", pid: 8713, memory_floor: nil, relay_alive: false)
check("a kernel kill of this pid is an OOM kill, not a heap ceiling abort",
      killed.values_at("heap_ceiling_abort", "oom_kill", "memory_stop"), [false, true, "oom_kill"])
other_pid = Ac11Measures.memory_end(unit_journal: "", kernel_log: kernel, accounting: "Result=success\n", pid: 9000, memory_floor: nil, relay_alive: true)
check("a kernel kill of another pid is not this relay's", other_pid.values_at("oom_kill", "memory_stop"), [false, nil])
floor = Ac11Measures.memory_end(unit_journal: "", kernel_log: "", accounting: "Result=success\n", pid: 8713,
                                memory_floor: {"mem_available_kb" => 30_000}, relay_alive: true)
check("the MemAvailable floor alone is a memory floor stop", floor.values_at("heap_ceiling_abort", "oom_kill", "memory_floor", "memory_stop"), [false, false, true, "memory_floor"])
survived = Ac11Measures.memory_end(unit_journal: "x game_relay_afte[8713]: GC Warning: Out of Memory! Heap size: 191 MiB. Returning NULL!\n",
                                   kernel_log: nil, accounting: "Result=success\n", pid: 8713, memory_floor: nil, relay_alive: true)
check("a Boehm warning the relay survived is counted, not called an abort; an unread kernel log is marked",
      survived.values_at("heap_ceiling_abort", "heap_warning_lines", "kernel_log_read"), [false, 1, false])

# --- relay settings: server.max_connections lifted where the kit sets it ----------------------------
require_relative "../ac5_game"
after_settings = relay_settings({"server" => {"max_connections" => 2000, "gc_max_heap_mib" => 192, "write_timeout_seconds" => 30}}, "10.0.0.2")
check("the kit's max_connections 2000 becomes 100,000; the other server keys stay as shipped",
      after_settings["server"].values_at("max_connections", "gc_max_heap_mib", "write_timeout_seconds"), [100_000, 192, 30])
before_settings = relay_settings({"server" => {"host" => "0.0.0.0"}}, "10.0.0.2")
check("a YAML without max_connections (AC5's relay) gets none", before_settings["server"].key?("max_connections"), false)
check("the whole TLS listener block stays lifted", after_settings["tls_listener"]["max_open_connections"], LIFTED)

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
  hold = proof.merge("phase" => "#{transport}/hold-1-#{players / 4}games", "passed" => true, "steps" => [step(players, p99_gc, cpu)] * 10,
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
transports_with_stop = JSON.parse(File.read(File.join(session, "pair2", "summary-pair2.json")))
transports_with_stop["transports"]["h2"]["ramp"]["memory_end"] = {"heap_ceiling_abort" => false, "oom_kill" => true, "memory_floor" => true}
transports_with_stop["transports"]["h2"]["ramp"]["phase"] = "h2/ramp"
transports_with_stop["transports"]["h2"]["holds"][0]["memory_end"] = {"heap_ceiling_abort" => false, "oom_kill" => false, "memory_floor" => false}
File.write(File.join(session, "pair2", "summary-pair2.json"), JSON.generate(transports_with_stop))
analyzer_output = `/usr/bin/ruby #{File.join(__dir__, "..", "analyze_ac11_final.rb")} #{session} 2>&1`
check("analyze_ac11_final.rb tables each memory stop apart", analyzer_output.include?("| 2 | h2 | ramp: oom_kill+memory_floor |"), true)
check("a cell with no memory stop says so", analyzer_output.include?("| 1 | h1 | none (heap ceiling and OOM kill not recorded in this session) |"), true)
FileUtils.rm_rf(FOLDER)

# --- host class gate (doctl, ssh and rsync stubbed; test/check_host_class_gate.rb) ----------------
gate_output = `/usr/bin/ruby #{File.join(__dir__, "check_host_class_gate.rb")} 2>&1`
gate_passed = $?.success?
puts gate_output.lines.grep(/^(ok|FAIL) /).map { |line| "  gate #{line}" }.join
check("host class gate checks pass with doctl stubbed", [gate_passed, gate_output.lines.last.to_s.strip], [true, "all host class checks passed"])
host_session = File.join(FOLDER, "ac11f4-202612060000")
FileUtils.mkdir_p(File.join(host_session, "session"))
FileUtils.mkdir_p(File.join(host_session, "pair1"))
File.write(File.join(host_session, "pair1", "summary-pair1.json"), JSON.generate({"pair" => 1, "transport_order" => %w[h1], "transports" => {"h1" => cell("h1", 1, 200, 30.0, 20.0)}}))
File.write(File.join(host_session, "session", "session.json"), JSON.generate({"target_host_class" => {"bogomips" => 5387, "tolerance" => 0.01, "max_attempts" => 6},
  "rejected_droplets_cost_usd" => 0.0003, "host_class_attempts" => [
    {"role" => "p1-target", "attempt" => 1, "droplet_id" => 11, "model_name" => "DO-Regular", "bogomips" => 4988.28, "verdict" => "rejected", "created_at" => "2026-12-06T00:00:00Z", "destroyed_at" => "2026-12-06T00:03:00Z"},
    {"role" => "p1-target", "attempt" => 2, "droplet_id" => 12, "model_name" => "DO-Regular", "bogomips" => 5387.34, "verdict" => "accepted", "created_at" => "2026-12-06T00:03:10Z", "destroyed_at" => nil},
    {"role" => "p1-loadgen", "attempt" => 1, "droplet_id" => 13, "model_name" => "DO-Premium-Intel", "bogomips" => 4200.0, "verdict" => "recorded (not gated)", "created_at" => "2026-12-06T00:00:00Z", "destroyed_at" => nil}]}))
host_output = `/usr/bin/ruby #{File.join(__dir__, "..", "analyze_ac11_final.rb")} #{host_session} 2>&1`
check("analyze_ac11_final.rb tables each host class attempt", host_output.include?("| p1-target | 1 | 11 | DO-Regular | 4988.28 | rejected |") && host_output.include?("| p1-loadgen | 1 | 13 | DO-Premium-Intel | 4200.0 | recorded (not gated) |"), true)
check("the host class table names the gate", host_output.include?("gate: BogoMIPS 5387 ± 1.0%, at most 6 droplets per target; 1 target replaced"), true)
FileUtils.rm_rf(FOLDER)

puts
puts $failures.empty? ? "all checks passed" : "#{$failures.size} FAILED: #{$failures.join("; ")}"
exit($failures.empty? ? 0 : 1)
