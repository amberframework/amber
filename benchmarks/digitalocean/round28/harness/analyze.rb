#!/usr/bin/ruby
# Reads one session's run directories, checks that every PLAN section 4 file exists for every run,
# applies the recorded exclusion rules, and writes summary.json plus a markdown table.
#   /usr/bin/ruby analyze.rb ../AC1/<session id> [--compare-round27 ../../../results/schema_contract_r27_cloud_raw]
# Besides the throughput cells it summarizes AC1's cell kinds: the cost of TLS against the
# matching T0 cell, the TLS parameters read from captured ServerHello messages, memory per held
# idle connection, the 30-minute soak's memory over time, and server start time and memory.
require "json"
require "time"

CARD_DIR = File.expand_path(ARGV.fetch(0))
ROUND28 = File.expand_path("..", __dir__)
# summary.json names the card folder relative to round28/, so a rerun on any machine writes the same bytes.
CARD_DIR_RELATIVE = CARD_DIR.start_with?("#{ROUND28}/") ? CARD_DIR.delete_prefix("#{ROUND28}/") : File.basename(CARD_DIR)
compare_index = ARGV.index("--compare-round27")
ROUND27_RAW = compare_index ? File.expand_path(ARGV.fetch(compare_index + 1)) : nil

RUN_FILES = %w[load.json cpu.json proc_stat.tsv smaps.tsv gc.tsv sockstat.tsv slab.txt per_connection.json alloc.json
               wire.json sample.pcap environment.json loadgen_proc_stat.tsv].freeze
HANDSHAKE_FILES = %w[handshake/load.json handshake/cpu.json].freeze
IDLE_FILES = %w[idle.json snapshots.json smaps.tsv proc_stat.tsv sockstat.tsv slab.txt environment.json holder.status].freeze
# holder.log holds only the holder's error output, so an empty one is the normal case.
IDLE_OPTIONAL_FILES = %w[holder.log].freeze
PROFILE_FILES = %w[perf.svg perf.folded perf.txt.gz load.json].freeze
# archive_pcaps.rb writes the manifest in the card folder (AC0/, AC1/), with paths relative to it;
# a session folder sits one level below.
PCAP_MANIFEST = [CARD_DIR, File.dirname(CARD_DIR)].map { |dir| File.join(dir, "pcap_manifest.sha256") }.find { |file| File.exist?(file) } || File.join(CARD_DIR, "pcap_manifest.sha256")
PCAP_MANIFEST_ROOT = File.dirname(PCAP_MANIFEST)
ARCHIVED_PCAPS = File.exist?(PCAP_MANIFEST) ? File.readlines(PCAP_MANIFEST, chomp: true).map { |line| line.split("  ", 2)[1] }.compact.to_h { |relative| [relative, true] } : {}
STEAL_LIMIT_PERCENT = 10.0
STEAL_LIMIT_SECONDS = 5
LOADGEN_CPU_LIMIT_PERCENT = 70.0
TLS_VERSIONS = {0x0304 => "TLS 1.3", 0x0303 => "TLS 1.2"}.freeze
TLS_CIPHERS = {0x1301 => "TLS_AES_128_GCM_SHA256", 0x1302 => "TLS_AES_256_GCM_SHA384", 0x1303 => "TLS_CHACHA20_POLY1305_SHA256"}.freeze
TLS_GROUPS = {0x001d => "X25519", 0x0017 => "secp256r1", 0x0018 => "secp384r1", 0x11ec => "X25519MLKEM768"}.freeze

def median(values)
  sorted = values.compact.sort
  return nil if sorted.empty?
  mid = sorted.size / 2
  sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
end

# Per-second busy and steal percentages from cumulative /proc/stat rows.
def cpu_percentages(path)
  rows = File.readlines(path).drop(1).map { |line| line.split("\t").map(&:to_f) }
  rows.each_cons(2).map do |before, after|
    deltas = (1..8).map { |i| after[i] - before[i] }
    total = deltas.sum
    next nil if total <= 0
    idle = deltas[3] + deltas[4]
    {"time" => after[0], "busy" => 100.0 * (total - idle) / total, "steal" => 100.0 * deltas[7] / total}
  end.compact
end

# Split-generator runs (Seth's load-generator cost comparison): each extra generator's CPU from
# generators/gen<i>/, its share of connections and requests per second, and the load window
# (from the shared start second for the measured seconds) in which the target's CPU is read.
def generator_records(run_dir, measured_seconds)
  Dir[File.join(run_dir, "generators", "gen*")].sort.map do |dir|
    info = File.exist?(File.join(dir, "generator.json")) ? read_json(File.join(dir, "generator.json")) : {}
    start = info["start_unix"].to_f
    cpu = File.exist?(File.join(dir, "loadgen_proc_stat.tsv")) ? cpu_percentages(File.join(dir, "loadgen_proc_stat.tsv")) : []
    window = cpu.select { |sample| sample["time"] > start + 1 && sample["time"] <= start + measured_seconds }
    load = File.exist?(File.join(dir, "load.json")) ? read_json(File.join(dir, "load.json")) : {}
    {"generator" => File.basename(dir), "role" => info["role"], "size" => info["size"], "vcpus" => info["vcpus"], "connections" => info["connections"],
     "start_unix" => info["start_unix"], "requests_per_second" => load.dig("summary", "requestsPerSec"),
     "cpu_mean_percent" => window.empty? ? nil : (window.sum { |sample| sample["busy"] } / window.size).round(1),
     "cpu_max_percent" => window.map { |sample| sample["busy"] }.max&.round(1)}
  end
end

def read_json(path)
  JSON.parse(File.read(path))
end

def present?(run_dir, file)
  path = File.join(run_dir, file)
  (File.exist?(path) && File.size(path).positive?) ||
    (file.end_with?(".pcap") && ARCHIVED_PCAPS.key?(path.sub(PCAP_MANIFEST_ROOT + "/", "")))
end

# The random value that marks a ServerHello as a HelloRetryRequest (RFC 8446 section 4.1.3).
HELLO_RETRY_RANDOM = ["cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c"].pack("H*").freeze
SERVER_PORT = 41019

# Splits a reassembled TLS byte stream into records: [content type, record length incl. its
# 5-byte header, end offset]. Stops at a record the capture holds only part of.
def tls_records(stream)
  records = []
  cursor = 0
  while cursor + 5 <= stream.bytesize
    length = stream[cursor + 3, 2].unpack1("n")
    break if cursor + 5 + length > stream.bytesize
    records << [stream.getbyte(cursor), 5 + length, cursor + 5 + length]
    cursor += 5 + length
  end
  records
end

