#!/usr/bin/ruby
# AC11. Runs on a load generator. AC5's game cells (remote/run_game_cells.rb: its phases, sampler,
# pass rule and figures) once per transport cell, on the same relay binary and the same target:
#
#   h1  WebSockets over HTTP/1.1 on TLS 1.3 (AC5's cell)
#   h2  WebSockets over HTTP/2 extended CONNECT (RFC 8441) on TLS 1.3
#
# The driver passes the cells in this pair's order (pair 1 as the cells file lists them, pair 2
# starting from the second: each transport goes first on every other pair). Each cell runs a ramp
# and holds exactly as AC5 does, every phase on a fresh relay, with the generator's
# `--transport h1|h2` flag and the cell's relay environment over the relay's production YAML.
#
# Each phase adds to AC5's files:
#   tls_probe.txt, alpn_probe.txt   openssl s_client -tls1_3 offering h2 and http/1.1, http/1.1
#                                   alone, and h2 alone: the protocol the relay selects
#   relay_gc_journal.txt, gc_events.tsv   the relay's Boehm collections (GC_PRINT_STATS=1)
#   steps.json                      every step also gets gc_collections and pause p50/p99/max
#                                   (relay_cpu_us_per_message_handled, process_kb_per_player,
#                                   machine_kb_per_player are AC5's); the phase gets "transport":
#                                   what was asked, the ALPN answers, each generator process's
#                                   reported transport, and whether they agree
#
# A transport the generator or the relay cannot speak is recorded as unavailable and skipped.
#
# Collector sessions (the cells file's kit_builds and fixed_games, AC11's collector settings):
# instead of a ramp and holds, every cell runs each count in fixed_games for fixed_steps measured
# steps, each on a fresh relay of the cell's kit build (relay_builds[cell "kit"]), fixed_repeats
# times. The order goes round the cells (this pair's rotation) inside each count, inside each
# repeat, so before and after builds alternate. With collector_record the relay also writes
# RELAY_COLLECTOR_RECORD (the kit's tooling/relay_load/record_collector_activity.cr: GC.stats,
# gc_no, CPU ticks, RSS and collector events once a second), saved as collector.jsonl.
#   ruby run_ac11_cells.rb CONFIG.json               run this pair's cells
#   ruby run_ac11_cells.rb CONFIG.json --plan-only   print the phases and commands, run nothing
require_relative "run_game_cells"
require_relative "ac11_measures"

class TransportUnavailable < StandardError; end

LIST_OF_CELLS = CONFIG.fetch("transport_cells")
IS_COLLECTING_GC = CONFIG.fetch("relay_gc_stats", true)
IS_REPORT_REQUIRED = CONFIG.fetch("require_generator_transport_report", true)
GENERATOR = "/opt/amber-bench/bin/relay_load"
RELAY_BUILDS = CONFIG["relay_builds"]
IS_RECORDING_COLLECTOR = CONFIG.fetch("collector_record", false)

def generator_has_transport_flag?
  out, = Open3.capture2e(GENERATOR, "--help")
  out.include?("--transport")
end

def relay_environment_for(cell)
  (IS_COLLECTING_GC ? {"GC_PRINT_STATS" => "1"} : {}).merge(cell.fetch("relay_environment", {}))
end

def generator_arguments_for(cell, has_flag)
  (has_flag ? ["--transport", cell.fetch("transport")] : []) + cell.fetch("generator_arguments", [])
end

# What the relay's TLS listener selects in ALPN for three offers, saved as alpn_probe.txt.
def alpn_probe(dir)
  address = "#{TARGET}:#{RELAY_PORT}"
  text = +""
  answers = {"h2,http/1.1" => "offered_both", "http/1.1" => "offered_http1", "h2" => "offered_h2"}.to_h do |offer, key|
    command = "echo | timeout 10 openssl s_client -connect #{address} -tls1_3 -alpn #{offer} -CAfile #{CONFIG.fetch("ca_file")} 2>&1"
    out = Open3.capture2e("bash", "-c", command).first
    text << "$ #{command}\n" << out.lines.grep(/CONNECTED|Protocol|ALPN|Cipher|Verif|error|errno/i).join << "\n"
    [key, Ac11Measures.parse_alpn_probe(out)]
  end
  File.write(File.join(dir, "alpn_probe.txt"), text)
  answers
