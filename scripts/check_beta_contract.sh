#!/usr/bin/env bash
set -euo pipefail

shard_version="$(awk '/^version:/ { print $2; exit }' shard.yml)"
source_version="$(sed -n 's/.*VERSION = "\([^"]*\)".*/\1/p' src/amber/version.cr)"
if ! [[ "$shard_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]]; then
  echo "shard.yml has no release version (found '${shard_version}')" >&2
  exit 1
fi
test "$source_version" = "$shard_version"

files=(README.md docs/README.md docs/getting-started.md docs/beta-installation.md docs/migration-guide.md RELEASE_NOTES_V2_BETA8.md)
grep -F 'brew install amberframework/amber_cli/amber_cli' docs/beta-installation.md
# Homebrew 7 loads formulae from non-official taps only after they are trusted,
# so every install block taps both taps and trusts the three formulae before
# installing. Each line must appear whole and in this order.
# require_ordered_lines comes from scripts/ordered_lines.sh; run its boundary
# cases first so a broken matcher cannot pass the docs.
"$(dirname "$0")/ordered_lines_test.sh"
. "$(dirname "$0")/ordered_lines.sh"
for doc in README.md docs/beta-installation.md docs/migration-guide.md; do
  require_ordered_lines "$doc" \
    'brew tap crimson-knight/agent-crystal' \
    'brew tap amberframework/amber_cli' \
    'brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli' \
    'brew install amberframework/amber_cli/amber_cli'
done
grep -F "version: ${shard_version}" docs/getting-started.md
grep -F 'version=v2.0.22' docs/beta-installation.md
grep -F 'git checkout v2.0.22' docs/beta-installation.md
grep -F 'Amber CLI 2.0.22 or newer' docs/getting-started.md docs/migration-guide.md
if grep -R -F 'Process.fork' src; then
  echo "Amber V2 must compile with Crystal's default multithreaded runtime" >&2
  exit 1
fi

# Type-check the public server entry point without starting a listener. The
# runtime condition keeps the call reachable to the compiler. CRYSTAL names
# the compiler (CRYSTAL=crystal-alpha for a local release check); CI runs
# the script where the compiler on PATH is named crystal.
"${CRYSTAL:-crystal}" eval 'require "./src/amber"; Amber::Server.start if ENV["AMBER_COMPILE_SERVER"]?'

if grep -Ein 'crimson-knight/(amber|grant|gemma)|amberframework/amber-cli|brew install amber-cli|brew install amber_cli|branch: v2-dev|docs\.amberframework\.org/amber' "${files[@]}"; then
  echo "Amber beta docs contain a stale install or dependency instruction" >&2
  exit 1
fi

echo "Amber framework beta contract checks passed"
