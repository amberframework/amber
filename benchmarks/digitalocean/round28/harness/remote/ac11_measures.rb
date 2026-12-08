# AC11. The measures AC11 adds to AC5's game cells, as plain functions with no machine access, so
# the laptop check (test/check_ac11_analysis.rb) runs them on hand-made input:
#   - the order of a pair's transport cells (alternating which goes first),
#   - the transport openssl's ALPN probe and the generator's report say was negotiated,
#   - the relay's Boehm collections from its GC_PRINT_STATS journal, per measured minute,
#   - the load generator's steal in each measured minute, and what a disturbed minute does to a hold.
require "json"

module Ac11Measures
  extend self

  TRANSPORTS = %w[h1 h2]

  # The pair's cells in the order it runs them: pair 1 as the cells file lists them, pair 2 starting
  # from the second, and so on, so with two cells each transport goes first on every other pair.
  def transport_order(list_of_cells, pair)
    shift = (pair - 1) % list_of_cells.size
    list_of_cells.rotate(shift)
  end

  # "h1", "h2" or nil from the ways a tool names an HTTP version or an ALPN protocol.
  def normalize_transport(value)
    case value.to_s.strip.downcase
    when "h2", "http/2", "http/2.0", "http2", "2", "2.0" then "h2"
    when "h1", "http/1.1", "http/1", "http1.1", "http1", "1.1" then "h1"
    end
  end

  # What openssl s_client printed about ALPN: the protocol the server selected, or nil when it
  # selected none (a server without ALPN, which then speaks HTTP/1.1). Also the TLS version.
  def parse_alpn_probe(text)
    protocol = text[/^ALPN protocol: (\S+)/, 1]
    version = text[/^\s*Protocol\s*(?:version)?\s*:\s*(TLSv[\d.]+)/, 1] || text[/New, (TLSv[\d.]+),/, 1]
    {"alpn" => protocol, "tls_version" => version, "connected" => text.include?("CONNECTED") || text.include?("CONNECTION ESTABLISHED")}
  end

  # Whether the server's ALPN answer serves TRANSPORT: h2 needs "h2"; h1 accepts "http/1.1" or no
  # ALPN at all (HTTP/1.1 is what a TLS server without ALPN speaks).
  def alpn_serves?(transport, alpn)
    transport == "h2" ? alpn == "h2" : (alpn.nil? || alpn == "http/1.1")
  end

  REPORT_KEYS = %w[transport negotiated_transport transport_negotiated http_version alpn alpn_protocol protocol]

  # The transport the generator says it used, from one process's report lines (its settings line
  # first, then its step lines): the first of REPORT_KEYS found, as {"key", "value", "transport"}.
  def generator_reported_transport(list_of_lines)
    list_of_lines.each do |line|
      REPORT_KEYS.each do |key|
        next unless line.key?(key)
        value = line[key]
        value = value.values.first if value.is_a?(Hash) && value.size == 1
        return {"key" => key, "value" => value, "transport" => normalize_transport(value.is_a?(Array) ? value.uniq.join : value)}
      end
    end
    nil
  end

  # Checks one phase's transport against what was asked. Returns {"verified", "fail_reasons",
  # "notes"}: a process that reports another transport fails the phase; a process that reports none
  # fails it only when the report is required (a generator without the field cannot prove it).
  def transport_check(asked, alpn_offered_asked, list_of_reports, has_required_report)
    fail_reasons = []
    notes = []
    alpn_ok = alpn_serves?(asked, alpn_offered_asked)
    fail_reasons << "ALPN probe offering only #{asked == "h2" ? "h2" : "http/1.1"} got #{alpn_offered_asked.inspect}" unless alpn_ok
    list_of_reports.each_with_index do |report, index|
      if report.nil? || report["transport"].nil?
        message = "generator g#{index} did not report its transport#{report ? " (#{report["key"]}: #{report["value"].inspect})" : ""}"
        has_required_report ? fail_reasons << message : notes << message
      elsif report["transport"] != asked
        fail_reasons << "generator g#{index} negotiated #{report["transport"]}, asked #{asked}"
      end
    end
    reported = list_of_reports.compact.map { |report| report["transport"] }
    verified = alpn_ok && !list_of_reports.empty? && reported.size == list_of_reports.size && reported.all?(asked)
    {"verified" => verified, "fail_reasons" => fail_reasons, "notes" => notes}
  end

  # Boehm GC_PRINT_STATS lines from `journalctl -o short-unix` ("<unix seconds> <host> <ident>[<pid>]:
  # <message>"), one event per collection, stamped when the collection finished:
  #   --> Marking for collection #N after B allocated bytes
  #   GC #N freed B bytes, heap H KiB (...)
  #   World-stopped marking took A ms B ns (...)
  #   Complete collection took A ms B ns        <- the world-stopped pause (Boehm without
  #                                                incremental mode stops the world for all of it)
  def parse_gc_journal(text)
    list_of_events = []
    current = nil
    text.each_line do |line|
      stamp, message = line.split(/:\s/, 2).then { |head, rest| [head.to_s[/\A(\d+\.\d+)\s/, 1], rest.to_s] }
      next unless stamp
      if (number = message[/--> Marking for collection #(\d+)/, 1])
        current = {"collection" => number.to_i}
      elsif current && (heap = message[/GC #\d+ freed (-?\d+) bytes, heap (\d+) KiB/, 2])
        current["freed_bytes"] = message[/freed (-?\d+) bytes/, 1].to_i
        current["heap_kib"] = heap.to_i
      elsif current && (match = message.match(/World-stopped marking took (\d+) ms (\d+) ns/))
        current["marking_ms"] = (match[1].to_i + match[2].to_i / 1_000_000.0).round(3)
      elsif current && (match = message.match(/Complete collection took (\d+) ms (\d+) ns/))
        current["pause_ms"] = (match[1].to_i + match[2].to_i / 1_000_000.0).round(3)
        current["unix_s"] = stamp.to_f
        list_of_events << current
        current = nil
      end
    end
    list_of_events
  end

  # How a phase met the target's memory, three causes recorded apart (any may be true together):
  #   heap_ceiling_abort  the relay stopped itself at server.gc_max_heap_mib: its own journal lines
  #                       ("<ident>[PID]: ...") carry Crystal's GC.oom message ("Out of memory: failed
  #                       to allocate N bytes", then exit 1), or Boehm's "GC Warning: Out of Memory!"
  #                       with the relay gone and no kernel kill
  #   oom_kill            the kernel's out of memory killer took the relay: the unit's Result is
  #                       oom-kill, or the kernel log names PID ("Killed process PID", "pid=PID,")
  #   memory_floor        the harness stopped the generator on the target's MemAvailable floor
  # UNIT_JOURNAL is the unit's journal (every start of the unit; only PID's lines count), KERNEL_LOG
  # `journalctl -k` since the relay started (nil when the target could not be read), ACCOUNTING
  # `systemctl show` key=value lines. "memory_stop" names the first cause in that order, or nil.
  def memory_end(unit_journal:, kernel_log:, accounting:, pid:, memory_floor:, relay_alive:)
    relay_lines = unit_journal.to_s.lines.select { |line| line.include?("[#{pid}]: ") }
    failed_allocation = relay_lines.grep(/Out of memory: failed to allocate/)
    heap_warnings = relay_lines.grep(/GC Warning: Out of Memory!/)
    fields = accounting.to_s.lines.map { |line| line.chomp.split("=", 2) }.select { |pair| pair.size == 2 }.to_h
    kernel_kills = kernel_log.to_s.lines.select do |line|
      line.match?(/Killed process #{pid}\b/) || (line.include?("oom-kill") && line.match?(/\bpid=#{pid}\b/))
    end
    is_oom_killed = fields["Result"] == "oom-kill" || !kernel_kills.empty?
    is_heap_ceiling = !failed_allocation.empty? || (!heap_warnings.empty? && !relay_alive && !is_oom_killed)
    is_memory_floor = !memory_floor.nil?
    cause = if is_heap_ceiling then "heap_ceiling_abort"
            elsif is_oom_killed then "oom_kill"
            elsif is_memory_floor then "memory_floor"
            end
    {"heap_ceiling_abort" => is_heap_ceiling, "oom_kill" => is_oom_killed, "memory_floor" => is_memory_floor,
     "memory_stop" => cause, "relay_alive_at_end" => relay_alive, "unit_result" => fields["Result"],
     "exec_main_code" => fields["ExecMainCode"], "exec_main_status" => fields["ExecMainStatus"],
     "heap_warning_lines" => heap_warnings.size, "kernel_log_read" => !kernel_log.nil?,
     "evidence" => (failed_allocation.first(2) + heap_warnings.first(2) + kernel_kills.first(3)).map(&:strip)}
  end

  # Nearest-rank percentile (the value at rank ceil(q * n)).
  def percentile(list_of_values, quantile)
    sorted = list_of_values.compact.sort
    return nil if sorted.empty?
    sorted[[(quantile * sorted.size).ceil, 1].max - 1]
  end

  # The collections that finished inside [FROM, TO]: count, pause p50/p99/max/total, the share of
  # the window spent stopped, and the largest heap.
  def gc_figures(list_of_events, from, to)
    window = list_of_events.select { |event| event["unix_s"] >= from && event["unix_s"] <= to }
    pauses = window.map { |event| event["pause_ms"] }
    seconds = to - from
    {"gc_collections" => window.size,
     "gc_collections_per_s" => seconds.positive? ? (window.size / seconds).round(3) : nil,
     "gc_pause_p50_ms" => percentile(pauses, 0.50), "gc_pause_p99_ms" => percentile(pauses, 0.99),
     "gc_pause_max_ms" => pauses.max, "gc_pause_total_ms" => pauses.sum.round(3),
     "gc_stopped_share" => seconds.positive? ? (pauses.sum / 1000.0 / seconds).round(5) : nil,
     "gc_heap_kib_max" => window.map { |event| event["heap_kib"] }.compact.max}
  end

  # A minute whose load generator lost more than this share of its CPU time (all vCPUs, idle time
  # included) to other tenants is disturbed. Session h2f6-202612080154, 214 measured minutes: every
  # hold minute before a noisy neighbor arrived read 0.14% or less. The neighbor's first minutes read
  # 0.87% (pair 1 after-h2, the hold that failed at p99 50.1 ms against 50), then 2.3% rising to 21%;
  # on pair 3 0.35%, then 2.5% to 10%. 0.5% is over three times the worst quiet hold minute and below the
  # first minute that decided a hold. At the generator's 13% busy it is about 4% of the CPU it uses.
  LOADGEN_STEAL_LIMIT = 0.005
  # A stretch after the last reported minute (a generator that was stopped) counts from this length.
  SHORTEST_PARTIAL_MINUTE_SECONDS = 10

  # The load generator's steal in every minute of the phase saved in DIR, from its own /proc/stat
  # samples (loadgen_proc_stat.tsv): {"limit", "minutes" => [{"minute", "steal_share", "disturbed"}],
  # "disturbed_minutes" => [numbers], "stopping_minute_disturbed"}. Minutes come from every generator
  # process's report: the minute that stops a hold is often reported by one process only, so the
  # merged report (relay_load.jsonl) lacks it. A phase that ended inside a minute nobody reported gets
  # that stretch as a "partial" minute. A minute without samples is disturbed: nothing shows it was quiet.
  def loadgen_steal(dir, limit, expected_minutes)
    samples = File.readlines(File.join(dir, "loadgen_proc_stat.tsv")).drop(1).map { |line| line.split("\t").map(&:to_f) }.select { |row| row.size == 9 }
    list_of_reports = Dir[File.join(dir, "relay_load.g*.jsonl")].sort.map do |path|
      File.readlines(path).map { |line| JSON.parse(line) rescue nil }.compact.select { |line| line.key?("games") }
    end
    windows = (0...list_of_reports.map(&:size).max.to_i).map do |index|
      lines = list_of_reports.map { |report| report[index] }.compact
      [lines.map { |line| line.fetch("measured_from_unix_s") }.min, lines.map { |line| line.fetch("measured_to_unix_s") }.max, false]
    end
    if windows.size < expected_minutes && !samples.empty?
      from = windows.empty? ? samples.first[0] : windows.last[1]
      windows << [from, samples.last[0], true] if samples.last[0] - from >= SHORTEST_PARTIAL_MINUTE_SECONDS
    end
    minutes = windows.each_with_index.map do |(from, to, is_partial), index|
      share = steal_share(samples, from, to)
      {"minute" => index + 1, "steal_share" => share, "disturbed" => share.nil? || share > limit}.merge(is_partial ? {"partial" => true} : {})
    end
    {"limit" => limit, "minutes" => minutes, "disturbed_minutes" => minutes.select { |minute| minute["disturbed"] }.map { |minute| minute["minute"] },
     "stopping_minute_disturbed" => list_of_reports.map(&:size).min.to_i < expected_minutes && !minutes.empty? && minutes.last["disturbed"]}
  end

  # Steal's share of all CPU time between the /proc/stat samples nearest FROM and TO (rows of unix_s,
  # user, nice, system, idle, iowait, irq, softirq, steal), or nil when they do not cover the stretch.
  def steal_share(samples, from, to)
    first, last = [from, to].map { |time| samples.min_by { |row| (row[0] - time).abs } }
    return nil if first.nil? || (first[0] - from).abs > 5 || (last[0] - to).abs > 5
    spent = last.zip(first).map { |later, earlier| later - earlier }.drop(1)
    spent.sum.positive? ? (spent.last / spent.sum).round(5) : nil
  end

  def disturbed?(record)
    !record.fetch("loadgen_steal").fetch("disturbed_minutes").empty?
  end

  # What a hold decides about its player count: "undecided" with any disturbed minute, whether its
  # minutes passed or not; else "held" or "failed". A hold recorded before the rule keeps its verdict.
  def hold_verdict(record)
    return "undecided" if record["loadgen_steal"] && disturbed?(record)
    record["passed"] ? "held" : "failed"
  end

  # "none", or each disturbed minute with its steal: "4 (0.9%), 5 (12.4%)".
  def describe_disturbed_minutes(steal)
    return "not recorded" unless steal
    disturbed = steal["minutes"].select { |minute| minute["disturbed"] }
    return "none" if disturbed.empty?
    disturbed.map { |minute| "#{minute["minute"]} (#{minute["steal_share"] ? "#{(minute["steal_share"] * 100).round(1)}%" : "no samples"})" }.join(", ")
  end

  # Seconds of each kind of phase running every step, with its relay start and settle.
  def phase_seconds(config, warmup_seconds, steps, step_seconds)
    15 + config.fetch("settle_seconds") + 10 + warmup_seconds + steps * (step_seconds + 3)
  end

  def ramp_seconds(config)
    steps = config.fetch("ramp_steps").size
    phase_seconds(config, steps * config.fetch("warmup_seconds"), steps, config.fetch("step_seconds"))
  end

  def hold_seconds(config)
    phase_seconds(config, config.fetch("hold_warmup_seconds"), config.fetch("hold_steps"), config.fetch("hold_step_seconds"))
  end

  # 0 when the cells file asks for no equal-load phase.
  def equal_load_seconds(config)
    return 0 unless config["equal_load_games"]
    phase_seconds(config, config.fetch("equal_load_warmup_seconds"), config.fetch("equal_load_steps"), config.fetch("equal_load_step_seconds"))
  end

  # The worst case seconds one transport cell takes on a pair without repeats: the equal-load phase,
  # the ramp running every step and every hold attempt running all its minutes.
  def worst_case_seconds(config)
    equal_load_seconds(config) + ramp_seconds(config) + config.fetch("hold_attempts") * hold_seconds(config)
  end

  # What a cell usually takes after its equal-load phase (a ramp and about one full hold: 31 min a
  # cell in h2f6-202612080154), kept free for each cell still to run before a repeat may start.
  def usual_cell_seconds(config)
    ramp_seconds(config) + hold_seconds(config)
  end

  # A collector session's phases (fixed_games, see run_ac11_cells.rb) and their seconds, as a hold's.
  def fixed_phase_count(config)
    config.fetch("fixed_repeats", 1) * config.fetch("fixed_games").size * config.fetch("transport_cells").size
  end

  def fixed_phase_seconds(config)
    15 + config.fetch("settle_seconds") + 10 + config.fetch("fixed_warmup_seconds") + config.fetch("fixed_steps") * (config.fetch("fixed_step_seconds") + 3)
  end
end