# Reads one ServerHello handshake message body: [version, cipher, group, resumed?, retry?].
def parse_server_hello(body)
  retry_request = body[2, 32] == HELLO_RETRY_RANDOM
  cursor = 2 + 32 # legacy version, random
  session_length = body.getbyte(cursor) || 0
  cursor += 1 + session_length
  cipher = body[cursor, 2]&.unpack1("n")
  cursor += 3 # cipher suite and compression method
  extensions_length = body[cursor, 2]&.unpack1("n").to_i
  cursor += 2
  finish = cursor + extensions_length
  version = nil
  group = nil
  resumed = false
  while cursor + 4 <= [finish, body.bytesize].min
    type, length = body[cursor, 4].unpack("nn")
    value = body[cursor + 4, length] || ""
    version = value.unpack1("n") if type == 0x002b && value.bytesize >= 2
    group = value.unpack1("n") if type == 0x0033 && value.bytesize >= 2
    resumed = true if type == 0x0029
    cursor += 4 + length
  end
  [version, cipher, group, resumed, retry_request]
end

# Reads every TLS connection in a libpcap capture (Ethernet frames, IPv4, TCP) taken on the load
# generator. Captures from AC3 on hold both directions; AC0 and AC1's hold only the server's.
# Each direction of each connection is put back in order by TCP sequence number, then read as TLS
# records. Per connection whose ServerHello the capture holds:
# - the negotiated version, cipher suite and key-exchange group (from the last ServerHello, so a
#   HelloRetryRequest is followed to the group finally used), whether the server resumed a session
#   (pre_shared_key) and whether it sent a HelloRetryRequest;
# - with the client's side captured, the handshake's bytes each way: the ClientHello record; the
#   client's TLS records up to and including its Finished (its first encrypted record); the
#   server's TLS records that arrived before the client's Finished left (ServerHello, change
#   cipher spec, EncryptedExtensions, Certificate, CertificateVerify, Finished); and the same
#   two flights as Ethernet frames on the wire, SYN included (headers counted, so TCP and IP
#   overhead shows; a frame carrying the client's Finished may also carry its first request);
# - over connections whose whole life the capture holds (to the server's FIN), the server's
#   data-carrying segments, payload bytes, and segments that carry only a 5-byte record header.
# A connection whose first captured byte is not the start of a handshake record began before
# the capture and is skipped.
def server_hellos(path, server_port = SERVER_PORT)
  data = File.binread(path)
  return {} if data.bytesize < 24
  little = data[0, 4].unpack1("V") == 0xa1b2c3d4 || data[0, 4].unpack1("V") == 0xa1b23c4d
  fmt32 = little ? "V" : "N"
  link_type = data[20, 4].unpack1(fmt32)
  flows = Hash.new { |hash, key| hash[key] = {"server" => {}, "client" => {}, "server_frames" => [], "client_frames" => []} }
  finished = {} # flows in which the server sent FIN
  offset = 24
  index = 0
  while offset + 16 <= data.bytesize
    captured = data[offset + 8, 4].unpack1(fmt32)
    original = data[offset + 12, 4].unpack1(fmt32)
    frame = data[offset + 16, captured] || ""
    offset += 16 + captured
    index += 1
    ip = case link_type
         when 1 then frame[12, 2] == "\x08\x00".b ? frame[14..-1] : nil
         when 113 then frame[14, 2] == "\x08\x00".b ? frame[16..-1] : nil
         # LINUX_SLL2 ("tcpdump -i any" on newer libpcap): 20-byte header, protocol type first.
         when 276 then frame[0, 2] == "\x08\x00".b ? frame[20..-1] : nil
         end
    next if ip.nil? || ip.bytesize < 20
    tcp = ip[(ip.getbyte(0) & 0x0f) * 4..-1] || ""
    next if tcp.bytesize < 20
    payload = tcp[(tcp.getbyte(12) >> 4) * 4..-1] || ""
    source_port = tcp[0, 2].unpack1("n")
    from_server = source_port == server_port
    flow = from_server ? [ip[16, 4], tcp[2, 2]] : [ip[12, 4], tcp[0, 2]] # the client's address and port
    side = from_server ? "server" : "client"
    finished[flow] = true if from_server && (tcp.getbyte(13) & 0x01) == 1
    sequence = tcp[4, 4].unpack1("N")
    flows[flow]["#{side}_frames"] << [index, original, sequence, payload.bytesize]
    next if payload.empty?
    flows[flow][side][sequence] ||= payload # a retransmission repeats a sequence number
  end
  counts = Hash.new(0)
  connections = []
  flows.each do |flow, sides|
    ordered = sides["server"].sort_by { |sequence, _| sequence }
    stream = ordered.map { |_, payload| payload }.join
    next unless stream.bytesize > 9 && stream.getbyte(0) == 0x16 && stream.getbyte(5) == 0x02
    hellos = []
    tls_records(stream).each do |type, length, finish|
      break unless type == 0x16 || type == 0x14
      next unless type == 0x16 && stream.getbyte(finish - length + 5) == 0x02
      hellos << parse_server_hello(stream[finish - length + 9, length - 9] || "")
    end
    hellos << parse_server_hello(stream[9, stream[3, 2].unpack1("n") - 4] || "") if hellos.empty?
    version, cipher, group, resumed, = hellos.reject { |h| h[4] }.last || hellos.last
    retried = hellos.any? { |h| h[4] }
    key = [TLS_VERSIONS.fetch(version, format("0x%04x", version.to_i)), TLS_CIPHERS.fetch(cipher, format("0x%04x", cipher.to_i)),
           TLS_GROUPS.fetch(group, format("0x%04x", group.to_i)), resumed ? "resumed (pre_shared_key)" : "full handshake"].join(" / ")
    key += " / after HelloRetryRequest" if retried
    counts[key] += 1
    connection = {"segments" => ordered.size, "bytes" => stream.bytesize, "complete" => finished.key?(flow), "resumed" => resumed,
                  "group" => TLS_GROUPS.fetch(group, format("0x%04x", group.to_i)),
                  "header_only_segments" => ordered.count { |_, payload| payload.bytesize == 5 }}
    client_ordered = sides["client"].sort_by { |sequence, _| sequence }
    client_stream = client_ordered.map { |_, payload| payload }.join
    client_records = tls_records(client_stream)
    if client_records.first && client_records.first[0] == 0x16 && client_stream.getbyte(5) == 0x01
      finished_index = client_records.index { |type, _, _| type == 0x17 }
      if finished_index
        connection["client_hello_bytes"] = client_records.first[1]
        connection["client_handshake_tls_bytes"] = client_records[0..finished_index].sum { |_, length, _| length }
        # The client frame that completes the Finished record, by its TCP sequence number.
        base = client_ordered.first[0]
        finished_end = base + client_records[finished_index][2]
        finished_frame = sides["client_frames"].find { |_, _, sequence, size| size.positive? && sequence + size >= finished_end }
        if finished_frame
          cutoff = finished_frame[0]
          connection["server_handshake_tls_bytes"] = sides["server_frames"].select { |i, _, _, _| i < cutoff }.sum { |_, _, _, size| size }
          connection["client_handshake_wire_bytes"] = sides["client_frames"].select { |i, _, _, _| i <= cutoff }.sum { |_, original, _, _| original }
          connection["server_handshake_wire_bytes"] = sides["server_frames"].select { |i, _, _, _| i < cutoff }.sum { |_, original, _, _| original }
          connection["client_handshake_frames"] = sides["client_frames"].count { |i, _, _, _| i <= cutoff }
          connection["server_handshake_frames"] = sides["server_frames"].count { |i, _, _, _| i < cutoff }
        end
      end
    end
    connections << connection
  end
  # Server TCP segments and payload bytes per connection, over connections whose whole life
  # (ServerHello to the server's FIN) the capture holds: one request each.
  whole = connections.select { |connection| connection["complete"] }
  counts["server segments per connection (median)"] = median(whole.map { |c| c["segments"] }) unless whole.empty?
  counts["server payload bytes per connection (median)"] = median(whole.map { |c| c["bytes"] }) unless whole.empty?
  counts["server segments holding only a record header, per connection (median)"] = median(whole.map { |c| c["header_only_segments"] }) unless whole.empty?
  counts["complete connections"] = whole.size
  # Handshake bytes each way, per negotiated group and handshake kind (median over connections).
  connections.select { |c| c["server_handshake_tls_bytes"] }.group_by { |c| [c["group"], c["resumed"] ? "resumed" : "full"] }.each do |(group, kind), rows|
    %w[client_hello_bytes client_handshake_tls_bytes server_handshake_tls_bytes client_handshake_wire_bytes server_handshake_wire_bytes
       client_handshake_frames server_handshake_frames].each do |field|
      counts["handshake #{group} #{kind}: #{field} (median)"] = median(rows.map { |c| c[field] })
    end
    counts["handshake #{group} #{kind}: connections measured"] = rows.size
  end
  counts
