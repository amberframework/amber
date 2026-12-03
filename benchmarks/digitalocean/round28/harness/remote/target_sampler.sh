#!/usr/bin/env bash
# Runs on the target during a measured run; one line per second per file, using shell builtins
# so the sampler itself costs the 1-vCPU target as little as possible. Each second it also
# sends SIGUSR1 so the server appends its collector statistics to its gc file.
#   target_sampler.sh PID OUTDIR
PID="$1"; OUT="$2"
mkdir -p "$OUT"
exec 3>"$OUT/smaps.tsv" 4>"$OUT/proc_stat.tsv" 5>"$OUT/sockstat.tsv"
echo -e "unix_s\trss_kb\tpss_kb\tanonymous_kb" >&3
echo -e "unix_s\tuser\tnice\tsystem\tidle\tiowait\tirq\tsoftirq\tsteal" >&4
echo -e "unix_s\ttcp_inuse\ttcp_orphan\ttcp_tw\ttcp_alloc\ttcp_mem_pages" >&5
while kill -0 "$PID" 2>/dev/null; do
  now=$EPOCHREALTIME
  rss=0; pss=0; anon=0
  while read -r key value _; do
    case "$key" in Rss:) rss=$value;; Pss:) pss=$value;; Anonymous:) anon=$value;; esac
  done < /proc/$PID/smaps_rollup
  echo -e "$now\t$rss\t$pss\t$anon" >&3
  read -r _ u n s i w q sq st _ < /proc/stat
  echo -e "$now\t$u\t$n\t$s\t$i\t$w\t$q\t$sq\t$st" >&4
  while read -r proto rest; do
    if [ "$proto" = "TCP:" ]; then
      set -- $rest
      echo -e "$now\t$2\t$4\t$6\t$8\t${10}" >&5
    fi
  done < /proc/net/sockstat
  kill -USR1 "$PID" 2>/dev/null
  sleep 1
done
