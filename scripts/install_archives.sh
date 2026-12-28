#!/usr/bin/env bash
# Installs the two published CI tools into a fresh, versioned prefix.
set -euo pipefail

archive_platform() {
  case "${1-}-${2-}" in
    Darwin-arm64) echo darwin-arm64 ;;
    Linux-x86_64) echo linux-x86_64 ;;
    Linux-arm64|Linux-aarch64) echo linux-arm64 ;;
    *) echo "unsupported archive platform: ${1-}-${2-}" >&2; return 1 ;;
  esac
}

check_runtime() {
  if [[ ! ${1-} =~ ^glibc\ ([0-9]+)\.([0-9]+)$ ]] ||
     ! (( 10#${BASH_REMATCH[1]} > 2 || (10#${BASH_REMATCH[1]} == 2 && 10#${BASH_REMATCH[2]} >= 38) )); then
    echo "release archives require glibc 2.38 or newer" >&2
    return 1
  fi
}

fetch_archive() {
  local url=$1 expected=$2 file=${1##*/} actual
  if command -v curl >/dev/null; then
    curl -fsSL --retry 2 --connect-timeout 20 --max-time 120 -o "$file" "$url" ||
      { echo "$file: download failed" >&2; return 1; }
  else
    # The digest-pinned Crystal image supplies apt-helper in place of curl.
    timeout 300 /usr/lib/apt/apt-helper -o Acquire::Retries=2 download-file "$url" "$PWD/$file" "SHA256:$expected" ||
      { echo "$file: download failed" >&2; return 1; }
  fi
  if command -v sha256sum >/dev/null; then
    actual=$(sha256sum "$file")
  else
    actual=$(shasum -a 256 "$file")
  fi
  [[ ${actual%% *} == "$expected" ]] ||
    { echo "$file: SHA-256 mismatch" >&2; return 1; }
  echo "$actual"
}

check_version() {
  local output
  if ! output=$("./$1" --version) || [[ $output != "$2 "* ]]; then
    echo "$1: version mismatch" >&2
    return 1
  fi
  echo "$output"
}

install_archives() (
  for field in RUNNER_TEMP GITHUB_PATH GITHUB_ENV; do
    [[ -n ${!field:-} ]] || { echo "missing $field" >&2; exit 1; }
  done
  target=$(archive_platform "$(uname -s)" "$(uname -m)")
  if [[ $target == linux-* ]]; then check_runtime "$(getconf GNU_LIBC_VERSION || :)"; fi
  case $target in
    darwin-arm64)
      compiler=823b4904057da677415b4a15b3693a0999d657d2a0df2f411ff20551d8b01359
      minecart=ceeabb2dfafaaea68f29efb73379c9ac827ef26b33e3421a7cafd8e9f0480d8b ;;
    linux-arm64)
      compiler=f51627f67565508d336f69965d27707104c31bdc0097cf5f7672944af0791a24
      minecart=a6c9419fc74f415e8fc9de575e90769cbce8ea0aea57e8b30ef8c239e2b73afa ;;
    linux-x86_64)
      compiler=2314219e7529f55a2697886e8f571d3d2a61a85bf0233dc91281e9a8d9e5feb8
      minecart=6e588ab8a1e0a1c2981f4108f73e6ce6f7daee7ddfe4182d73836bae12d234f4 ;;
  esac
  version=1.22.3-incremental-12
  root=$(mktemp -d "${RUNNER_TEMP:?}/archives.XXXXXXXX")
  cd "$root"
  base=https://github.com/crimson-knight
  fetch_archive "$base/crystal/releases/download/v$version/crystal-alpha-$target.tar.gz" "$compiler"
  fetch_archive "$base/shards/releases/download/v2025.11.25.14/minecart-$target.tar.gz" "$minecart"
  prefix="$root/agent-crystal/$version"
  mkdir -p "$prefix"
  tar xzf "crystal-alpha-$target.tar.gz" -C "$prefix"
  # Linux arm64 tar members start with ./, the other releases use bare names.
  tar xzf "minecart-$target.tar.gz" -C "$prefix/bin"
  rm "crystal-alpha-$target.tar.gz" "minecart-$target.tar.gz"
  [[ -f $prefix/SOURCE_COMMIT.txt && -r $prefix/SOURCE_COMMIT.txt && $(cat "$prefix/SOURCE_COMMIT.txt") == add764b787a6a1af0f31003e0e1c1cf263382b0e ]] ||
    { echo "crystal-alpha: source commit mismatch" >&2; exit 1; }
  cd "$prefix/bin"
  ln -s crystal-alpha crystal
  ln -s shards-alpha shards
  check_version crystal-alpha 'Crystal 1.22.3'
  check_version minecart 'Minecart 2025.11.25.14'
  check_version shards-alpha 'Minecart 2025.11.25.14'
  echo "$PWD" >> "${GITHUB_PATH:?}"
  echo "CRYSTAL=crystal-alpha" >> "${GITHUB_ENV:?}"
  echo "COMPILER_SHA256=$compiler" >> "$GITHUB_ENV"
)

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then install_archives; fi