end

# The group a cell's setting asks for (environment.json cell "kx"), as TLS_GROUPS names it.
EXPECTED_GROUPS = {"mlkem" => "X25519MLKEM768", "x25519" => "X25519"}.freeze
# OpenSSL (and so h2load) names some groups in lower case ("x25519"); the capture decoder uses the
# IANA names. Map either spelling onto the IANA name before comparing.
def canonical_group_name(name)
  EXPECTED_GROUPS.values.find { |g| g.casecmp(name).zero? } || name
end

# HTTP/2 cells (T2, T2c) run h2load, whose raw report is h2load.txt, and have no new-connection run.
def http2_cell?(run_dir)
  File.basename(File.dirname(run_dir)).start_with?("T2")
end

# The server's SETTINGS and the reply's header fields from nghttp's verbose log (http2_probe.txt).
def http2_probe(path)
  text = File.read(path)
  # The server's first SETTINGS frame (not the ACK): every indented line up to nghttp's next
  # timestamped event ("[  0.012] ..."), past the "(niv=3)" count line.
  settings_block = text[/recv SETTINGS frame <length=\d+, flags=0x00, stream_id=0>\n((?:(?!\[\s*\d+\.\d+\]).*\n)*)/, 1] || ""
  settings = settings_block.scan(/\[(SETTINGS_[A-Z0-9_]+)\((0x[0-9a-f]+)\):(\d+)\]/).to_h { |name, _, value| [name, value.to_i] }
  headers = text.scan(/recv \(stream_id=13?\) (\S+): (.*)$/).map { |name, value| "#{name}: #{value}" }
  {"server_settings" => settings, "reply_headers" => headers}
end

# Collections per second of the measured window (environment.json measured_window_utc).
def collections_per_second(alloc, environment_path)
  return nil unless alloc["collections"] && File.exist?(environment_path)
  window = read_json(environment_path)["measured_window_utc"]
  return nil unless window
  seconds = Time.parse(window[1]) - Time.parse(window[0])
  seconds.positive? ? (alloc["collections"] / seconds).round(2) : nil
end