end

def generator_reports(dir)
  Dir[File.join(dir, "relay_load.g*.jsonl")].sort.map do |path|
    lines = File.readlines(path).map { |line| JSON.parse(line) rescue nil }.compact
    Ac11Measures.generator_reported_transport(lines)
  end
end

# Whether the phase met the relay's heap ceiling, the kernel's out of memory killer or the
# MemAvailable floor (Ac11Measures.memory_end), each recorded apart in steps.json "memory_end" and
# kernel_log.txt. A target that no longer answers (pair 1's after-h2 ramp in ac11-202612050815) gives
# a nil kernel log, recorded as kernel_log_read false.
def add_memory_end(record, dir)
  started = (JSON.parse(File.read(File.join(dir, "relay_start.json")))["at"] rescue nil)
  since = started ? "--since @#{Time.parse(started).to_i - 5}" : "-b"
  kernel_log = (on_target("journalctl -k #{since} -o short-iso --no-pager 2>&1 | grep -iE 'out of memory|oom|killed process' ; true") rescue nil)
  File.write(File.join(dir, "kernel_log.txt"), kernel_log || "target unreachable\n")
  journal = File.exist?(File.join(dir, "relay_journal.txt")) ? File.read(File.join(dir, "relay_journal.txt")) : ""
  accounting = File.exist?(File.join(dir, "relay_accounting.txt")) ? File.read(File.join(dir, "relay_accounting.txt")) : ""
  memory_end = Ac11Measures.memory_end(unit_journal: journal, kernel_log: kernel_log, accounting: accounting, pid: record.fetch("relay_pid"),
                                       memory_floor: record["memory_floor"], relay_alive: record["relay_alive_at_end"])
  record["memory_end"] = memory_end
  (record["phase_fail_reasons"] ||= []) << "relay stopped at its heap ceiling (server.gc_max_heap_mib)" if memory_end["heap_ceiling_abort"]
  (record["phase_fail_reasons"] ||= []) << "relay killed by the kernel's out of memory killer" if memory_end["oom_kill"]
end

# The relay's collections for its pid from the journal, per step.
def add_gc_figures(record, dir)
  text = on_target("journalctl -u #{UNIT} _PID=#{record.fetch("relay_pid")} -o short-unix --no-pager 2>&1")
  File.write(File.join(dir, "relay_gc_journal.txt"), text)
  list_of_events = Ac11Measures.parse_gc_journal(text)
  File.open(File.join(dir, "gc_events.tsv"), "w") do |file|
    file.puts "unix_s\tcollection\tpause_ms\tmarking_ms\theap_kib\tfreed_bytes"
    list_of_events.each { |event| file.puts [event["unix_s"], event["collection"], event["pause_ms"], event["marking_ms"], event["heap_kib"], event["freed_bytes"]].join("\t") }
  end
  lines = File.readlines(File.join(dir, "relay_load.jsonl")).map { |line| JSON.parse(line) rescue nil }.compact.select { |line| line.key?("games") }
  record["steps"].each_with_index do |step, index|
    line = lines[index] or next
    step.merge!(Ac11Measures.gc_figures(list_of_events, line.fetch("measured_from_unix_s"), line.fetch("measured_to_unix_s")))
  end
  record["gc"] = {"collections_in_phase" => list_of_events.size, "journal_suppressed_lines" => text.scan(/Suppressed (\d+) messages/).flatten.sum(&:to_i),
                  "pause_max_ms" => list_of_events.map { |event| event["pause_ms"] }.max, "missing" => IS_COLLECTING_GC && list_of_events.empty?}
end

# The relay build a cell runs on: nil (the one bin/game_relay) unless the session built several.
def relay_build_for(cell)
  return nil unless RELAY_BUILDS
  RELAY_BUILDS.fetch(cell.fetch("kit")) { raise "cell #{cell["label"]}: kit #{cell["kit"].inspect} is not one of #{RELAY_BUILDS.keys.join(", ")}" }
