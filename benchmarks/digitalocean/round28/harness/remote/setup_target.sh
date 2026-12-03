#!/usr/bin/env bash
# Runs on the $4 target. Usage: setup_target.sh
set -euo pipefail
ROOT=/opt/amber-bench
cloud-init status --wait >/dev/null || true
bash $ROOT/harness/remote/apt_pinned.sh install $ROOT/harness/generated target
mkdir -p $ROOT/bin /var/lib/amber-bench
sysctl -q -w net.core.somaxconn=4096 kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0
perf --version
echo "target ready"
