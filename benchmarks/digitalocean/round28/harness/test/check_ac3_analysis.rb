#!/usr/bin/ruby
# Laptop check of AC3's analysis, with no droplet: builds a hand-made session folder (an h2load
# report and per-request log, and libpcap captures of TLS 1.3 handshakes that negotiate
# X25519MLKEM768, X25519, and X25519 after a HelloRetryRequest), runs analyze.rb on it, and checks
# what it reports: latency percentiles and status counts from h2load, the negotiated group per
# cell, a cell marked invalid when its capture shows another group than its setting, and the
# handshake's bytes each way.
#   /usr/bin/ruby test/check_ac3_analysis.rb [FOLDER]   (FOLDER is emptied and reused)
require "json"
require "fileutils"
require_relative "../remote/h2load_report"

HARNESS = File.expand_path("..", __dir__)
FOLDER = File.expand_path(ARGV[0] || File.join(ENV.fetch("CLAUDE_JOB_DIR", "/tmp") + "/tmp", "ac3-analysis-fixture"))
SERVER_PORT = 41019
$failures = []

def check(label, actual, expected)
  if actual == expected
    puts "ok    #{label}: #{actual.inspect}"
  else
    puts "FAIL  #{label}: got #{actual.inspect}, want #{expected.inspect}"
    $failures << label
  end
end

# --- a libpcap capture made by hand: Ethernet, IPv4, TCP -------------------------------------
class Capture
  CLIENT_IP = [10, 160, 0, 3].pack("C4")
  SERVER_IP = [10, 160, 0, 2].pack("C4")

  def initialize
    @frames = []
  end

  def packet(from_server, client_port, sequence, flags, payload = "".b)
    source, destination = from_server ? [SERVER_IP, CLIENT_IP] : [CLIENT_IP, SERVER_IP]
    ports = from_server ? [SERVER_PORT, client_port] : [client_port, SERVER_PORT]
    tcp = [ports[0], ports[1], sequence, 0, 5 << 4, flags, 65_535, 0, 0].pack("nnNNCCnnn") + payload
    ip = [0x45, 0, 20 + tcp.bytesize, 0, 0, 64, 6, 0].pack("CCnnnCCn") + source + destination + tcp
    @frames << ("\x00\x11\x22\x33\x44\x55\x66\x77\x88\x99\xaa\xbb\x08\x00".b + ip)
  end

  def write(path)
    out = [0xa1b2c3d4, 2, 4, 0, 0, 65_535, 1].pack("VvvVVVV")
    @frames.each_with_index do |frame, i|
      out << [1_800_000_000, i, frame.bytesize, frame.bytesize].pack("VVVV") << frame
    end
    File.binwrite(path, out)
  end
end

def record(type, body)
  [type, 0x0303, body.bytesize].pack("Cnn") + body
end

def handshake(type, body)
  [type].pack("C") + [body.bytesize].pack("N")[1, 3] + body
end

def server_hello(group, key_bytes, retry_request: false)
  random = retry_request ? ["cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c"].pack("H*") : "\x01".b * 32
  share = retry_request ? [group].pack("n") : [group, key_bytes].pack("nn") + "\x02".b * key_bytes
  extensions = [0x002b, 2, 0x0304].pack("nnn") + [0x0033, share.bytesize].pack("nn") + share
  body = [0x0303].pack("n") + random + [32].pack("C") + "\x03".b * 32 + [0x1301, 0].pack("nC") + [extensions.bytesize].pack("n") + extensions
  record(0x16, handshake(0x02, body))
end

# One full TLS 1.3 connection: SYN, SYN-ACK, ClientHello, the server's flight, the client's
# change cipher spec and Finished (with its first HTTP/2 bytes in the same segment), a session
# ticket and a reply, then the server's FIN.
def connection(capture, client_port, group:, server_key_bytes:, client_hello_bytes:, retry_request: false)
  client_seq = 1_000
  server_seq = 50_000
  capture.packet(false, client_port, client_seq, 0x02)
  capture.packet(true, client_port, server_seq, 0x12)
  client_seq += 1
  server_seq += 1
  client_hello = record(0x16, handshake(0x01, "\x04".b * (client_hello_bytes - 9)))
  capture.packet(false, client_port, client_seq, 0x18, client_hello)
  client_seq += client_hello.bytesize
  if retry_request
    retry_hello = server_hello(group, 0, retry_request: true)
    capture.packet(true, client_port, server_seq, 0x18, retry_hello)
    server_seq += retry_hello.bytesize
    second_hello = record(0x16, handshake(0x01, "\x05".b * 200))
    capture.packet(false, client_port, client_seq, 0x18, second_hello)
    client_seq += second_hello.bytesize
  end
  flight = server_hello(group, server_key_bytes) + record(0x14, "\x01".b) + record(0x17, "\x06".b * 900)
  flight.bytes.each_slice(1_448).map { |slice| slice.pack("C*") }.each do |segment|
    capture.packet(true, client_port, server_seq, 0x18, segment)
    server_seq += segment.bytesize
  end
  finished = record(0x14, "\x01".b) + record(0x17, "\x07".b * 53) + record(0x17, "\x08".b * 80)
  capture.packet(false, client_port, client_seq, 0x18, finished)
  ticket_and_reply = record(0x17, "\x09".b * 150) + record(0x17, "\x0a".b * 40)
  capture.packet(true, client_port, server_seq, 0x18, ticket_and_reply)
  server_seq += ticket_and_reply.bytesize
  capture.packet(true, client_port, server_seq, 0x11)
