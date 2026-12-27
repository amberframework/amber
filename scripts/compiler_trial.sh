#!/usr/bin/env bash
# Compile the full Amber spec tree and run the same fixed-seed examples.
set -euo pipefail
export CRYSTAL_CACHE_DIR="$GITHUB_WORKSPACE/trial-data"
case "${MODE:-}" in
  plain) flags=(spec) ;;
  incremental) flags=(spec --incremental) ;;
  *) echo "unknown trial mode" >&2; exit 2 ;;
esac
# The cgroup covers the complete process tree. Sample anonymous memory
# during the invocation separately from file cache and retained pages.
measure_build() {
  local pid peak=0 current rc=0
  timeout 840 "$RUNNER_TEMP/measure" "$@" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    current=$(awk '$1 == "anon" {print $2}' /sys/fs/cgroup/memory.stat)
    if ((current > peak)); then peak=$current; fi
    sleep 0.1
  done
  wait "$pid" || rc=$?
  echo "Build group sampled peak anonymous bytes: $peak"
  if ((peak == 0)); then
    echo "Build memory measurement missing" >&2
    return 1
  fi
  if ((peak >= 4000000000)); then
    echo "Build memory must be measured under 4 GB" >&2
    return 1
  fi
  return "$rc"
}
time measure_build crystal "${flags[@]}" spec/amber --no-color \
  --example 'request slot leak fuzz (HTTP/1.1)' --junit_output "$1.xml"
grep '<testcase ' "$1.xml" | sed -E 's/.* name="([^"]*)".*/\1/' | sort > "$1.names"
if [[ $(wc -l < "$1.names") -ne 13 ]]; then
  echo "Expected 13 slot examples" >&2
  exit 1
fi
if [[ -r /sys/fs/cgroup/memory.peak ]]; then
  echo "Job peak bytes: $(cat /sys/fs/cgroup/memory.peak)"
fi