end

# The options of one phase of CELL: the relay's environment (with the collector record at
# RECORD_PATH when set), the generator's transport, the ALPN check after start, and the figures
# added after the phase (transport check, the GC journal, the collector record).
def phase_options(cell, has_flag, record_path = nil)
  transport = cell.fetch("transport")
  probe = nil
  after_start = lambda do |dir|
    tls_proof(dir)
    probe = alpn_probe(dir)
    asked_answer = probe.dig(transport == "h2" ? "offered_h2" : "offered_http1", "alpn")
    unless Ac11Measures.alpn_serves?(transport, asked_answer)
      stop_relay(dir)
      raise TransportUnavailable, "the relay answered ALPN #{asked_answer.inspect} to an offer of #{transport == "h2" ? "h2" : "http/1.1"} alone"
    end
  end
  annotate = lambda do |record, dir|
    reports = generator_reports(dir)
    asked_answer = probe.dig(transport == "h2" ? "offered_h2" : "offered_http1", "alpn")
    check = Ac11Measures.transport_check(transport, asked_answer, reports, IS_REPORT_REQUIRED)
    record["transport"] = {"asked" => transport, "generator_flag_passed" => has_flag, "alpn" => probe,
                           "generator_reported" => reports}.merge(check)
    (record["phase_fail_reasons"] ||= []).concat(check["fail_reasons"])
    add_gc_figures(record, dir) if IS_COLLECTING_GC
    add_memory_end(record, dir)
    if record_path
      run!(*SCP, "root@#{TARGET}:#{record_path}", File.join(dir, "collector.jsonl")) rescue (record["phase_fail_reasons"] ||= []) << "no collector record"
    end
  end
  environment = relay_environment_for(cell)
  environment = environment.merge("RELAY_COLLECTOR_RECORD" => record_path) if record_path
  {relay_environment: environment, generator_arguments: generator_arguments_for(cell, has_flag),
   after_start: after_start, annotate: annotate, relay_build: relay_build_for(cell)}
end

# Every cell at each fixed count, fixed_repeats times, alternating cells (see the header).
def run_fixed_cells(has_flag, summary)
  CONFIG.fetch("fixed_repeats", 1).times do |repeat|
    CONFIG.fetch("fixed_games").each do |games|
      LIST_OF_CELLS.each do |cell|
        result = summary["transports"][cell.fetch("label")]
        name = "#{cell["label"]}/#{games}games-r#{repeat + 1}"
        record_path = IS_RECORDING_COLLECTOR ? "/var/lib/amber-bench/collector-#{name.tr("/", "-")}.jsonl" : nil
        begin
          record = phase(name, [games] * CONFIG.fetch("fixed_steps"), CONFIG.fetch("fixed_step_seconds"), CONFIG.fetch("fixed_warmup_seconds"),
                         **phase_options(cell, has_flag, record_path))
          (result["phases"] ||= []) << {"phase" => name, "passed" => record["passed"], "gc" => record["gc"],
                                         "delivery_p99_ms" => record["steps"].map { |step| step["delivery_p99_ms"] }}
        rescue => e
          (result["phase_errors"] ||= []) << "#{name}: #{e.class}: #{e.message[0, 1000]}"
          log "#{name}: ERROR #{e.message[0, 1000]}"
          on_target("systemctl stop #{UNIT} 2>/dev/null; true") rescue nil
        end
      end
    end
  end
end

