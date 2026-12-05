#!/usr/bin/env bash
# AC11 local smoke, inside the container once systemd is up: the machine set-up the droplet
# session does (ssh key from the load generator to the target, the self-signed ECDSA certificate
# the generator checks), then remote/run_ac11_cells.rb exactly as on a load generator.
set -euo pipefail
ROOT=/opt/amber-bench
for _ in $(seq 1 60); do
  state=$(systemctl is-system-running 2>/dev/null || true)
  case "$state" in running|degraded) break;; esac
  sleep 1
done
echo "systemd: $(systemctl is-system-running 2>/dev/null || true) ($(systemctl --version | head -1))"
mkdir -p /root/.ssh /run/sshd /var/lib/amber-bench $ROOT/tls $ROOT/results
test -f /root/.ssh/target_key || ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/target_key
cat /root/.ssh/target_key.pub >> /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys
systemctl start ssh.socket 2>/dev/null || systemctl start ssh
ssh -i /root/.ssh/target_key -o BatchMode=yes -o StrictHostKeyChecking=accept-new root@127.0.0.1 true
echo "ssh to the target (127.0.0.1) works"
cd $ROOT/tls
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout game.key -out game.crt -days 3 \
  -subj /CN=amber-game-bench -addext 'subjectAltName=IP:127.0.0.1' 2>/dev/null
cp $ROOT/bin/compiler-version.txt $ROOT/bin/*-build-command.txt $ROOT/bin/binaries.sha256 $ROOT/results/
(cd $ROOT/bin && sha256sum game_relay relay_load) | diff - $ROOT/bin/binaries.sha256 && echo "binaries match their build hashes"
"$ROOT/bin/relay_load" --help > $ROOT/results/relay_load-help.txt 2>&1 || true
timeout "${PAIR_DEADLINE_SECONDS:-1500}" ruby $ROOT/harness/remote/run_ac11_cells.rb $ROOT/game_config.json
