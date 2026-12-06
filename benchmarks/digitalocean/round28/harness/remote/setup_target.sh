#!/usr/bin/env bash
# Runs on the $4 target. Usage: setup_target.sh
set -euo pipefail
ROOT=/opt/amber-bench
cloud-init status --wait >/dev/null || true
# Ubuntu's background timers (fwupd-refresh, apt-daily, unattended-upgrades, ...) stopped and masked,
# their before and after lists printed into this log (session/setup-p<k>-target.log).
bash $ROOT/harness/remote/quiet_timers.sh before
bash $ROOT/harness/remote/apt_pinned.sh install $ROOT/harness/generated target
bash $ROOT/harness/remote/quiet_timers.sh after
mkdir -p $ROOT/bin $ROOT/tls /var/lib/amber-bench
# Many-connection cells (PLAN 11a.4): listen backlog, SYN backlog, and one memory map per
# connection fiber's stack (50,000 idle connections need about 100,000 maps).
sysctl -q -w net.core.somaxconn=4096 net.ipv4.tcp_max_syn_backlog=8192 fs.file-max=400000 vm.max_map_count=262144 \
  kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0
if [ -e /proc/sys/net/netfilter/nf_conntrack_max ]; then sysctl -q -w net.netfilter.nf_conntrack_max=262144; fi
sysctl net.core.somaxconn net.ipv4.tcp_max_syn_backlog vm.max_map_count
lsmod | grep -q nf_conntrack && echo "conntrack loaded" || echo "conntrack not loaded"
perf --version
echo "target ready"
