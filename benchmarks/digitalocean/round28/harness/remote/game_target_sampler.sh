#!/usr/bin/env bash
# AC5. Runs on the target while the relay carries games; one line a second, shell builtins
# except one sleep, so the sampler costs the 1-vCPU target as little as possible:
#   relay.tsv      the relay's CPU ticks (utime, stime from /proc/PID/stat), Rss, Pss and
#                  Anonymous (smaps_rollup), and the machine's MemAvailable, Slab and
#                  SUnreclaim (the kernel's socket objects live in unreclaimable slab)
#   proc_stat.tsv  /proc/stat's cpu line (the kernel's network work shows as softirq here)
#   sockstat.tsv   /proc/net/sockstat's TCP line
#   game_target_sampler.sh PID OUTDIR
PID="$1"; OUT="$2"
mkdir -p "$OUT"
exec 3>"$OUT/relay.tsv" 4>"$OUT/proc_stat.tsv" 5>"$OUT/sockstat.tsv"
echo -e "unix_s\tutime_ticks\tstime_ticks\trss_kb\tpss_kb\tanonymous_kb\tmem_available_kb\tslab_kb\tsunreclaim_kb" >&3
echo -e "unix_s\tuser\tnice\tsystem\tidle\tiowait\tirq\tsoftirq\tsteal" >&4
echo -e "unix_s\ttcp_inuse\ttcp_orphan\ttcp_tw\ttcp_alloc\ttcp_mem_pages" >&5
while kill -0 "$PID" 2>/dev/null; do
  now=$EPOCHREALTIME
  read -r stat < /proc/$PID/stat
  rest=${stat##*) }
  set -- $rest
  utime=${12}; stime=${13}
  rss=0; pss=0; anon=0
  while read -r key value _; do
    case "$key" in Rss:) rss=$value;; Pss:) pss=$value;; Anonymous:) anon=$value;; esac
  done < /proc/$PID/smaps_rollup
  available=0; slab=0; unreclaim=0
  while read -r key value _; do
    case "$key" in MemAvailable:) available=$value;; Slab:) slab=$value;; SUnreclaim:) unreclaim=$value; break;; esac
  done < /proc/meminfo
  echo -e "$now\t$utime\t$stime\t$rss\t$pss\t$anon\t$available\t$slab\t$unreclaim" >&3
  read -r _ u n s i w q sq st _ < /proc/stat
  echo -e "$now\t$u\t$n\t$s\t$i\t$w\t$q\t$sq\t$st" >&4
  while read -r proto rest; do
    if [ "$proto" = "TCP:" ]; then
      set -- $rest
      echo -e "$now\t$2\t$4\t$6\t$8\t${10}" >&5
    fi
  done < /proc/net/sockstat
  sleep 1
done
