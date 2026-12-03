#!/usr/bin/env bash
# Runs on a load generator (the first one is also the build machine). Usage: setup_loadgen.sh BUILDER(yes|no)
set -euo pipefail
ROOT=/opt/amber-bench
GEN=$ROOT/harness/generated
BUILDER="${1:-no}"
cloud-init status --wait >/dev/null || true
bash $ROOT/harness/remote/apt_pinned.sh install $GEN loadgen
mkdir -p $ROOT/bin $ROOT/tools $ROOT/results
bash $ROOT/harness/remote/fetch_pinned.sh $GEN oha /usr/local/bin/oha && chmod +x /usr/local/bin/oha
bash $ROOT/harness/remote/fetch_pinned.sh $GEN flamegraph-stackcollapse-perf $ROOT/tools/stackcollapse-perf.pl
bash $ROOT/harness/remote/fetch_pinned.sh $GEN flamegraph-svg $ROOT/tools/flamegraph.pl
if [ "$BUILDER" = "yes" ]; then
  while IFS=$'\t' read -r chain download; do
    bash $ROOT/harness/remote/fetch_pinned.sh $GEN "$download" /tmp/crystal-$chain.tar.gz
    mkdir -p $ROOT/toolchains/$chain
    tar -xzf /tmp/crystal-$chain.tar.gz -C $ROOT/toolchains/$chain --strip-components=1
  done < $GEN/compilers.tsv
fi
test -f /root/.ssh/target_key || ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/target_key
# Many-connection cells (section 11a.4); harmless for 16-connection cells.
sysctl -q -w net.ipv4.ip_local_port_range="1024 65535" net.core.somaxconn=4096 fs.file-max=400000
echo "loadgen ready builder=$BUILDER"