# One cell's ramp and holds (AC5's rule: hold the largest count the ramp passed, one step lower
# each time a hold fails, up to hold_attempts holds).
def run_cell(cell, has_flag, result)
  label = cell.fetch("label")
  options = phase_options(cell, has_flag)
  ramp = phase("#{label}/ramp", CONFIG.fetch("ramp_steps"), CONFIG.fetch("step_seconds"), CONFIG.fetch("warmup_seconds"), **options)
  ramp["wire"] = wire_figures(File.join(OUT, label, "ramp"), ramp)
  result["ramp"] = ramp
  passing = ramp["steps"].take_while { |step| step["passed"] }.map { |step| step["games"] }
  result["ramp_limited_by_generator"] = ramp.dig("generator_verdict", "reason").to_s.end_with?("generator_cpu") || ramp["steps"].any? { |step| step["excluded"] }
  candidates = CONFIG.fetch("ramp_steps").select { |games| games <= (passing.last || 0) }.reverse
  candidates = [CONFIG.fetch("ramp_steps").first] if candidates.empty?
  result["holds"] = []
  candidates.first(CONFIG.fetch("hold_attempts")).each_with_index do |games, attempt|
    hold = phase("#{label}/hold-#{attempt + 1}-#{games}games", [games] * CONFIG.fetch("hold_steps"), CONFIG.fetch("hold_step_seconds"),
                 CONFIG.fetch("hold_warmup_seconds"), **options)
    hold["wire"] = wire_figures(File.join(OUT, hold["phase"]), hold)
    result["holds"] << hold
    next unless hold["passed"]
    result["ceiling_games"] = games
    result["ceiling_players"] = games * PHONES_PER_GAME
    break
  end
end

def print_plan
  puts "pair #{CONFIG["pair"]}: cells in order #{LIST_OF_CELLS.map { |cell| cell["label"] }.join(" then ")}"
  if CONFIG["fixed_games"]
    puts "  collector session: #{CONFIG.fetch("fixed_repeats", 1)} repeat(s) x counts #{CONFIG["fixed_games"].join(",")} games x cells, " \
         "each a fresh relay, #{CONFIG["fixed_steps"]} x #{CONFIG["fixed_step_seconds"]} s after #{CONFIG["fixed_warmup_seconds"]} s warmup; collector record #{IS_RECORDING_COLLECTOR ? "on" : "off"}"
    CONFIG.fetch("fixed_repeats", 1).times do |repeat|
      CONFIG["fixed_games"].each do |games|
        LIST_OF_CELLS.each do |cell|
          build = relay_build_for(cell)
          puts "    #{cell["label"]}/#{games}games-r#{repeat + 1}: #{build ? build["binary"] : "game_relay"} " \
               "#{CONFIG.fetch("relay_environment").merge(relay_environment_for(cell)).map { |name, value| "#{name}=#{value}" }.join(" ")}"
        end
      end
    end
    phases = CONFIG.fetch("fixed_repeats", 1) * CONFIG["fixed_games"].size * LIST_OF_CELLS.size
    puts "  #{phases} phases, about #{(phases * Ac11Measures.fixed_phase_seconds(CONFIG) / 60.0).round} min"
    return
  end
  LIST_OF_CELLS.each_with_index do |cell, position|
    puts "  #{position + 1}. #{cell["label"]} (transport #{cell["transport"]}), worst case #{(Ac11Measures.worst_case_seconds(CONFIG) / 60.0).round(1)} min"
    puts "     relay environment: #{CONFIG.fetch("relay_environment").merge(relay_environment_for(cell)).map { |name, value| "#{name}=#{value}" }.join(" ")}"
    puts "     ramp: fresh relay, #{CONFIG["ramp_steps"].join(",")} games, #{CONFIG["step_seconds"]} s each after #{CONFIG["warmup_seconds"]} s warmup"
    puts "     hold: fresh relay per attempt, #{CONFIG["hold_steps"]} x #{CONFIG["hold_step_seconds"]} s at the largest passing count, " \
         "stepping down on failure, up to #{CONFIG["hold_attempts"]} attempts"
    puts "     ramp generator processes (#{GENERATOR_PROCESSES}), assuming relay_load has --transport:"
    GENERATOR_PROCESSES.times do |index|
      steps = CONFIG["ramp_steps"].map { |games| games / GENERATOR_PROCESSES + (index < games % GENERATOR_PROCESSES ? 1 : 0) }
      command = generator_command(steps, CONFIG["step_seconds"], CONFIG["warmup_seconds"], "#{OUT}/#{cell["label"]}/ramp/relay_load.g#{index}.jsonl",
                                  generator_arguments_for(cell, true)) + ["--game-offset", (index * 1_000_000).to_s]
      puts "       #{command.join(" ")}"
    end
  end
  puts "  pass rule per minute: p99 <= #{CONFIG["p99_limit_ms"]} ms; 0 lost, undelivered, gone, rejoins, refused; every game running; " \
       "MemAvailable >= #{CONFIG["memory_floor_kb"]} KiB; minutes with the load generator over #{(LOADGEN_BUSY_LIMIT * 100).round}% busy excluded"
  puts "  transport proof per phase: openssl s_client -tls1_3 -alpn h2,http/1.1 | http/1.1 | h2; generator report field " \
       "(#{Ac11Measures::REPORT_KEYS.join(", ")}) #{IS_REPORT_REQUIRED ? "required" : "recorded when present"}"
  puts "  GC statistics: #{IS_COLLECTING_GC ? "GC_PRINT_STATS=1 on the relay, journal per phase" : "off"}"