def run_record(run_dir, soak)
  http2 = http2_cell?(run_dir)
  wanted = RUN_FILES + (http2 ? ["h2load.txt"] : []) + (soak || http2 ? [] : HANDSHAKE_FILES)
  missing = wanted.reject { |f| present?(run_dir, f) }
  if File.exist?(File.join(run_dir, "ERROR.txt"))
    failure = File.read(File.join(run_dir, "ERROR.txt")).lines.first.strip
    return {"run" => File.basename(run_dir), "excluded" => true, "exclusion_reasons" => ["run failed: #{failure}"],
            "exclusions" => [{"code" => "run_failed", "detail" => failure}]}
  end
  load = read_json(File.join(run_dir, "load.json"))
  statuses = load.fetch("statusCodeDistribution", {})
  errors = load.fetch("errorDistribution", {})
  target_cpu = cpu_percentages(File.join(run_dir, "proc_stat.tsv"))
  loadgen_cpu = cpu_percentages(File.join(run_dir, "loadgen_proc_stat.tsv"))
  steal_seconds = target_cpu.count { |s| s["steal"] > STEAL_LIMIT_PERCENT }
  loadgen_mean = loadgen_cpu.empty? ? nil : loadgen_cpu.sum { |s| s["busy"] } / loadgen_cpu.size
  # Each exclusion is a code with its detail (structured, so readers never parse a printed Hash,
  # whose format changes between Ruby versions), plus a sentence for people.
  exclusions = []
  exclusions << {"code" => "missing_files", "detail" => missing} unless missing.empty?
  non_2xx = statuses.reject { |code, _| code.start_with?("2") }
  exclusions << {"code" => "non_2xx", "detail" => non_2xx} unless non_2xx.empty?
  # Client errors (oha timeouts, resets): not in PLAN 4's list; added for AC6 and recorded as a deviation.
  exclusions << {"code" => "client_errors", "detail" => errors} unless errors.empty?
  exclusions << {"code" => "steal", "detail" => {"seconds_above_limit" => steal_seconds}} if steal_seconds > STEAL_LIMIT_SECONDS
  exclusions << {"code" => "loadgen_cpu", "detail" => {"mean_percent" => loadgen_mean.round(1)}} if loadgen_mean && loadgen_mean > LOADGEN_CPU_LIMIT_PERCENT
  counts = ->(hash) { hash.map { |k, v| "#{k} #{v}" }.join(", ") }
  reasons = exclusions.map do |e|
    case e["code"]
    when "missing_files" then "missing files: #{e["detail"].join(", ")}"
    when "non_2xx" then "non-2xx responses: #{counts.(e["detail"])}"
    when "client_errors" then "client errors: #{counts.(e["detail"])}"
    when "steal" then "target steal above #{STEAL_LIMIT_PERCENT}% for #{steal_seconds} s"
    else "load generator CPU mean #{loadgen_mean.round(1)}% above #{LOADGEN_CPU_LIMIT_PERCENT}%"
    end
  end
  environment_path = File.join(run_dir, "environment.json")
  measured_seconds = (File.exist?(environment_path) ? read_json(environment_path)["measured_seconds"] : nil) || 60
  generators = generator_records(run_dir, measured_seconds)
  generators.each do |g|
    next unless g["cpu_mean_percent"] && g["cpu_mean_percent"] > LOADGEN_CPU_LIMIT_PERCENT
    exclusions << {"code" => "generator_cpu", "detail" => {"generator" => g["generator"], "size" => g["size"], "mean_percent" => g["cpu_mean_percent"]}}
    reasons << "#{g["generator"]} (#{g["size"]}) CPU mean #{g["cpu_mean_percent"]}% above #{LOADGEN_CPU_LIMIT_PERCENT}%"
  end
  # The target's CPU while the load runs: the generators' shared window for split runs, else the
  # whole sampled run.
  start = generators.map { |g| g["start_unix"].to_f }.max
  load_window = start ? target_cpu.select { |sample| sample["time"] > start + 1 && sample["time"] <= start + measured_seconds } : target_cpu
  cpu = read_json(File.join(run_dir, "cpu.json"))
  alloc = read_json(File.join(run_dir, "alloc.json"))
  wire = read_json(File.join(run_dir, "wire.json"))
  per_connection = read_json(File.join(run_dir, "per_connection.json"))
  smaps = File.readlines(File.join(run_dir, "smaps.tsv")).drop(1).map { |l| l.split("\t").map(&:to_f) }
  record = {
    "run" => File.basename(run_dir),
    "requests_per_second" => load.dig("summary", "requestsPerSec"),
    "p50_ms" => load.dig("latencyPercentiles", "p50").to_f * 1000,
    "p99_ms" => load.dig("latencyPercentiles", "p99").to_f * 1000,
    "completed_requests" => statuses.values.sum,
    "statuses" => statuses, "errors" => errors,
    "client_tls" => load["tls"],
    "header_space_savings_percent" => load["header_space_savings_percent"],
    "steady_anonymous_kb" => median(smaps.drop(5).map { |r| r[3] }),
    "peak_anonymous_kb" => smaps.map { |r| r[3] }.max,
    # Linux counts each frame's Ethernet header in tx_bytes; preamble, FCS and the inter-frame gap
    # (24 bytes per frame) are added for bytes on the wire as PLAN section 6 counts them.
    "wire_tx_bytes_per_request_with_ethernet_framing" => wire.dig("per_request", "target_tx_bytes") && wire.dig("per_request", "target_tx_packets") ? (wire.dig("per_request", "target_tx_bytes") + 24 * wire.dig("per_request", "target_tx_packets")).round(1) : nil,
    "cpu_us_per_request" => cpu["cpu_microseconds_per_request"],
    "alloc_bytes_per_request" => alloc["bytes_per_request"],
    # AC12: collections in the measured window per second of it, and request slot misses (nil before AC12).
    "collections" => alloc["collections"],
    "collections_per_second" => collections_per_second(alloc, environment_path),
    "slot_miss" => alloc["slot_miss_delta"],
    "wire_rx_bytes_per_request" => wire.dig("per_request", "target_rx_bytes"),
    "wire_tx_bytes_per_request" => wire.dig("per_request", "target_tx_bytes"),
    "wire_rx_packets_per_request" => wire.dig("per_request", "target_rx_packets"),
    "wire_tx_packets_per_request" => wire.dig("per_request", "target_tx_packets"),
    "peak_rss_kb" => smaps.map { |r| r[1] }.max,
    "process_bytes_per_active_connection" => per_connection["process_bytes_per_connection"],
    # AC6: the server's whole process tree (every unit's cgroup: Puma workers, the BEAM, Caddy
    # in front of a framework), CPU from cgroup usage_usec and memory as Pss summed.
    "tree_cpu_us_per_request" => cpu["tree_cpu_microseconds_per_request"],
    "main_process_cpu_us_per_request" => cpu["main_process_cpu_microseconds_per_request"],
    "unit_cpu_us_per_request" => (cpu["units"] || {}).to_h { |unit, u| [unit, u["cpu_microseconds_per_request"]] },
    "tree_pss_kb_at_rest" => per_connection.dig("process_tree", "tree_pss_kb_at_0"),
    "peak_tree_pss_kb" => per_connection.dig("process_tree", "tree_pss_kb_peak"),
    "tree_pss_bytes_per_active_connection_peak" => per_connection.dig("process_tree", "tree_pss_bytes_per_connection_peak"),
    "tree_pss_bytes_per_active_connection_steady" => per_connection.dig("process_tree", "tree_pss_bytes_per_connection_steady"),
    "unit_peak_pss_kb" => (per_connection.dig("process_tree", "units") || {}).to_h { |unit, u| [unit, u["pss_kb_peak"]] },
    "unit_processes_max" => (per_connection.dig("process_tree", "units") || {}).to_h { |unit, u| [unit, u["processes_max"]] },
    "kernel_bytes_per_active_connection" => per_connection["kernel_bytes_per_connection"],
    "target_steal_mean_percent" => target_cpu.empty? ? nil : (target_cpu.sum { |s| s["steal"] } / target_cpu.size).round(2),
    "target_busy_mean_percent" => target_cpu.empty? ? nil : (target_cpu.sum { |s| s["busy"] } / target_cpu.size).round(1),
    "target_busy_during_load_percent" => load_window.empty? ? nil : (load_window.sum { |s| s["busy"] } / load_window.size).round(1),
    "generators" => generators.empty? ? nil : generators,
    "generators_cpu_max_percent" => generators.map { |g| g["cpu_max_percent"] }.compact.max,
    "loadgen_cpu_mean_percent" => loadgen_mean&.round(1),
    "loadgen_cpu_max_percent" => loadgen_cpu.map { |s| s["busy"] }.max&.round(1),
    "excluded" => !reasons.empty?, "exclusion_reasons" => reasons, "exclusions" => exclusions,
  }
  unless soak || http2
    handshake = read_json(File.join(run_dir, "handshake", "load.json"))
    handshake_cpu = read_json(File.join(run_dir, "handshake", "cpu.json"))
    record["new_connection_requests_per_second"] = handshake.dig("summary", "requestsPerSec")
    record["new_connection_cpu_us_per_request"] = handshake_cpu["cpu_microseconds_per_request"]
    record["new_connection_errors"] = handshake.fetch("errorDistribution", {})
  end
  unless soak
    full = File.join(run_dir, "full_handshake", "cpu.json")
    if File.exist?(full)
      full_cpu = read_json(full)
      record["full_handshake_cpu_us_per_connection"] = full_cpu["cpu_microseconds_per_request"]
      # Handshakes per second. Runs from 2026-12-04 on record the clients' wall time (monotonic
      # clock) in cpu.json as clients_wall_seconds, and the rate is taken from it. Earlier runs recorded only the nominal
      # -time (shorter than the clients ran), so for them the rate is all clients' connections over
      # the longest "N connections in T real seconds" that s_time reports; T is whole seconds, so it
      # reads up to about 7% low.
      clients = Dir[File.join(run_dir, "full_handshake", "{s_time,client}-*.txt")].map { |file| File.read(file)[/(\d+) connections in (\d+) real seconds/] && [$1.to_i, $2.to_i] }.compact
      record["full_handshake_client_failures"] = full_cpu["client_failures"]
      record["full_handshakes_per_second"] =
        if full_cpu["clients_wall_seconds"]
          full_cpu["connections_per_second"]
        elsif !clients.empty?
          (clients.sum(&:first) / clients.map(&:last).max.to_f).round(1)
        end
      full_hellos = File.join(run_dir, "full_handshake", "tls_handshakes.pcap")
      record["full_handshake_server_hellos"] = server_hellos(full_hellos) if File.exist?(full_hellos)
    end
  end
  if soak
    # Anonymous memory (RssAnon) over the 30 minutes: the first and last five minutes, and a
    # least-squares slope, to separate retained heap from the working set.
    times = smaps.map { |r| r[0] }
    anon = smaps.map { |r| r[3] }
    start = times.first.to_f
    first = smaps.select { |r| r[0] - start <= 300 }.map { |r| r[3] }
    last = smaps.select { |r| times.last - r[0] <= 300 }.map { |r| r[3] }
    n = anon.size.to_f
    minutes = times.map { |t| (t - start) / 60.0 }
    mean_t = minutes.sum / n
    mean_a = anon.sum / n
    slope = minutes.zip(anon).sum { |t, a| (t - mean_t) * (a - mean_a) } / minutes.sum { |t| (t - mean_t)**2 }
    every_ten = smaps.each_with_index.select { |_, i| (i % 10).zero? }.map { |r, _| [(r[0] - start).round, r[1].round, r[3].round] }
    record["soak"] = {"samples" => anon.size, "anonymous_kb_first_5_min_median" => median(first), "anonymous_kb_last_5_min_median" => median(last),
                      "anonymous_kb_peak" => anon.max, "rss_kb_peak" => smaps.map { |r| r[1] }.max,
                      "anonymous_kb_slope_per_minute" => slope.round(2), "every_10_s_seconds_rss_kb_anonymous_kb" => every_ten}
  end
  hellos = File.join(run_dir, "handshake", "tls_handshakes.pcap")
  record["tls_server_hellos"] = server_hellos(hellos) if File.exist?(hellos)
  setup = File.join(run_dir, "tls_handshakes.pcap")
  record["connection_setup_server_hellos"] = server_hellos(setup) if File.exist?(setup)
  probe_path = File.join(run_dir, "http2_probe.txt")
  record["http2_probe"] = http2_probe(probe_path) if File.exist?(probe_path)
  environment = File.join(run_dir, "environment.json")
  record["kx"] = read_json(environment).dig("cell", "kx") if File.exist?(environment)
  probe = File.join(run_dir, "tls_probe.txt")
  record["tls_probe_refuses_tls_1_2"] = File.read(probe).include?("refused, as required") if File.exist?(probe)
  record
