#!/usr/bin/ruby
# One-target check of remote/setup_target.sh's timer quieting: one $4 droplet in its own VPC,
# tagged amber-capacity and amber-capacity-<scope>; the real setup_target.sh runs on it, then the
# timers, the masks and the journal are read back. destroy_everything always runs.
# Usage (from round28/): /usr/bin/ruby harness/smoke/check_quiet_timers.rb harness AC11/<folder>
# Evidence of the first use: AC11/ac11f3-timercheck/ (attempt1 found droplet-agent-update.timer unmaskable).
harness = File.expand_path(ARGV.fetch(0))
out_dir = File.expand_path(ARGV.fetch(1))
require File.join(harness, "round28")
$scope = "ac11f3check-#{Time.now.utc.strftime("%Y%m%d%H%M")}"
FileUtils.mkdir_p(File.join(out_dir, "cleanup"))
File.write(File.join(out_dir, "cleanup", "doctl-account-before.txt"),
           "checked_at #{Time.now.utc.iso8601}\n$ doctl compute droplet list\n#{run!("doctl", "compute", "droplet", "list", "--format", "ID,Name,Status,Tags")}")
generated = File.join(ENV.fetch("CLAUDE_JOB_DIR", "/tmp") + "/tmp", "round28-generated-#{$scope}")
render_generated(generated, compilers: [])
begin
  vpc = create_vpc($scope, "nyc1")
  expiry = (Time.now.utc + 3600).strftime("%Y%m%d%H%M")
  droplet = create_droplet("#{TAG}-#{$scope}-target-exp#{expiry}", "s-1vcpu-512mb-10gb", "nyc1", vpc["id"])
  wait_for_ssh(droplet)
  push_harness(droplet, generated)
  log "running setup_target.sh"
  File.write(File.join(out_dir, "setup-target.log"), ssh!(droplet["public_ip"], "bash /opt/amber-bench/harness/remote/setup_target.sh 2>&1; echo setup_target_exit=$?"))
  readback = ssh!(droplet["public_ip"], <<~SH)
    echo "== read back $(date -u +%Y-%m-%dT%H:%M:%SZ), uptime $(cut -d' ' -f1 /proc/uptime) s"
    echo '$ systemctl list-timers --all'; systemctl list-timers --all --no-pager
    echo '$ systemctl is-enabled / is-active of the named units'
    for u in fwupd-refresh.timer fwupd.service apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service motd-news.timer man-db.timer; do
      echo "$u enabled=$(systemctl is-enabled $u 2>&1) active=$(systemctl is-active $u 2>&1)"; done
    echo '$ systemctl start fwupd.service (a masked unit refuses)'; systemctl start fwupd.service 2>&1 || true
    echo '$ running services'; systemctl list-units --type=service --state=running --no-pager --no-legend
    echo '$ snap list'; snap list 2>&1 || true
    echo '$ free -m'; free -m
    echo '$ journalctl -b --no-pager | grep -iE "fwupd|apt-daily|unattended|oom" (last 40)'
    journalctl -b --no-pager | grep -iE "fwupd|apt-daily|unattended|oom" | tail -40
  SH
  File.write(File.join(out_dir, "readback.txt"), readback)
  puts readback
ensure
  destroy_everything(out_dir)
  File.write(File.join(out_dir, "cleanup", "doctl-account-after.txt"),
             "checked_at #{Time.now.utc.iso8601}\n$ doctl compute droplet list\n#{run!("doctl", "compute", "droplet", "list", "--format", "ID,Name,Status,Tags")}\n" \
             "$ doctl vpcs list (amber-capacity-*)\n#{doctl_json("vpcs", "list").select { |v| v["name"].start_with?(TAG) }.map { |v| v["name"] }.join("\n")}\n")
  FileUtils.rm_rf(generated)
end
