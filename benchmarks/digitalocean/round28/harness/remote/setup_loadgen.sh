#!/usr/bin/env bash
# Runs on a load generator (the first one is also the build machine). Usage: setup_loadgen.sh BUILDER(yes|no) [COMPILERS_FILE]
# COMPILERS_FILE (default compilers.tsv) names the generated list a builder installs; a session with
# two Homebrew compilers builds on two load generators, each with its own file (compilers-<role>.tsv).
set -euo pipefail
ROOT=/opt/amber-bench
GEN=$ROOT/harness/generated
BUILDER="${1:-no}"
COMPILERS_FILE="${2:-compilers.tsv}"
cloud-init status --wait >/dev/null || true
bash $ROOT/harness/remote/apt_pinned.sh install $GEN loadgen
mkdir -p $ROOT/bin $ROOT/tools $ROOT/results
bash $ROOT/harness/remote/fetch_pinned.sh $GEN oha /usr/local/bin/oha && chmod +x /usr/local/bin/oha
bash $ROOT/harness/remote/fetch_pinned.sh $GEN flamegraph-stackcollapse-perf $ROOT/tools/stackcollapse-perf.pl
bash $ROOT/harness/remote/fetch_pinned.sh $GEN flamegraph-svg $ROOT/tools/flamegraph.pl
if [ "$BUILDER" = "yes" ]; then
  # compilers.tsv: "CHAIN<TAB>download<TAB>NAME" (an official tarball from the downloads table) or
  # "CHAIN<TAB>homebrew<TAB>BREW_COMMIT CORE_COMMIT TAP_COMMIT PACKAGE_VERSION" (crystal-alpha).
  while IFS=$'\t' read -r chain kind source; do
    mkdir -p $ROOT/toolchains/$chain/bin
    if [ "$kind" = "download" ]; then
      bash $ROOT/harness/remote/fetch_pinned.sh $GEN "$source" /tmp/crystal-$chain.tar.gz
      tar -xzf /tmp/crystal-$chain.tar.gz -C $ROOT/toolchains/$chain --strip-components=1
    else
      # Homebrew refuses to run as root: a build user installs it, at the pinned commits, with
      # every bottle checked against the sha256 in its formula (remote/homebrew/, from amber_cli).
      id brewbuild >/dev/null 2>&1 || useradd -m -s /bin/bash brewbuild
      echo 'brewbuild ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/brewbuild
      mkdir -p /home/linuxbrew
      cp $ROOT/harness/remote/homebrew/*.sh /home/brewbuild/
      chown -R brewbuild /home/brewbuild /home/linuxbrew
      read -r brew_commit core_commit tap_commit package_version <<< "$source"
      start=$(date +%s)
      sudo -u brewbuild -H bash -c "cd ~ && bash install_released_crystal_alpha.sh $brew_commit $core_commit $tap_commit $package_version ~/compiler-install.txt" \
        > $ROOT/results/compiler-install-$chain.log 2>&1 || { tail -40 $ROOT/results/compiler-install-$chain.log; exit 1; }
      cp /home/brewbuild/compiler-install.txt $ROOT/results/compiler-install-$chain.txt
      echo "installed $chain in $(( $(date +%s) - start )) s"
      ln -sfn /home/linuxbrew/.linuxbrew/bin/crystal-alpha $ROOT/toolchains/$chain/bin/crystal
    fi
  done < "$GEN/$COMPILERS_FILE"
fi
test -f /root/.ssh/target_key || ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/target_key
# Many-connection cells (section 11a.4): ports, backlog, descriptors, and one memory map per
# fiber stack for the idle-connection holder.
sysctl -q -w net.ipv4.ip_local_port_range="1024 65535" net.core.somaxconn=4096 fs.file-max=400000 vm.max_map_count=262144
if [ -e /proc/sys/net/netfilter/nf_conntrack_max ]; then sysctl -q -w net.netfilter.nf_conntrack_max=262144; fi
echo "loadgen ready builder=$BUILDER"
