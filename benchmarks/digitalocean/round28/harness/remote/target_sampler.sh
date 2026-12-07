#!/usr/bin/env bash
# Runs on the target during a measured run; one line per second per file, using shell builtins
# so the sampler itself costs the 1-vCPU target as little as possible.
#   target_sampler.sh PID OUTDIR [GC(yes|no) TREE_IN_SMAPS(yes|no) UNIT=CGROUP_DIR ...]
# GC=yes (the default, the Crystal workload server) sends SIGUSR1 each second so the server
# appends its collector statistics to its gc file; other servers get no signal (SIGUSR1 means
# something else to Puma, for one).
# Each UNIT=CGROUP_DIR adds the processes of that systemd unit to tree.tsv: one line per unit
# per second (process count, summed Rss, Pss and Anonymous) and one "tree" line with the sums
# over every unit. With TREE_IN_SMAPS=yes, smaps.tsv carries the tree sums instead of PID's own
# figures (AC6 cells, whose server may be several processes or Caddy in front of a framework).
PID="$1"; OUT="$2"; GC="${3:-yes}"; TREE_IN_SMAPS="${4:-no}"
shift 4 2>/dev/null || shift $#
UNITS=("$@")
mkdir -p "$OUT"
exec 3>"$OUT/smaps.tsv" 4>"$OUT/proc_stat.tsv" 5>"$OUT/sockstat.tsv" 6>"$OUT/tree.tsv"
echo -e "unix_s\trss_kb\tpss_kb\tanonymous_kb" >&3
echo -e "unix_s\tuser\tnice\tsystem\tidle\tiowait\tirq\tsoftirq\tsteal" >&4
echo -e "unix_s\ttcp_inuse\ttcp_orphan\ttcp_tw\ttcp_alloc\ttcp_mem_pages" >&5
echo -e "unix_s\tunit\tprocesses\trss_kb\tpss_kb\tanonymous_kb" >&6
while kill -0 "$PID" 2>/dev/null; do
  now=$EPOCHREALTIME
  rss=0; pss=0; anon=0
  while read -r key value _; do
    case "$key" in Rss:) rss=$value;; Pss:) pss=$value;; Anonymous:) anon=$value;; esac
  done < /proc/$PID/smaps_rollup
  trss=0; tpss=0; tanon=0; tn=0
  for spec in "${UNITS[@]}"; do
    name=${spec%%=*}; cg=${spec#*=}
    urss=0; upss=0; uanon=0; un=0
    if [ "$cg" != "/sys/fs/cgroup" ] && [ -r "$cg/cgroup.procs" ]; then # an empty ControlGroup (unit not running) would name the root
      while read -r p; do
        [ -r /proc/$p/smaps_rollup ] || continue
        while read -r key value _; do
          case "$key" in Rss:) urss=$((urss + value));; Pss:) upss=$((upss + value));; Anonymous:) uanon=$((uanon + value));; esac
        done < /proc/$p/smaps_rollup 2>/dev/null
        un=$((un + 1))
      done < "$cg/cgroup.procs"
    fi
    echo -e "$now\t$name\t$un\t$urss\t$upss\t$uanon" >&6
    trss=$((trss + urss)); tpss=$((tpss + upss)); tanon=$((tanon + uanon)); tn=$((tn + un))
  done
  if [ "${#UNITS[@]}" -gt 0 ]; then echo -e "$now\ttree\t$tn\t$trss\t$tpss\t$tanon" >&6; fi
  if [ "$TREE_IN_SMAPS" = "yes" ]; then
    echo -e "$now\t$trss\t$tpss\t$tanon" >&3
  else
    echo -e "$now\t$rss\t$pss\t$anon" >&3
  fi
  read -r _ u n s i w q sq st _ < /proc/stat
  echo -e "$now\t$u\t$n\t$s\t$i\t$w\t$q\t$sq\t$st" >&4
  while read -r proto rest; do
    if [ "$proto" = "TCP:" ]; then
      set -- $rest
      echo -e "$now\t$2\t$4\t$6\t$8\t${10}" >&5
    fi
  done < /proc/net/sockstat
  if [ "$GC" = "yes" ]; then kill -USR1 "$PID" 2>/dev/null; fi
  sleep 1
done