end

# --- the session folder ----------------------------------------------------------------------
H2LOAD_REPORT = <<~TEXT
  starting benchmark...
  spawning thread #0: 4 total client(s). Timing-based test with 0s warm-up time and 60s main duration
  TLS Protocol: TLSv1.3
  Cipher: TLS_AES_128_GCM_SHA256
  Server Temp Key: X25519MLKEM768
  Negotiated Group: GROUP_SEEN
  Resumption: no
  Application protocol: h2
  Warm-up phase is over for thread #0.
  Main benchmark duration is over for thread #0. Stopping all clients.
  Stopped all clients for thread #0

  finished in 60.00s, 12345.67 req/s, 1.10MB/s
  requests: 740740 total, 740750 started, 740740 done, 740738 succeeded, 2 failed, 0 errored, 0 timeout
  status codes: 740738 2xx, 0 3xx, 0 4xx, 0 5xx
  traffic: 66.08MB (69292000) total, 2.12MB (2222220) headers (space savings 95.31%), 4.24MB (4444440) data
                       min         max         mean         sd        +/- sd
  time for request:      210us     40.12ms      1.29ms       800us    80.00%
TEXT

def write_run(cell_dir, kx:, group_seen:, capture:)
  run_dir = File.join(cell_dir, "pair1-run1")
  FileUtils.mkdir_p(run_dir)
  raw = H2LOAD_REPORT.sub("GROUP_SEEN", group_seen)
  log_path = File.join(FOLDER, "h2load-#{File.basename(cell_dir)}.log")
  File.open(log_path, "w") do |f|
    (1..100).each { |i| f.puts "#{1_800_000_000_000_000 + i}\t200\t#{i * 100}" }
    f.puts "1800000000000200\t-1\t0"
  end
  File.write(File.join(run_dir, "h2load.txt"), raw)
  File.write(File.join(run_dir, "load.json"), JSON.pretty_generate(h2load_load_json(raw, log_path)))
  stat_rows = (0..10).map { |s| [1_800_000_000 + s, 100 * s, 0, 50 * s, 1000 * s, 0, 0, 0, 0].join("\t") }
  File.write(File.join(run_dir, "proc_stat.tsv"), "unix_s\tuser\tnice\tsystem\tidle\tiowait\tirq\tsoftirq\tsteal\n" + stat_rows.join("\n") + "\n")
  File.write(File.join(run_dir, "loadgen_proc_stat.tsv"), "unix_s\tuser\tnice\tsystem\tidle\tiowait\tirq\tsoftirq\tsteal\n" + stat_rows.join("\n") + "\n")
  File.write(File.join(run_dir, "smaps.tsv"), "unix_s\trss_kb\tpss_kb\tanonymous_kb\n" + (0..10).map { |s| "#{1_800_000_000 + s}\t#{30_000 + s}\t#{30_000 + s}\t#{20_000 + 10 * s}" }.join("\n") + "\n")
  %w[gc.tsv sockstat.tsv slab.txt].each { |f| File.write(File.join(run_dir, f), "fixture\n") }
  File.binwrite(File.join(run_dir, "sample.pcap"), "fixture")
  File.write(File.join(run_dir, "cpu.json"), JSON.generate("cpu_microseconds_per_request" => 80.5))
  File.write(File.join(run_dir, "alloc.json"), JSON.generate("bytes_per_request" => 16_000))
  File.write(File.join(run_dir, "wire.json"), JSON.generate("per_request" => {"target_rx_bytes" => 40.0, "target_tx_bytes" => 30.0, "target_rx_packets" => 0.1, "target_tx_packets" => 0.25}))
  File.write(File.join(run_dir, "per_connection.json"), JSON.generate("process_bytes_per_connection" => 10_000, "kernel_bytes_per_connection" => 0))
  File.write(File.join(run_dir, "environment.json"), JSON.generate("cell" => {"kx" => kx, "transport" => "T2"}))
  capture.write(File.join(run_dir, "tls_handshakes.pcap"))
end

