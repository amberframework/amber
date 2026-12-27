#!/usr/bin/env bash
set -euo pipefail

# Installs one exact Minecart. Where the release has a binary for this machine,
# it is downloaded and checked against the sha256 below. Every other machine
# builds the release's source commit, which is checked by its Git tree first.
# To move to a new release, update the version, the commit, the tree and the
# sha256 of each archive (the release's SHA256SUMS lists them). Update
# the independent archive and source pins and fixture tag in install_pinned_minecart_test.rb.
minecart_version=2025.11.25.14
minecart_commit=74a421d7e115ec63a926d23cb344987232514f9e
minecart_tree=00df75469b1436582b8e221e2dfca4c416117dea
minecart_release="${MINECART_RELEASE_URL:-https://github.com/crimson-knight/shards/releases/download/v$minecart_version}"
minecart_repository="${MINECART_SOURCE_REPOSITORY:-https://github.com/crimson-knight/shards.git}"
minecart_source_ref="${MINECART_SOURCE_REF:-refs/tags/v$minecart_version}"
install_root="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/amber-pinned-minecart"

case "${MINECART_PLATFORM:-$(uname -s)-$(uname -m)}" in
  Linux-x86_64)
    archive=minecart-linux-x86_64.tar.gz
    archive_sha256=6e588ab8a1e0a1c2981f4108f73e6ce6f7daee7ddfe4182d73836bae12d234f4 ;;
  Darwin-arm64)
    archive=minecart-darwin-arm64.tar.gz
    archive_sha256=ceeabb2dfafaaea68f29efb73379c9ac827ef26b33e3421a7cafd8e9f0480d8b ;;
  *)
    archive=
    archive_sha256= ;;
esac

mkdir -p "$install_root/bin"
if [[ -n "$archive" ]]; then
  if ! curl --fail --silent --show-error --location --retry 3 --connect-timeout 30 --max-time 300 \
    --output "$install_root/$archive" "$minecart_release/$archive"; then
    echo "$archive could not be downloaded from $minecart_release" >&2
    exit 1
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    actual_sha256=$(sha256sum "$install_root/$archive" | cut -d' ' -f1)
  else
    actual_sha256=$(shasum -a 256 "$install_root/$archive" | cut -d' ' -f1)
  fi
  if [[ "$actual_sha256" != "$archive_sha256" ]]; then
    rm -f "$install_root/$archive"
    echo "$archive has sha256 $actual_sha256, expected $archive_sha256" >&2
    exit 1
  fi
  tar -xzf "$install_root/$archive" -C "$install_root/bin" minecart shards-alpha
else
  git -C "$install_root" init -q
  if git -C "$install_root" remote get-url origin >/dev/null 2>&1; then
    git -C "$install_root" remote set-url origin "$minecart_repository"
  else
    git -C "$install_root" remote add origin "$minecart_repository"
  fi
  git -C "$install_root" fetch --depth=1 origin "$minecart_source_ref"
  actual_source=$(git -C "$install_root" log -1 --format='commit %H, tree %T' FETCH_HEAD)
  if [[ "$actual_source" != "commit $minecart_commit, tree $minecart_tree" ]]; then
    echo "The Minecart source is $actual_source, expected commit $minecart_commit, tree $minecart_tree" >&2
    exit 1
  fi

  git -C "$install_root" checkout -q --detach "$minecart_commit"

  # crystal-alpha is preferred; CI runners and Homebrew have stock crystal.
  if [[ -z "${CRYSTAL:-}" ]]; then
    if command -v crystal-alpha >/dev/null 2>&1; then CRYSTAL=crystal-alpha; else CRYSTAL=crystal; fi
  fi
  make -C "$install_root" bin/minecart bin/shards-alpha CRYSTAL="$CRYSTAL"
fi

test -x "$install_root/bin/minecart"
test -x "$install_root/bin/shards-alpha"
"$install_root/bin/minecart" --version | grep -F "Minecart $minecart_version "
"$install_root/bin/shards-alpha" --version | grep -F "Minecart $minecart_version "

if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "$install_root/bin" >> "$GITHUB_PATH"
else
  echo "Add $install_root/bin to PATH to use minecart."
fi