end

# Where a profiled cell's CPU went (AC3's ranked list of remaining costs). Each perf.folded stack
# is charged to the category of its leaf-most frame that matches one, checked in this order, so
# AES inside Beryl's record layer counts as TLS record work, not as TLS in general. A heuristic
# over symbol names: read it beside the flame graph, which shows the stacks themselves.
PROFILE_CATEGORIES = [
  ["ML-KEM", /ml_?kem|mlkem|kyber/i],
  ["handshake public-key math (X25519, P-256, signatures)", /x25519|curve25519|p256|ecdsa|scalar_?mul|field_?element|montgomery|ed25519|bignum|BN_/i],
  ["TLS record encryption (AEAD, record layer)", /record_protection|record_layer|aes|gcm|ghash|chacha|poly1305|seal|open_record/i],
  ["TLS handshake and state (other)", /Beryl::TLS|handshake|ssl|tls13|EVP_|ossl_|libcrypto|libssl|sha256|hkdf|hmac/i],
  ["HPACK", /hpack|huffman/i],
  ["HTTP/2 framing and streams", /HTTP2|http2/],
  ["HTTP/1.1 parse and serialize", /HTTP::Request|RequestProcessor|HTTP::Server::Response|HTTP::Headers|HTTP.parse/],
  ["routing", /Router|Radix|Amber::Route/],
  ["JSON, CBOR and schema", /JSON|Schema|CBOR|COSE/],
  ["allocation", /GC_malloc|GC_generic_malloc|GC_allocobj|GC_core_malloc|malloc|calloc|realloc/],
  ["garbage collection", /GC_|gc_mark|mark_from|sweep|reclaim/],
  ["kernel network and syscalls", /tcp_|ip_|__sys_|sock|entry_SYSCALL|do_syscall|__x64_sys|skb|netif|virtnet|net_rx|napi/],
  ["fibers and event loop", /Fiber|epoll|Scheduler|EventLoop|swapcontext/],
].freeze

def profile_shares(folded_path)
  totals = Hash.new(0)
  File.foreach(folded_path) do |line|
    stack, count = line.strip.rpartition(" ").values_at(0, 2)
    frames = stack.split(";").reverse
    category = nil
    frames.each do |frame|
      found = PROFILE_CATEGORIES.find { |_, pattern| frame =~ pattern }
      if found
        category = found[0]
        break
      end
    end
    totals[category || "other"] += count.to_i
  end
  all = totals.values.sum
  return {} if all.zero?
  totals.sort_by { |_, v| -v }.to_h { |k, v| [k, (100.0 * v / all).round(1)] }.merge("samples" => all)
end

def stats(runs, key)
  values = runs.map { |r| r[key] }.compact
  return nil if values.empty?
  {"median" => median(values), "min" => values.min, "max" => values.max, "n" => values.size}
end

ROUND27_CASE = {"P1" => "validated_json", "P2" => "validated_cbor", "P3" => "validated_cose"}.freeze

def round27_range(payload)
  return nil unless ROUND27_RAW && ROUND27_CASE[payload]
  values = Dir[File.join(ROUND27_RAW, "#{ROUND27_CASE[payload]}_r*.json")].map { |f| read_json(f).dig("summary", "requestsPerSec") }
  {"median" => median(values), "min" => values.min, "max" => values.max, "n" => values.size}
end