end

if ARGV.include?("--plan-only")
  print_plan
  exit 0
end

FileUtils.mkdir_p(OUT)
File.write(File.join(OUT, "environment-pair#{CONFIG["pair"]}.json"), JSON.pretty_generate(CONFIG.fetch("environment").merge("run_config" => CONFIG.reject { |key, _| %w[environment target_private].include?(key) })))
has_flag = generator_has_transport_flag?
summary = {"pair" => CONFIG["pair"], "p99_limit_ms" => CONFIG["p99_limit_ms"], "memory_floor_kb" => MEMORY_FLOOR_KB,
           "transport_order" => LIST_OF_CELLS.map { |cell| cell["label"] }, "generator_has_transport_flag" => has_flag, "transports" => {}}
log "transport cells in order: #{summary["transport_order"].join(", ")}; relay_load --transport #{has_flag ? "present" : "absent"}"
begin
  if CONFIG["fixed_games"]
    LIST_OF_CELLS.each_with_index do |cell, position|
      summary["transports"][cell["label"]] = {"label" => cell["label"], "transport" => cell["transport"], "kit" => cell["kit"], "position" => position + 1,
                                              "relay_environment" => relay_environment_for(cell), "generator_arguments" => generator_arguments_for(cell, has_flag)}
    end
    run_fixed_cells(has_flag, summary)
    raise StopIteration
  end
  LIST_OF_CELLS.each_with_index do |cell, position|
    result = {"label" => cell.fetch("label"), "transport" => cell.fetch("transport"), "position" => position + 1,
              "relay_environment" => relay_environment_for(cell), "generator_arguments" => generator_arguments_for(cell, has_flag)}
    summary["transports"][cell["label"]] = result
    # Without the flag the generator is AC5's, which speaks HTTP/1.1 only.
    unless has_flag || cell["transport"] == "h1"
      result["transport_unavailable"] = "relay_load has no --transport flag"
      log "#{cell["label"]}: transport unavailable (#{result["transport_unavailable"]})"
      next
    end
    begin
      run_cell(cell, has_flag, result)
    rescue TransportUnavailable => e
      result["transport_unavailable"] = e.message
      log "#{cell["label"]}: transport unavailable (#{e.message})"
    rescue => e
      result["error"] = "#{e.class}: #{e.message}"
      log "#{cell["label"]}: ERROR #{result["error"][0, 2000]}"
    end
    log "#{cell["label"]}: ceiling #{result["ceiling_players"] || "none"} players"
  end
rescue StopIteration
ensure
  on_target("systemctl stop #{UNIT} 2>/dev/null; true") rescue nil
  errors = summary["transports"].values.map { |result| result["error"] }.compact
  summary["error"] = errors.join("; ") unless errors.empty?
  File.write(File.join(OUT, "summary-pair#{CONFIG["pair"]}.json"), JSON.pretty_generate(summary))
  log "pair done: #{summary["transports"].map { |label, result| "#{label} #{result["ceiling_players"] || (result["transport_unavailable"] ? "unavailable" : "none")}" }.join(", ")}"
end
exit(summary["error"] ? 1 : 0)
