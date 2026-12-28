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
if [[ $1 == -s ]]; then echo "$TEST_SYSTEM"; else echo "$TEST_CPU"; fi
SH
cat > stubs/getconf <<'SH'
#!/bin/bash
if [[ $TEST_SYSTEM == Darwin ]]; then echo getconf >> "$TRACE"; exit 1; fi
[[ $TEST_RUNTIME != missing ]] || exit 1
echo "$TEST_RUNTIME"
SH
cat > stubs/curl <<'SH'
#!/bin/bash
file=$9
case "$file" in
  crystal-alpha-*) release=crystal/releases/download/v1.22.3-incremental-12 ;;
  minecart-*) release=shards/releases/download/v2025.11.25.14 ;;
  *) exit 22 ;;
esac
[[ $# == 10 && ${10} == "https://github.com/crimson-knight/$release/$file" ]] || exit 22
echo "fetch $file" >> "$TRACE"
[[ $file != "$FAULT" ]] || exit 22
printf %s "$file" > "$file"
SH
cat > stubs/sha256sum <<'SH'
#!/bin/bash
echo "hash $1" >> "$TRACE"
case "$1" in
  crystal-alpha-linux-arm64.tar.gz) sha=f51627f67565508d336f69965d27707104c31bdc0097cf5f7672944af0791a24 ;;
  minecart-linux-arm64.tar.gz) sha=a6c9419fc74f415e8fc9de575e90769cbce8ea0aea57e8b30ef8c239e2b73afa ;;
  crystal-alpha-linux-x86_64.tar.gz) sha=2314219e7529f55a2697886e8f571d3d2a61a85bf0233dc91281e9a8d9e5feb8 ;;
  minecart-linux-x86_64.tar.gz) sha=6e588ab8a1e0a1c2981f4108f73e6ce6f7daee7ddfe4182d73836bae12d234f4 ;;
  crystal-alpha-darwin-arm64.tar.gz) sha=823b4904057da677415b4a15b3693a0999d657d2a0df2f411ff20551d8b01359 ;;
  minecart-darwin-arm64.tar.gz) sha=ceeabb2dfafaaea68f29efb73379c9ac827ef26b33e3421a7cafd8e9f0480d8b ;;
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
real_path=$PATH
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
export TEST_SYSTEM=Darwin TEST_CPU=x86_64 TEST_RUNTIME=missing
refused unsupported 'unsupported archive platform: Darwin-x86_64'
[[ ! -s $TRACE ]] || fail_rule "Unsupported host must stop before transfer"
TEST_SYSTEM=Linux
for TEST_CPU in aarch64 x86_64; do
  for TEST_RUNTIME in 'glibc 2.37' missing; do
    refused runtime 'release archives require glibc 2.38 or newer'
    [[ ! -s $TRACE ]] || fail_rule "Linux runtime must be checked before transfer"
  done
done
TEST_CPU=aarch64
TEST_RUNTIME='glibc 2.38'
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
accepted() {
  local first="crystal-alpha-$1.tar.gz" second="minecart-$1.tar.gz" bin
  : > "$TRACE"
  bash "$installer" || fail_rule "Release pair: valid $1 must install"
  [[ $(cat "$TRACE") == "$(printf 'fetch %s\nhash %s\nfetch %s\nhash %s\nextract %s\nextract %s' "$first" "$first" "$second" "$second" "$first" "$second")" ]] || fail_rule "Verify both digests before extraction, check glibc only on Linux"
  bin=$(cat "$GITHUB_PATH")
  [[ $(readlink "$bin/crystal") == crystal-alpha && $(readlink "$bin/shards") == shards-alpha ]] || fail_rule "Compiler and package-manager aliases must target their own commands"
  [[ -x $bin/crystal && -x $bin/shards && -x $bin/minecart ]] || fail_rule "Published tools must be executable"
  [[ $(cat "$GITHUB_ENV") == "CRYSTAL=crystal-alpha
COMPILER_SHA256=$2" ]] || fail_rule "Published compiler identity must match the archive"
  rm "$GITHUB_PATH" "$GITHUB_ENV"
}
export FAULT=valid
accepted linux-arm64 f51627f67565508d336f69965d27707104c31bdc0097cf5f7672944af0791a24
TEST_CPU=x86_64
accepted linux-x86_64 2314219e7529f55a2697886e8f571d3d2a61a85bf0233dc91281e9a8d9e5feb8
TEST_SYSTEM=Darwin
TEST_CPU=arm64
TEST_RUNTIME=missing
accepted darwin-arm64 823b4904057da677415b4a15b3693a0999d657d2a0df2f411ff20551d8b01359
echo 'Publication: 27 independent refusals and three valid pairs passed'

# Match the image's no-curl path. Use a real digest command on fixture bytes.
(
  unset -f curl
  mkdir "$root/helper"
  cd -P "$root/helper"
  PATH=$real_path
  if command -v sha256sum >/dev/null; then
    ln -s "$(command -v sha256sum)" sha256sum
  else
    ln -s "$(command -v shasum)" shasum
  fi
  export CHECKSUM=ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
  export URL=https://example.invalid/fixture.tar.gz
  cat > timeout <<'SH'
#!/bin/bash
printf '%s\n' "$@" > arguments
[[ $# == 8 && $1 == 300 && $2 == /usr/lib/apt/apt-helper && $3 == -o &&
   $4 == Acquire::Retries=2 && $5 == download-file && $6 == "$URL" &&
   $7 == "$PWD/fixture.tar.gz" && $8 == "SHA256:$CHECKSUM" ]] || exit 64
printf '%s\n' "$REPLY_BYTES" >> "$TRACE"
[[ $REPLY_BYTES != missing ]] || exit 1
printf %s "$REPLY_BYTES" > "$7"
SH
  chmod +x timeout
  export PATH="$PWD"
  if command -v curl >/dev/null; then fail_rule 'Container test requires the helper route'; fi
  for REPLY_BYTES in missing abd abc; do
    export REPLY_BYTES
    : > arguments
    : > "$TRACE"
    status=0
    actual=$(fetch_archive "$URL" "$CHECKSUM" 2>&1) || status=$?
    [[ $(< "$TRACE") == "$REPLY_BYTES" ]] || fail_rule "Use the exact apt-helper download command ($REPLY_BYTES): $actual, args: $(<arguments), trace: $(<"$TRACE")"
    case "$REPLY_BYTES" in
      missing) expected='fixture.tar.gz: download failed'; code=1 ;;
      abd) expected='fixture.tar.gz: SHA-256 mismatch'; code=1 ;;
      abc) expected="$CHECKSUM  fixture.tar.gz"; code=0 ;;
    esac
    [[ $actual == "$expected" && $status == "$code" ]] || fail_rule "Container transfer: expected $code and $expected, got $status and $actual"
  done
)
echo 'Three container download cases passed'