def idle_summary(cell_dir)
  dirs = Dir[File.join(cell_dir, "pair*-idle")].sort
  pairs = dirs.to_h do |dir|
    missing = IDLE_FILES.reject { |f| present?(dir, f) } + IDLE_OPTIONAL_FILES.reject { |f| File.exist?(File.join(dir, f)) }
    error_path = File.join(dir, "ERROR.txt")
    error = File.exist?(error_path) ? File.read(error_path).lines.first.strip : nil
    if File.exist?(File.join(dir, "idle.json"))
      # idle.json is written after every reading, so a cell that failed part way still keeps the
      # readings it took; they are reported with the error beside them.
      [File.basename(dir), read_json(File.join(dir, "idle.json")).merge("missing_files" => missing, "error" => error).compact]
    else
      [File.basename(dir), {"error" => error || "no idle.json", "missing_files" => missing}]
    end
  end
  levels = pairs.values.flat_map { |p| (p["rows"] || []).map { |r| r["label"] } }.uniq
  by_level = levels.to_h do |label|
    rows = pairs.values.flat_map { |p| (p["rows"] || []).select { |r| r["label"] == label } }
    metrics = %w[process_tree_pss process_tree_rss process_rss process_anonymous kernel_tcp_buffers kernel_slab whole_machine_mem_available_drop]
    [label, {"pairs" => rows.size, "held_by_client" => rows.map { |r| r["held_by_client"] }, "established_on_target" => rows.map { |r| r["established_on_target"] },
             "process_rss_kb" => rows.map { |r| r["process_rss_kb"] },
             "mem_available_kb" => rows.map { |r| r.dig("meminfo_kb", "MemAvailable") },
             "per_connection_bytes_median" => metrics.to_h { |m| [m, median(rows.map { |r| r.dig("per_connection_bytes", m) })] },
             "per_connection_bytes_range" => metrics.to_h { |m| v = rows.map { |r| r.dig("per_connection_bytes", m) }.compact; [m, v.empty? ? nil : [v.min, v.max]] },
             "per_connection_bytes_by_established_median" => %w[process_tree_pss kernel_slab].to_h { |m| [m, median(rows.map { |r| r.dig("per_connection_bytes_by_established", m) })] },
             "process_tree_pss_kb" => rows.map { |r| r.dig("process_tree", "pss_kb") },
             "unit_processes" => rows.map { |r| (r["process_tree_units"] || {}).to_h { |unit, u| [unit, (u["processes"] || []).map { |p| p["comm"] }] } }}]
  end
  {"kind" => "idle", "pairs" => pairs, "by_level" => by_level, "memory_stops" => pairs.to_h { |k, p| [k, p["memory_stop"]] }.compact}
end

