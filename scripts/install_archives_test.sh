#!/usr/bin/env bash
# Every host class, including each missing coordinate, has exactly one outcome.
set -euo pipefail
source "$(dirname "$0")/install_archives.sh"
for system in Linux Darwin FreeBSD ''; do
  for cpu in arm64 aarch64 x86_64 i686 ''; do
    status=0
    result=$(archive_platform "$system" "$cpu" 2>&1) || status=$?
    case "$system-$cpu" in
      Linux-arm64|Linux-aarch64) expected=linux-arm64 ;;
      Darwin-arm64) expected=darwin-arm64 ;;
      Linux-x86_64) expected=linux-x86_64 ;;
      *) expected="unsupported archive platform: $system-$cpu" ;;
    esac
    want=0
    if [[ $expected == unsupported* ]]; then want=1; fi
    [[ $status == "$want" && $result == "$expected" ]] ||
      { echo "Release pair: $system-$cpu must select $expected" >&2; exit 1; }
  done
done
check_runtime 'glibc 2.38'
check_runtime 'glibc 2.39'
check_runtime 'glibc 3.0'
for runtime in 'glibc 2.37' 'glibc 1.99' 'glibc 2.x' 'musl 2.38' ''; do
  status=0
  result=$(check_runtime "$runtime" 2>&1) || status=$?
  [[ $status == 1 && $result == 'release archives require glibc 2.38 or newer' ]]
done
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
cd "$root"
export RUNNER_TEMP=$root GITHUB_PATH=$root/paths GITHUB_ENV=$root/env
# Exercise each file with matched, changed and missing bytes.
curl() { [[ $payload != missing ]] && printf %s "$payload" > "${9}"; }
for file in crystal-alpha minecart; do
  payload=abc
  fetch_archive "https://example.invalid/$file" ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
  for payload in abd missing; do
    status=0
    result=$(fetch_archive "https://example.invalid/$file" ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad 2>&1) || status=$?
    reason='SHA-256 mismatch'
    if [[ $payload == missing ]]; then reason='download failed'; fi
    [[ $status == 1 && $result == "$file: $reason" && ! -e $GITHUB_PATH && ! -e $GITHUB_ENV ]]
  done
done
echo 'Release pair: 20 hosts, 8 runtimes and 6 transfers passed'
