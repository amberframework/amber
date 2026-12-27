#!/usr/bin/env bash
# A fixture compile cleans old entries in its cache. Keep those builds away
# from the suite objects, retaining any cache a fixture explicitly chose.
set -euo pipefail
if [[ -z "${GITHUB_WORKSPACE:-}" ]]; then
  echo "Missing fixture workspace" >&2
  exit 2
fi
if [[ "${CRYSTAL_CACHE_DIR:-}" == "$GITHUB_WORKSPACE/compiler-work" ]]; then
  export CRYSTAL_CACHE_DIR="$GITHUB_WORKSPACE/fixture-work"
fi
export CRYSTAL=crystal
exec crystal "$@"
