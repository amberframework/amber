#!/usr/bin/env bash
# Builds the pinned Minecart (shards-alpha) from source and puts it on PATH.
#
# Stock shards ignores shard.lock's `checksum:` lines; Minecart verifies them,
# so CI installs with Minecart once to make a wrong checksum fail the build.
# The source is fetched at the v2025.11.25.10 tag and must be the pinned
# commit with the pinned Git tree, the same pin amber_cli's CI uses (its
# published source asset, minecart-source-2025.11.25.10.tar.gz, has sha256
# fc6727f031031eef05da54054a331c8dc004f8fef23878a30f6d43f77c53e671).
#
# usage: scripts/install_pinned_minecart.sh    (CRYSTAL chooses the compiler)
set -euo pipefail

minecart_commit=3f64555a923f8e9f6a61b99d99d81b607a2ff7c4
minecart_tree=23113d32d216c679b4327c6c0b0cc5633ece3397
minecart_repository="${MINECART_SOURCE_REPOSITORY:-https://github.com/crimson-knight/shards.git}"
minecart_source_ref="${MINECART_SOURCE_REF:-refs/tags/v2025.11.25.10}"
install_root="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/amber-pinned-minecart"

mkdir -p "$install_root"
git -C "$install_root" init -q
if git -C "$install_root" remote get-url origin >/dev/null 2>&1; then
  git -C "$install_root" remote set-url origin "$minecart_repository"
else
  git -C "$install_root" remote add origin "$minecart_repository"
fi
git -C "$install_root" fetch -q --depth=1 origin "$minecart_source_ref"
git -C "$install_root" checkout -q --detach FETCH_HEAD
test "$(git -C "$install_root" rev-parse HEAD)" = "$minecart_commit"
test "$(git -C "$install_root" rev-parse 'HEAD^{tree}')" = "$minecart_tree"

make -C "$install_root" bin/minecart CRYSTAL="${CRYSTAL:-crystal}"
"$install_root/bin/minecart" --version | grep -F "Minecart 2025.11.25.10"

if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "$install_root/bin" >> "$GITHUB_PATH"
else
  echo "Add $install_root/bin to PATH to use minecart."
fi
