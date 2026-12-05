#!/usr/bin/env bash
# Runs on the $4 target, from setup_target.sh. Usage: quiet_timers.sh before|after
#
# Ubuntu 24.04's background timers start work that takes 100 to 200 MiB in seconds on a 512 MiB
# droplet (session ac11f2-202612051936: fwupd-refresh started fwupd 7 s before pair 3's
# MemAvailable floor tripped). The harness schedules no timer of its own on the target, so every
# timer present here is the image's: this stops and masks each one, and the services they and
# Ubuntu's update machinery start (fwupd, apt-daily, apt-daily-upgrade, unattended-upgrades).
# A timer-started job that is already running (apt-daily, mid-install) is waited for, at most
# 15 minutes, so dpkg is never interrupted.
#
# "before" prints the timer list and stops everything; "after" (once the pinned apt install is
# done) quiets any timer a package added and prints the list again. setup_target.sh's output is
# the session's session/setup-p<k>-target.log, so both lists are kept in the raw data.
set -euo pipefail
PHASE="$1"
NAMED_SERVICES="fwupd.service fwupd-refresh.service apt-daily.service apt-daily-upgrade.service unattended-upgrades.service motd-news.service man-db.service"

print_timers() {
  echo "== systemd timers ($1, $(date -u +%Y-%m-%dT%H:%M:%SZ))"
  echo "\$ systemctl list-timers --all"
  systemctl list-timers --all --no-pager
  echo "\$ systemctl list-unit-files --type=timer --state=enabled"
  systemctl list-unit-files --type=timer --state=enabled --no-pager --no-legend || true
  echo "\$ systemctl list-units --type=service --state=running"
  systemctl list-units --type=service --state=running --no-pager --no-legend
  echo "\$ free -m"
  free -m
}

# Every timer unit systemd knows, loaded or only enabled on disk.
list_of_timers() {
  { systemctl list-units --type=timer --all --no-legend --plain | awk '{print $1}'
    systemctl list-unit-files --type=timer --no-legend | awk '$2 != "masked" && $2 != "static" {print $1}'; } \
    | grep '\.timer$' | sort -u
}

wait_until_idle() {
  local unit="$1" waited=0
  while [ "$(systemctl show -p ActiveState --value "$unit")" = activating ] && [ "$waited" -lt 900 ]; do
    [ "$waited" -eq 0 ] && echo "waiting for $unit to finish (it is running)"
    sleep 5; waited=$((waited + 5))
  done
  [ "$waited" -gt 0 ] && echo "$unit: $(systemctl show -p ActiveState --value "$unit") after ${waited} s"
  return 0
}

# A unit whose file sits in /etc/systemd/system (DigitalOcean's droplet-agent-update.timer) cannot
# be masked; it is disabled instead, which with the stop above leaves it unscheduled. The "after"
# phase checks that no timer is still scheduled either way.
disable_and_mask() {
  local unit="$1"
  systemctl disable "$unit" >/dev/null 2>&1 || true
  if ! systemctl mask "$unit" >/dev/null 2>&1; then
    echo "  $unit: unit file in /etc/systemd/system, disabled (is-enabled: $(systemctl is-enabled "$unit" 2>&1 || true))"
  fi
}

quiet() {
  local timers services unit
  timers=$(list_of_timers)
  services="$NAMED_SERVICES"
  for unit in $timers; do
    services="$services $(systemctl show -p Unit --value "$unit")"
  done
  for unit in $timers; do
    systemctl stop "$unit"
    disable_and_mask "$unit"
  done
  for unit in $(echo "$services" | tr ' ' '\n' | sort -u); do
    [ -z "$unit" ] && continue
    wait_until_idle "$unit"
    systemctl stop "$unit" 2>/dev/null || true
    disable_and_mask "$unit"
  done
  echo "stopped and masked timers: $(echo $timers)"
  echo "stopped and masked services: $(echo "$services" | tr ' ' '\n' | sort -u | tr '\n' ' ')"
}

case "$PHASE" in
  before) print_timers "before, as the image booted"; quiet ;;
  after) quiet; print_timers "after"
         echo "$ systemctl list-timers (active timers only)"; systemctl list-timers --no-pager
         left=$(systemctl list-timers --no-legend --plain | grep -c '\.timer' || true)
         echo "timers still scheduled (active): $left"
         [ "$left" -eq 0 ] || { echo "a timer is still scheduled on the target" >&2; exit 1; } ;;
  *) echo "usage: quiet_timers.sh before|after" >&2; exit 2 ;;
esac
