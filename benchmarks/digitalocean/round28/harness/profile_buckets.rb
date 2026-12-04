require "json"

# Where the target's CPU goes in AC3's profiled cells (RESULTS.md, "Where to look for more speed").
#
#   /usr/bin/ruby profile_buckets.rb ../AC3/ac3-202612041401 ../AC3/ac3-202612041506 [--json OUT]
#
# Reads every `<cell>/pair<k>-profile/perf.folded` under the given session folders (perf record -g
# at 99 Hz for 20 s on the target during a P1 run at 256 connections, folded by FlameGraph's
# stackcollapse-perf.pl; each line is a stack and its weight in nanoseconds of cpu-clock).
#
# Each stack is charged to one bucket: walk from the leaf frame toward the root and take the first
# frame that names a bucket. Frames that say nothing about the work (`*Hash`, `*String#...`,
# `[libc.so.6]`, `~procProc`, a mutex, the root `*Fiber#run`) are skipped, so a hash lookup inside
# schema validation counts as schema work and a memcpy inside Beryl's record layer as TLS record
# work. A stack with no naming frame at all is "unattributed" (perf could not walk past libc or an
# anonymous closure). Buckets with a fixed frame order inside one frame name are matched in the
# order listed below, so `Beryl::TLS::RecordLayer` is TLS record work and not the handshake.
#
# Prints, per cell, each bucket's share of sampled CPU (median of the cell's profiled pairs, and the
# pairs' range), then the files it read. With --json, writes the per-file and per-cell shares too.

