# AC11. The measures AC11 adds to AC5's game cells, as plain functions with no machine access, so
# the laptop check (test/check_ac11_analysis.rb) runs them on hand-made input:
#   - the order of a pair's transport cells (alternating which goes first),
#   - the transport openssl's ALPN probe and the generator's report say was negotiated,
#   - the relay's Boehm collections from its GC_PRINT_STATS journal, per measured minute.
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

  # The worst case seconds one transport cell takes on a pair: the ramp running every step and
  # every hold attempt running all its minutes, with each phase's relay start and settle.
  def worst_case_seconds(config)
    per_phase = 15 + config.fetch("settle_seconds") + 10
    steps = config.fetch("ramp_steps").size
    ramp = per_phase + steps * (config.fetch("warmup_seconds") + config.fetch("step_seconds") + 3)
    hold = per_phase + config.fetch("hold_warmup_seconds") + config.fetch("hold_steps") * (config.fetch("hold_step_seconds") + 3)
    ramp + config.fetch("hold_attempts") * hold
  end

  # A collector session's phases (fixed_games, see run_ac11_cells.rb) and their seconds, as a hold's.
  def fixed_phase_count(config)
    config.fetch("fixed_repeats", 1) * config.fetch("fixed_games").size * config.fetch("transport_cells").size
  end

  def fixed_phase_seconds(config)
    15 + config.fetch("settle_seconds") + 10 + config.fetch("fixed_warmup_seconds") + config.fetch("fixed_steps") * (config.fetch("fixed_step_seconds") + 3)
  end
end
