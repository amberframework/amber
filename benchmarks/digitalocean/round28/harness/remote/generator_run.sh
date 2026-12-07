#!/usr/bin/env bash
# Runs on one of a pair's extra load generators (cells with "split_generators": Seth's 2026-12-04
# load-generator cost comparison). The pair's main load generator starts this on every extra
# generator at once over ssh; each waits until the same start second, runs its share of the
# cell's connections, and writes its files to OUT_DIR, which the main generator copies back:
#   loadgen_proc_stat.tsv   this machine's /proc/stat each second, from before the start to the end
#   load.json               oha's JSON, or for h2load the summary h2load_report.rb writes
#   h2load.txt              h2load's report (h2load runs)
#   tls_handshakes.pcap     with CAPTURE=yes, the first 4 s of this generator's connections
#   generator.txt           the host, its vCPUs and the exact command
#   generator_run.sh START_UNIX OUT_DIR TOOL(oha|h2load) CAPTURE(yes|no) PORT -- COMMAND...
set -euo pipefail
START="$1"; OUT="$2"; TOOL="$3"; CAPTURE="$4"; PORT="$5"; shift 6
rm -rf "$OUT"; mkdir -p "$OUT"
{ echo "host $(hostname) vcpus $(nproc)"; echo "start $START"; printf '%q ' "$@"; echo; } > "$OUT/generator.txt"
(
  printf 'unix_s\tuser\tnice\tsystem\tidle\tiowait\tirq\tsoftirq\tsteal\n'
  while true; do
    awk -v t="$(date +%s.%N)" 'NR == 1 {printf "%.3f\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", t, $2, $3, $4, $5, $6, $7, $8, $9; exit}' /proc/stat
    sleep 1
  done
) > "$OUT/loadgen_proc_stat.tsv" &
sampler=$!
trap 'kill $sampler 2>/dev/null || true' EXIT
wait_seconds=$(awk -v s="$START" -v n="$(date +%s.%N)" 'BEGIN {d = s - n; if (d < 0) d = 0; printf "%.3f", d}')
if [ "$CAPTURE" = "yes" ]; then
  # Listening before the start second, so every connection's handshake is in the capture; on
  # every interface, since a droplet's eth0 also holds a 10.x anchor address.
  capture_seconds=$(awk -v w="$wait_seconds" 'BEGIN {printf "%d", w + 5}')
  timeout "$capture_seconds" tcpdump -q -i any -s 0 -c 6000 -w "$OUT/tls_handshakes.pcap" tcp port "$PORT" >/dev/null 2>&1 &
  capture=$!
fi
sleep "$wait_seconds"
if [ "$TOOL" = "h2load" ]; then
  log=/tmp/h2load-split-$$.log
  "$@" --log-file="$log" > "$OUT/h2load.txt" 2>&1
  ruby -e 'require "/opt/amber-bench/harness/remote/h2load_report"; File.write(ARGV[2], JSON.pretty_generate(h2load_load_json(File.read(ARGV[0]), ARGV[1])) + "\n")' \
    "$OUT/h2load.txt" "$log" "$OUT/load.json"
  rm -f "$log"
else
  "$@" > "$OUT/oha.txt" 2>&1
fi
if [ "$CAPTURE" = "yes" ]; then wait "$capture" || true; fi