BUCKETS = [
  ["ML-KEM (post-quantum key exchange)", /ml_?kem|mlkem|kyber/i],
  ["X25519 and other handshake public-key math", /x25519|curve25519|p256|P256|ecdsa|Ecdsa|scalar_?mul|FieldElement|field_element|montgomery|ed25519|BN_/],
  ["TLS record work (AES-GCM, record layer, TLS socket IO)",
   /Beryl::TLS::Record|RecordLayer|RecordProtection|GaloisCounter|Beryl::Crypto::V1::Aes|AesGcm|Beryl::TLS::Socket|OpenSSL::SSL::Socket|libcrypto|libssl|EVP_|ossl_|aesni|gcm_|ghash/],
  ["TLS handshake (other)", /Beryl::TLS|handshake|Handshake|hkdf|Hkdf|Sha256|sha256/],
  ["HPACK", /HPACK|Hpack|hpack|huffman|Huffman/],
  ["HTTP/2 framing and streams", /HTTP2/],
  ["HTTP/1.1 parse and serialize, request and header objects",
   /HTTP::Server::RequestProcessor|HTTP::Request|HTTP::Server::Response|HTTP::Headers|HTTP::parse|HTTP.parse|HTTP::Server::Context|HTTP::Server#/],
  ["routing and parameters", /Amber::Router|Radix|RouteSet|Amber::Route|URI::Params|query_params/],
  ["JSON, CBOR and schema", /JSON|Schema|CBOR|COSE/],
  ["allocation and garbage collection", /\AGC_|GC_malloc|gc_mark|clear_page|do_anonymous_page|handle_mm_fault|__handle_mm_fault|exc_page_fault|asm_exc_page_fault/],
  ["fibers and scheduling", /Fiber::swapcontext|Fiber::ExecutionContext|Scheduler|EventLoop|Fiber#enqueue|Fiber#resume|Fiber::new|\*Channel|swapcontext/],
  ["kernel: network, syscalls and the virtual NIC",
   /tcp_|\Aip_|__ip_|inet|sock|skb|virt|net_|napi|iowrite|softirq|syscall|SYSCALL|\Aepoll|\Aep_|\Aread\z|\Awrite\z|vfs_|apparmor|\Aaa_|__fdget|rw_verify|_raw_spin|kmem_cache|\Akfree|pvclock|mod_memcg|rep_movs|__x64|__sys_|__schedule|finish_task_switch|\Ado_|\A__do_|security_|fsnotify|__check_object_size|__cond_resched|eth|dev_|qdisc|validate_xmit|__netif|netif_|__dev_|nf_|ktime/],
  ["Amber pipeline and controller (other)", /Amber::|Controller/],
].freeze

# Frames that say nothing about which work they serve; the walk passes over them.
GENERIC = /\A(\*Hash|\*Array|\*StaticArray|\*Slice|\*Set|\*Pointer|\*String|\*Char|\*Int|\*UInt|\*Bool|\*Tuple|\*NamedTuple|\*IO::Memory|\*IO\b|\*Object|\*Reference|\*Indexable|\*Enumerable|\*Iterator|\*Range|\*StringPool|\*Thread|\*Sync::Mutex|\*UUID|\*Time|\*Crystal|\*Socket|\*IO::|\[libc\.so\.6\]|\[unknown\]|~proc\d*Proc|pthread_|\*Fiber#run|schema_contract|\[vdso\]|\*Exception|\*Math|\*Number|\*Float)/

UNATTRIBUTED = "unattributed (no naming frame: libc, anonymous closures, core containers)"

# Returns the bucket and the frame that named it. A frame is matched by its own name, without its
# argument types, so `Amber::Pipe::Pipeline#call<HTTP::Server::Context>` is the pipeline.
def bucket_for(frames)
  frames.reverse_each do |frame|
    next if frame =~ GENERIC
    own_name = frame.sub(/<.*\z/, "")
    BUCKETS.each { |name, pattern| return [name, frame] if own_name =~ pattern }
  end
  [UNATTRIBUTED, frames.last]
end

# The naming frame shortened to its class and method, so `--detail` groups like frames.
def frame_family(frame)
  frame.sub(/\A\*/, "").sub(/<.*\z/, "").sub(/(?<!:):(?!:)[A-Za-z].*\z/, "").sub(/\+?~at~.*#/, "#").sub(/\+?@[A-Za-z:]+#/, "#")[0, 90]
end

def shares(path)
  totals = Hash.new(0)
  families = Hash.new(0)
  File.foreach(path) do |line|
    stack, _, weight = line.strip.rpartition(" ")
    next if stack.empty?
    bucket, frame = bucket_for(stack.split(";"))
    totals[bucket] += weight.to_i
    families[[bucket, frame_family(frame)]] += weight.to_i
  end
  all = totals.values.sum
  {"cpu_seconds_sampled" => (all / 1e9).round(2),
   "shares" => totals.to_h { |bucket, weight| [bucket, (100.0 * weight / all).round(1)] },
   "naming_frames" => families.sort_by { |_, weight| -weight }.first(60).map { |(bucket, family), weight| [bucket, family, (100.0 * weight / all).round(2)] }}
end

def median(values)
  sorted = values.sort
  count = sorted.size
  count.odd? ? sorted[count / 2] : ((sorted[count / 2 - 1] + sorted[count / 2]) / 2.0).round(1)
end

json_out = nil
detail = false
sessions = []
args = ARGV.dup
until args.empty?
  arg = args.shift
  if arg == "--json"
    json_out = args.shift
  elsif arg == "--detail"
    detail = true
  else
    sessions << arg
  end
end
abort "usage: profile_buckets.rb SESSION_DIR... [--json OUT]" if sessions.empty?

files = sessions.flat_map { |s| Dir[File.join(s, "*", "pair*-profile", "perf.folded")] }.sort
abort "no perf.folded files under #{sessions.join(", ")}" if files.empty?

per_file = files.to_h { |f| [f, shares(f)] }
per_cell = per_file.group_by { |f, _| File.basename(File.dirname(File.dirname(f))) }
bucket_names = BUCKETS.map(&:first) + [UNATTRIBUTED]

cells = per_cell.to_h do |cell, entries|
  rows = bucket_names.to_h do |b|
    values = entries.map { |_, s| s["shares"][b] || 0.0 }
    [b, {"median" => median(values), "min" => values.min, "max" => values.max}]
  end
  [cell, {"pairs" => entries.map { |f, _| File.basename(File.dirname(f)).sub("-profile", "") },
          "cpu_seconds_sampled" => entries.map { |_, s| s["cpu_seconds_sampled"] },
          "buckets" => rows}]
end

cells.each do |cell, data|
  puts "## #{cell} (#{data["pairs"].join(", ")}; #{data["cpu_seconds_sampled"].join(" / ")} CPU s sampled)"
  puts
  puts "| Bucket | Share of CPU, median | Range over pairs |"
  puts "|---|---:|---:|"
  data["buckets"].sort_by { |_, v| -v["median"] }.each do |b, v|
    puts "| #{b} | #{format("%.1f", v["median"])}% | #{format("%.1f", v["min"])}-#{format("%.1f", v["max"])}% |"
  end
  puts
  next unless detail
  # --detail: the naming frames inside each bucket, summed over the cell's pairs and divided by
  # the number of pairs (a mean share), largest first.
  family_totals = Hash.new(0.0)
  per_cell[cell].each { |_, s| s["naming_frames"].each { |bucket, family, share| family_totals[[bucket, family]] += share / data["pairs"].size } }
  puts "| Bucket | Naming frame | Mean share of CPU |"
  puts "|---|---|---:|"
  family_totals.sort_by { |_, share| -share }.first(30).each { |(bucket, family), share| puts "| #{bucket} | `#{family}` | #{format("%.2f", share)}% |" }
  puts
end
puts "Files read:"
files.each { |f| puts "- #{f}" }

if json_out
  File.write(json_out, JSON.pretty_generate({"method" => "leaf-to-root walk, first naming frame; see profile_buckets.rb",
                                             "files" => per_file, "cells" => cells}) + "\n")
end