FileUtils.rm_rf(FOLDER)
FileUtils.mkdir_p(FOLDER)
hybrid = Capture.new
connection(hybrid, 50_001, group: 0x11ec, server_key_bytes: 1_120, client_hello_bytes: 1_800)
connection(hybrid, 50_002, group: 0x11ec, server_key_bytes: 1_120, client_hello_bytes: 1_800)
classical = Capture.new
connection(classical, 50_011, group: 0x001d, server_key_bytes: 32, client_hello_bytes: 1_800)
retried = Capture.new
connection(retried, 50_021, group: 0x001d, server_key_bytes: 32, client_hello_bytes: 1_800, retry_request: true)
write_run(File.join(FOLDER, "T2-Dnew-P1-C16-S10-R1002-KXmlkem"), kx: "mlkem", group_seen: "X25519MLKEM768", capture: hybrid)
write_run(File.join(FOLDER, "T2-Dnew-P1-C16-S10-R1002-KXx25519"), kx: "x25519", group_seen: "x25519", capture: classical) # h2load prints OpenSSL's lower-case name
write_run(File.join(FOLDER, "T2-Dnew-P0-C16-S10-R1002-KXmlkem-HPACK0"), kx: "mlkem", group_seen: "X25519MLKEM768", capture: retried)

output = `/usr/bin/ruby #{File.join(HARNESS, "analyze.rb")} #{FOLDER} 2>&1`
abort "analyze.rb failed:\n#{output}" unless $?.success?
summary = JSON.parse(File.read(File.join(FOLDER, "summary.json")))
mlkem = summary["cells"]["T2-Dnew-P1-C16-S10-R1002-KXmlkem"]
x25519 = summary["cells"]["T2-Dnew-P1-C16-S10-R1002-KXx25519"]
wrong = summary["cells"]["T2-Dnew-P0-C16-S10-R1002-KXmlkem-HPACK0"]
run = mlkem["runs"].first

check("h2load req/s", run["requests_per_second"], 12_345.67)
check("h2load p50 ms (from the per-request log)", run["p50_ms"], 5.0)
check("h2load p99 ms", run["p99_ms"], 9.9)
check("h2load statuses (failed streams are not statuses)", run["statuses"], {"200" => 100})
check("h2load errors", run["errors"], {"failed" => 2})
check("h2load ALPN", run.dig("client_tls", "alpn"), "h2")
check("h2load negotiated group", run.dig("client_tls", "negotiated_group"), "X25519MLKEM768")
check("every file present; failed streams exclude the run", [run["excluded"], run["exclusion_reasons"]], [true, ["client errors: failed 2"]])
check("failed streams recorded as a structured exclusion", run["exclusions"], [{"code" => "client_errors", "detail" => {"failed" => 2}}])
check("mlkem cell: group check", [mlkem.dig("group_check", "valid"), mlkem.dig("group_check", "seen")], [true, ["X25519MLKEM768"]])
check("x25519 cell: group check", [x25519.dig("group_check", "valid"), x25519.dig("group_check", "seen")], [true, ["X25519"]])
check("mlkem setting with an X25519 capture is invalid", [wrong["invalid"], wrong.dig("group_check", "seen").sort], [true, %w[X25519 X25519MLKEM768]])
setup = ->(cell, key) { cell["tls_server_hellos"]["measured run connection setup: #{key}"] }
check("hybrid ServerHellos counted", setup.(mlkem, "TLS 1.3 / TLS_AES_128_GCM_SHA256 / X25519MLKEM768 / full handshake"), 2)
check("HelloRetryRequest followed to the final group", setup.(wrong, "TLS 1.3 / TLS_AES_128_GCM_SHA256 / X25519 / full handshake / after HelloRetryRequest"), 1)
hello = 1_800
check("ClientHello bytes (hybrid)", setup.(mlkem, "handshake X25519MLKEM768 full: client_hello_bytes (median of runs)"), hello)
check("client handshake TLS bytes (ClientHello, change cipher spec, Finished)", setup.(mlkem, "handshake X25519MLKEM768 full: client_handshake_tls_bytes (median of runs)"), hello + 6 + 58)
server_hello_bytes = 5 + 4 + 2 + 32 + 1 + 32 + 3 + 2 + 6 + 4 + 4 + 1_120
check("server handshake TLS bytes (hybrid: ServerHello with a 1,120-byte share, change cipher spec, 905-byte encrypted flight)", setup.(mlkem, "handshake X25519MLKEM768 full: server_handshake_tls_bytes (median of runs)"), server_hello_bytes + 6 + 905)
check("server handshake TLS bytes (X25519: 32-byte share)", setup.(x25519, "handshake X25519 full: server_handshake_tls_bytes (median of runs)"), server_hello_bytes - 1_088 + 6 + 905)
check("server handshake frames on the wire (SYN-ACK, two segments)", setup.(mlkem, "handshake X25519MLKEM768 full: server_handshake_frames (median of runs)"), 3)
check("AC3 table written", File.read(File.join(FOLDER, "summary_table.md")).include?("| Cell (AC3) |"), true)
if $failures.empty?
  puts "all AC3 analysis checks passed (#{FOLDER})"
else
  abort "#{$failures.size} check(s) failed"
end
