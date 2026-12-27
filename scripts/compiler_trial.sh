#!/usr/bin/env bash
# Compile the full Amber spec tree and run the same fixed-seed examples.
set -euo pipefail
export CRYSTAL_CACHE_DIR="$GITHUB_WORKSPACE/trial-data"
case "$MODE" in
  plain) flags=() ;;
  incremental) flags=(--incremental) ;;
  *) echo "unknown trial mode" >&2; exit 2 ;;
esac
time timeout 840 crystal spec "${flags[@]}" spec/amber --no-color \
  --example 'request slot leak fuzz (HTTP/1.1)' --junit_output "$1.xml"
grep '<testcase ' "$1.xml" | sed -E 's/.* name="([^"]*)".*/\1/' | sort > "$1.names"
test "$(wc -l < "$1.names")" -eq 13
if [[ -r /sys/fs/cgroup/memory.peak ]]; then
  echo "Job peak bytes: $(cat /sys/fs/cgroup/memory.peak)"
fi
