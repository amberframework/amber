#!/usr/bin/env bash
# Every host class, including each missing coordinate, has exactly one outcome.
set -euo pipefail
installer="$(cd "$(dirname "$0")" && pwd)/install_archives.sh"
source "$installer"
fail_rule() { echo "$1" >&2; exit 1; }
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
check_runtime 'glibc 2.38' || fail_rule 'Supported runtime must pass: 2.38'
check_runtime 'glibc 2.39' || fail_rule 'Supported runtime must pass: 2.39'
check_runtime 'glibc 3.0' || fail_rule 'Supported runtime must pass: 3.0'
for runtime in 'glibc 2.37' 'glibc 1.99' 'glibc 2.x' 'musl 2.38' ''; do
  status=0
  result=$(check_runtime "$runtime" 2>&1) || status=$?
  [[ $status == 1 && $result == 'release archives require glibc 2.38 or newer' ]] || fail_rule 'Linux runtime: unsupported or absent glibc must be refused'
done
status=0
result=$(check_runtime 2>&1) || status=$?
[[ $status == 1 && $result == 'release archives require glibc 2.38 or newer' ]] || fail_rule 'Linux runtime: unsupported or absent glibc must be refused'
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
    [[ $status == 1 && $result == "$file: $reason" ]] || fail_rule "Integrity: expected $file: $reason"
  done
done
echo 'Release pair: 20 hosts, 9 runtimes and 6 transfers passed'

# Run the real entry point with deterministic transfers and tool output. The
# trace proves both hashes are checked before the first extraction.
mkdir "$root/stubs"
cat > stubs/uname <<'SH'
#!/bin/bash
if [[ $1 == -s ]]; then echo Linux; else echo aarch64; fi
SH
printf '#!/bin/bash\necho "glibc 2.38"\n' > stubs/getconf
cat > stubs/curl <<'SH'
#!/bin/bash
file=$9
[[ $file != "$FAULT" ]] || exit 22
printf %s "$file" > "$file"
SH
cat > stubs/sha256sum <<'SH'
#!/bin/bash
echo "hash $1" >> "$TRACE"
case "$1" in
  crystal-alpha-linux-arm64.tar.gz) sha=f51627f67565508d336f69965d27707104c31bdc0097cf5f7672944af0791a24 ;;
  minecart-linux-arm64.tar.gz) sha=a6c9419fc74f415e8fc9de575e90769cbce8ea0aea57e8b30ef8c239e2b73afa ;;
  *) exit 7 ;;
esac
if [[ $FAULT == "hash-$1" ]]; then sha=bad; fi
echo "$sha  $1"
SH
cat > stubs/tar <<'SH'
#!/bin/bash
set -eu
echo "extract $2" >> "$TRACE"
dest=$4
if [[ $2 == crystal-alpha-* ]]; then
  mkdir -p "$dest/bin"
  if [[ $FAULT != missing ]]; then echo add764b787a6a1af0f31003e0e1c1cf263382b0e > "$dest/SOURCE_COMMIT.txt"; fi
  if [[ $FAULT == commit ]]; then echo wrong > "$dest/SOURCE_COMMIT.txt"; fi
  if [[ $FAULT == directory ]]; then rm "$dest/SOURCE_COMMIT.txt"; mkdir "$dest/SOURCE_COMMIT.txt"; fi
  dest="$dest/bin"
  tools=crystal-alpha
else
  tools="minecart shards-alpha"
fi
for tool in $tools; do
  version="Minecart 2025.11.25.14 [fixture]"
  if [[ $tool == crystal-alpha ]]; then version="Crystal 1.22.3 (fixture)"; fi
  if [[ $FAULT == "$tool" ]]; then version="wrong"; fi
  if [[ $FAULT == "adjacent-$tool" ]]; then
    if [[ $tool == crystal-alpha ]]; then version="Crystal 1.22.30 (fixture)"; else version="Minecart 2025.11.25.140 (fixture)"; fi
  fi
  printf '#!/bin/bash\necho "%s"\n' "$version" > "$dest/$tool"
  if [[ $FAULT == "exit-$tool" ]]; then echo 'exit 42' >> "$dest/$tool"; fi
  chmod +x "$dest/$tool"
done
SH
chmod +x stubs/*
export TRACE=$root/trace PATH="$root/stubs:$PATH"
first=crystal-alpha-linux-arm64.tar.gz
second=minecart-linux-arm64.tar.gz
refused() {
  local expected=$2 status=0
  export FAULT=$1
  : > "$TRACE"
  if [[ $1 == empty-* ]]; then
    env "${1#empty-}=" bash "$installer" > output 2> error || status=$?
  elif [[ $1 == GITHUB_* || $1 == RUNNER_TEMP ]]; then
    env -u "$1" bash "$installer" > output 2> error || status=$?
  else
    bash "$installer" > output 2> error || status=$?
  fi
  [[ $status == 1 && $(cat error) == "$expected" && ! -e $GITHUB_PATH && ! -e $GITHUB_ENV ]] ||
    { echo "Publication refused for $1: expected $expected, got $(cat error)" >&2; exit 1; }
}
for field in RUNNER_TEMP GITHUB_PATH GITHUB_ENV; do
  refused "$field" "missing $field"
  [[ ! -s $TRACE ]] || fail_rule "Missing $field must stop before hashing"
  refused "empty-$field" "missing $field"
  [[ ! -s $TRACE ]] || fail_rule "Empty $field must stop before hashing"
done
for file in "$first" "$second"; do
  refused "$file" "$file: download failed"
  if grep -q extract "$TRACE"; then fail_rule "Integrity: refused $file must prevent extraction"; fi
  refused "hash-$file" "$file: SHA-256 mismatch"
  if grep -q extract "$TRACE"; then fail_rule "Integrity: refused $file must prevent extraction"; fi
done
refused directory 'crystal-alpha: source commit mismatch'
refused missing 'crystal-alpha: source commit mismatch'
refused commit 'crystal-alpha: source commit mismatch'
for tool in crystal-alpha minecart shards-alpha; do
  refused "$tool" "$tool: version mismatch"
  refused "adjacent-$tool" "$tool: version mismatch"
  refused "exit-$tool" "$tool: version mismatch"
done
: > "$TRACE"
FAULT=valid bash "$installer"
[[ $(cat "$TRACE") == "$(printf 'hash %s\nhash %s\nextract %s\nextract %s' "$first" "$second" "$first" "$second")" ]] || fail_rule "Both digests must precede both extractions"
bin=$(cat "$GITHUB_PATH")
[[ -x $bin/crystal && -x $bin/shards && -x $bin/minecart ]] || fail_rule "Published tools must be executable"
[[ $(cat "$GITHUB_ENV") == "CRYSTAL=crystal-alpha
COMPILER_SHA256=f51627f67565508d336f69965d27707104c31bdc0097cf5f7672944af0791a24" ]] || fail_rule "Published compiler identity must match the archive"
echo 'Publication: 22 independent refusals and one valid pair passed'