summary = {"card_dir" => CARD_DIR_RELATIVE, "generated_at" => Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"), "cells" => {}, "idle_cells" => {}}
Dir[File.join(CARD_DIR, "T*-*")].select { |d| File.directory?(d) }.sort.each do |cell_dir|
  cell = File.basename(cell_dir)
  if cell.include?("-idle-")
    summary["idle_cells"][cell] = idle_summary(cell_dir)
    next
  end
  soak = cell.include?("-soak")
  runs = Dir[File.join(cell_dir, "pair*-run*")].sort.map { |d| run_record(d, soak) }
  kept = runs.reject { |r| r["excluded"] }
  profiles = Dir[File.join(cell_dir, "pair*-profile")].sort.to_h do |d|
    [File.basename(d), PROFILE_FILES.reject { |f| File.exist?(File.join(d, f)) }]
  end
  pairs = kept.group_by { |r| r["run"][/pair\d+/] }.to_h { |pair, rs| [pair, median(rs.map { |r| r["requests_per_second"] })] }
  payload = cell.split("-")[2]
  hellos = Hash.new(0)
  runs.each { |r| (r["tls_server_hellos"] || {}).each { |k, v| hellos["oha new connections: #{k}"] += v unless k.include?("median") } }
  full_source = cell.start_with?("T2") ? "run_full_handshakes (ALPN h2)" : "openssl s_time -new"
  runs.each { |r| (r["full_handshake_server_hellos"] || {}).each { |k, v| hellos["#{full_source}: #{k}"] += v unless k.include?("median") } }
  runs.each { |r| (r["connection_setup_server_hellos"] || {}).each { |k, v| hellos["measured run connection setup: #{k}"] += v unless k.include?("median") } }
  # Per-connection medians (segments, payload bytes, header-only segments, handshake bytes) become the median of runs.
  {"tls_server_hellos" => "oha new connections", "full_handshake_server_hellos" => full_source,
   "connection_setup_server_hellos" => "measured run connection setup"}.each do |field, source|
    keys = runs.flat_map { |r| (r[field] || {}).keys }.uniq.select { |k| k.include?("(median)") }
    keys.each do |key|
      values = runs.map { |r| (r[field] || {})[key] }.compact
      hellos["#{source}: #{key.sub("(median)", "(median of runs)")}"] = median(values) unless values.empty?
    end
  end
  summary["cells"][cell] = {
    "runs" => runs, "runs_total" => runs.size, "runs_kept" => kept.size,
    "profiles_missing_files" => profiles,
    "profile_cpu_share_percent" => Dir[File.join(cell_dir, "pair*-profile", "perf.folded")].sort.to_h { |f| [File.basename(File.dirname(f)), profile_shares(f)] },
    "per_pair_median_requests_per_second" => pairs,
    "per_pair_median_cpu_us_per_request" => kept.group_by { |r| r["run"][/pair\d+/] }.to_h { |pair, rs| [pair, median(rs.map { |r| r["cpu_us_per_request"] })] },
    "tls_server_hellos" => hellos,
    "tls_probes_refusing_tls_1_2" => runs.map { |r| r["tls_probe_refuses_tls_1_2"] }.compact,
    "h2load_client_tls" => runs.map { |r| r["client_tls"] }.compact.uniq,
    "http2_probes" => runs.map { |r| r["http2_probe"] }.compact.uniq,
  }
  # AC3: the negotiated group must be the cell's setting in every captured handshake (and in
  # h2load's own report); a cell with any other group is invalid.
  kx = runs.map { |r| r["kx"] }.compact.first
  if kx
    expected = EXPECTED_GROUPS.fetch(kx)
    # Count keys read "TLS 1.3 / cipher / group / full handshake"; the rest are per-connection figures.
    seen = runs.flat_map { |r| %w[tls_server_hellos full_handshake_server_hellos connection_setup_server_hellos].flat_map { |f| (r[f] || {}).keys } }
               .select { |k| k.start_with?("TLS ") || k.start_with?("0x") }.map { |k| k.split(" / ")[2] }.compact.uniq
    seen |= runs.map { |r| r.dig("client_tls", "negotiated_group") }.compact.map { |g| canonical_group_name(g) }.uniq
    wrong = seen - [expected]
    summary["cells"][cell]["group_check"] = {"expected" => expected, "seen" => seen, "valid" => wrong.empty? && !seen.empty?,
                                             "reason" => seen.empty? ? "no captured handshake for this cell" : (wrong.empty? ? nil : "negotiated #{wrong.join(", ")}, the cell asks for #{expected}")}
    summary["cells"][cell]["invalid"] = !wrong.empty?
  end
  %w[requests_per_second p50_ms p99_ms cpu_us_per_request alloc_bytes_per_request wire_rx_bytes_per_request wire_tx_bytes_per_request
     wire_rx_packets_per_request wire_tx_packets_per_request peak_rss_kb process_bytes_per_active_connection kernel_bytes_per_active_connection
     new_connection_requests_per_second new_connection_cpu_us_per_request full_handshake_cpu_us_per_connection full_handshakes_per_second loadgen_cpu_max_percent target_steal_mean_percent target_busy_mean_percent
     tree_cpu_us_per_request main_process_cpu_us_per_request tree_pss_kb_at_rest peak_tree_pss_kb tree_pss_bytes_per_active_connection_peak tree_pss_bytes_per_active_connection_steady
     loadgen_cpu_mean_percent target_busy_during_load_percent generators_cpu_max_percent steady_anonymous_kb peak_anonymous_kb wire_tx_bytes_per_request_with_ethernet_framing header_space_savings_percent].each do |key|
    summary["cells"][cell][key] = stats(kept, key)
  end
  # Per unit of the server (the framework, and Caddy in the Caddy row): CPU per request and peak Pss.
  units = kept.flat_map { |r| (r["unit_cpu_us_per_request"] || {}).keys }.uniq
  summary["cells"][cell]["units"] = units.to_h do |unit|
    [unit, {"cpu_us_per_request" => stats(kept.map { |r| {"v" => (r["unit_cpu_us_per_request"] || {})[unit]} }, "v"),
            "peak_pss_kb" => stats(kept.map { |r| {"v" => (r["unit_peak_pss_kb"] || {})[unit]} }, "v"),
            "processes_max" => kept.map { |r| (r["unit_processes_max"] || {})[unit] }.compact.max}]
  end
  summary["cells"][cell]["soak"] = kept.map { |r| r["soak"].merge("run" => r["run"]) } if soak
  summary["cells"][cell]["round27_requests_per_second"] = round27_range(payload)
end

# The cost of encryption: each T1 cell against the T0 cell with the same chain, payload,
# connections, routes and binary (PLAN section 7, AC1: "the encryption cost as a percentage of T0").
summary["cells"].each do |cell, c|
  next unless cell.start_with?("T1-")
  plain = summary["cells"][cell.sub(/\AT1-/, "T0-")]
  next unless plain
  pct = ->(key) do
    a = c.dig(key, "median")
    b = plain.dig(key, "median")
    a && b && b != 0 ? (100.0 * (a - b) / b).round(1) : nil
  end
  c["encryption_cost_vs_T0"] = {
    "t0_cell" => cell.sub(/\AT1-/, "T0-"),
    "requests_per_second_change_percent" => pct.("requests_per_second"),
    "cpu_us_per_request_change_percent" => pct.("cpu_us_per_request"),
    "cpu_us_per_request_added" => c.dig("cpu_us_per_request", "median") && plain.dig("cpu_us_per_request", "median") ? (c.dig("cpu_us_per_request", "median") - plain.dig("cpu_us_per_request", "median")).round(2) : nil,
    "gc_heap_alloc_bytes_per_request_change_percent" => pct.("alloc_bytes_per_request"), # Crystal GC heap only: OpenSSL allocates with malloc, outside it
    "wire_rx_bytes_per_request_added" => c.dig("wire_rx_bytes_per_request", "median") && plain.dig("wire_rx_bytes_per_request", "median") ? (c.dig("wire_rx_bytes_per_request", "median") - plain.dig("wire_rx_bytes_per_request", "median")).round(1) : nil,
    "wire_tx_bytes_per_request_added" => c.dig("wire_tx_bytes_per_request", "median") && plain.dig("wire_tx_bytes_per_request", "median") ? (c.dig("wire_tx_bytes_per_request", "median") - plain.dig("wire_tx_bytes_per_request", "median")).round(1) : nil,
    "new_connection_cpu_us_per_request_t1" => c.dig("new_connection_cpu_us_per_request", "median"),
    "new_connection_cpu_us_per_request_t0" => plain.dig("new_connection_cpu_us_per_request", "median"),
  }
end

# PLAN 11a.3c: the load generator drives a 4-vCPU static responder before the cells
# (pairs/pair<k>/calibration/load-c16.json and load-c64.json) and must reach at least three times the
# highest requests per second the $4 target reaches. Ratio per pair: the responder's best (16 or 64
# connections) over the highest kept run on that pair's target.
summary["calibration"] = Dir[File.join(CARD_DIR, "pairs", "pair*", "calibration")].sort.to_h do |dir|
  pair = File.basename(File.dirname(dir))
  responder = %w[c16 c64].to_h do |level|
    file = File.join(dir, "load-#{level}.json")
    [level, File.exist?(file) ? read_json(file).dig("summary", "requestsPerSec") : nil]
  end
  best_responder = responder.values.compact.max
  best_target = summary["cells"].values.flat_map { |c| c["runs"].select { |r| r["run"].start_with?("#{pair}-") && !r["excluded"] }.map { |r| r["requests_per_second"] } }.compact.max
  ratio = best_responder && best_target && best_target > 0 ? (best_responder / best_target).round(2) : nil
  [pair, {"responder_requests_per_second" => responder, "highest_kept_target_requests_per_second" => best_target,
          "ratio" => ratio, "meets_three_times" => ratio ? ratio >= 3.0 : nil}]
end

# Server starts: seconds until listening and memory at rest, per variant (route tables included).
starts = Dir[File.join(CARD_DIR, "server_starts-pair*.jsonl")].flat_map { |f| File.readlines(f).map { |l| JSON.parse(l) } }
summary["server_starts"] = starts.group_by { |s| [s["unit"], s["variant"]].join(" ") }.to_h do |key, rows|
  rss = rows.map { |r| r["at_rest"][/Rss:(\d+)/, 1]&.to_i }
  anon = rows.map { |r| r["at_rest"][/Anonymous:(\d+)/, 1]&.to_i }
  [key, {"starts" => rows.size, "seconds_until_listening_including_ssh_median" => median(rows.map { |r| r["seconds_until_listening_including_ssh"] }),
         "rss_kb_at_rest_median" => median(rss), "anonymous_kb_at_rest_median" => median(anon)}]
end

# Servers that died between runs and were started again (AC6: killed for running out of memory, for one).
summary["server_deaths"] = Dir[File.join(CARD_DIR, "server_deaths-pair*.jsonl")].sort.flat_map do |file|
  File.readlines(file).map { |line| JSON.parse(line).merge("pair" => File.basename(file)[/pair\d+/]) }
end

# Link proof per binary: undefined-symbol counts per C library family (build/<label>/).
summary["link_proof"] = Dir[File.join(CARD_DIR, "build", "*", "link-symbol-families.tsv")].sort.to_h do |f|
  [File.basename(File.dirname(f)), File.readlines(f).to_h { |l| k, v = l.split("\t"); [k, v.to_i] }.merge(
    "needed" => File.read(File.join(File.dirname(f), "link-needed.txt")).scan(/\[(.+?)\]/).flatten,
    "runpath" => File.read(File.join(File.dirname(f), "link-readelf.txt"))[/(RUNPATH|RPATH).*\[(.*)\]/, 2])]
end

File.write(File.join(CARD_DIR, "summary.json"), JSON.pretty_generate(summary) + "\n")

fmt = ->(value, digits = 0) { value.nil? ? "n/a" : (digits.zero? ? value.round.to_s.reverse.scan(/\d{1,3}/).join(",").reverse.then { |s| value.negative? ? "-#{s}" : s } : format("%.#{digits}f", value)) }
mib = ->(kb) { kb.nil? ? "n/a" : format("%.1f", kb / 1024.0) }
lines = []
lines << "| Cell | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | vs T0: CPU | vs T0: req/s | GC heap alloc B/req | Wire in/out B/req | New-conn CPU µs (T1: mostly resumed TLS) | Full TLS handshake CPU µs | Peak RSS MiB, median (range) |"
lines << "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"
summary["cells"].each do |cell, c|
  rps = c["requests_per_second"] || {}
  cost = c["encryption_cost_vs_T0"] || {}
  signed = ->(v) { v.nil? ? "" : format("%+.1f%%", v) }
  lines << "| #{cell} | #{c["runs_kept"]}/#{c["runs_total"]} | #{fmt.(rps["median"])} | #{fmt.(rps["min"])}-#{fmt.(rps["max"])} | " \
           "#{fmt.(c.dig("p50_ms", "median"), 3)} | #{fmt.(c.dig("p99_ms", "median"), 3)} | #{fmt.(c.dig("cpu_us_per_request", "median"), 1)} | " \
           "#{signed.(cost["cpu_us_per_request_change_percent"])} | #{signed.(cost["requests_per_second_change_percent"])} | " \
           "#{fmt.(c.dig("alloc_bytes_per_request", "median"))} | #{fmt.(c.dig("wire_rx_bytes_per_request", "median"))}/#{fmt.(c.dig("wire_tx_bytes_per_request", "median"))} | " \
           "#{fmt.(c.dig("new_connection_cpu_us_per_request", "median"), 1)} | #{fmt.(c.dig("full_handshake_cpu_us_per_connection", "median"), 1)} | #{mib.(c.dig("peak_rss_kb", "median"))} (#{mib.(c.dig("peak_rss_kb", "min"))}-#{mib.(c.dig("peak_rss_kb", "max"))}) |"
end
unless summary["idle_cells"].empty?
  lines << ""
  lines << "| Idle cell | Level | Held (per pair) | On target | Process B/conn | Kernel TCP buffers B/conn | Kernel slab B/conn | Whole machine B/conn |"
  lines << "|---|---|---|---|---:|---:|---:|---:|"
  summary["idle_cells"].each do |cell, c|
    c["by_level"].each do |label, l|
      m = l["per_connection_bytes_median"]
      lines << "| #{cell} | #{label} | #{l["held_by_client"].join(" / ")} | #{l["established_on_target"].join(" / ")} | #{fmt.(m["process_rss"])} | " \
               "#{fmt.(m["kernel_tcp_buffers"])} | #{fmt.(m["kernel_slab"])} | #{fmt.(m["whole_machine_mem_available_drop"])} |"
    end
  end
end
ac3_cells = summary["cells"].select { |_, c| c["group_check"] || c["h2load_client_tls"].any? }
unless ac3_cells.empty?
  lines << ""
  lines << "| Cell (AC3) | Runs kept | Median req/s | Range | p50 ms | p99 ms | CPU µs/req | Full TLS handshake CPU µs | Handshakes/s | Peak anon MiB | Steady anon MiB | Wire out B/reply (with framing) | Load-gen CPU max % | Group |"
  lines << "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|"
  ac3_cells.each do |cell, c|
    rps = c["requests_per_second"] || {}
    check = c["group_check"]
    group = check ? "#{check["valid"] ? "ok" : "INVALID"}: #{check["seen"].join(", ")}" : "n/a"
    lines << "| #{cell} | #{c["runs_kept"]}/#{c["runs_total"]} | #{fmt.(rps["median"])} | #{fmt.(rps["min"])}-#{fmt.(rps["max"])} | " \
             "#{fmt.(c.dig("p50_ms", "median"), 3)} | #{fmt.(c.dig("p99_ms", "median"), 3)} | #{fmt.(c.dig("cpu_us_per_request", "median"), 1)} | " \
             "#{fmt.(c.dig("full_handshake_cpu_us_per_connection", "median"), 1)} | #{fmt.(c.dig("full_handshakes_per_second", "median"))} | " \
             "#{mib.(c.dig("peak_anonymous_kb", "median"))} | #{mib.(c.dig("steady_anonymous_kb", "median"))} | " \
             "#{fmt.(c.dig("wire_tx_bytes_per_request", "median"), 1)} (#{fmt.(c.dig("wire_tx_bytes_per_request_with_ethernet_framing", "median"), 1)}) | " \
             "#{fmt.(c.dig("loadgen_cpu_max_percent", "max"), 1)} | #{group} |"
  end
end
File.write(File.join(CARD_DIR, "summary_table.md"), lines.join("\n") + "\n")
puts lines
summary["cells"].each do |cell, c|
  c["runs"].select { |r| r["excluded"] }.each { |r| puts "EXCLUDED #{cell} #{r["run"]}: #{r["exclusion_reasons"].join("; ")}" }
  c["profiles_missing_files"].each { |p, m| puts "PROFILE #{cell} #{p} missing #{m.join(", ")}" unless m.empty? }
  puts "#{cell} TLS ServerHellos: #{c["tls_server_hellos"]}" unless c["tls_server_hellos"].empty?
  if (check = c["group_check"])
    puts "#{check["valid"] ? "GROUP OK" : "GROUP INVALID"} #{cell}: expected #{check["expected"]}, seen #{check["seen"].join(", ")}#{check["reason"] ? " (#{check["reason"]})" : ""}"
  end
  c["h2load_client_tls"].each { |t| puts "#{cell} h2load: #{t}" }
end
summary["calibration"].each { |pair, c| puts "CALIBRATION #{pair}: responder #{c["responder_requests_per_second"].values.compact.max&.round}/s, target best #{c["highest_kept_target_requests_per_second"]&.round}/s, ratio #{c["ratio"]}#{c["meets_three_times"] == false ? " (under 3x)" : ""}" }
summary["idle_cells"].each { |cell, c| c["pairs"].each { |p, d| puts "IDLE #{cell} #{p}: #{d["error"] || "missing #{d["missing_files"]}"}" if d["error"] || !d["missing_files"].empty? } }
