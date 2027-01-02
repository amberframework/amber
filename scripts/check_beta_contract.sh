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
candidate_files=(docs/release-candidate-1/install.md docs/release-candidate-1/first-app.md docs/release-candidate-1/upgrade.md docs/release-candidate-1/known-issues.md docs/release-candidate-1/testing.md)

# A search in a missing or empty file finds nothing, which reads like a clean
# page. So every page has to be there, with text, before any search.
for doc in "${files[@]}" "${candidate_files[@]}"; do
  if ! [ -f "$doc" ] || ! [ -r "$doc" ] || ! [ -s "$doc" ]; then
    echo "$doc is missing, empty or not readable" >&2
    exit 1
  fi
done

# refuse_text MESSAGE GREP_ARGUMENTS...: only grep's status 1, "searched and
# found nothing", passes. Status 0 is a match, and any other a failed search.
refuse_text() {
  local message="$1" status=0
  shift
  grep "$@" || status=$?
  case "$status" in
    0) echo "$message" >&2; exit 1 ;;
    1) ;;
    *) echo "grep could not search (status ${status}): $message" >&2; exit 1 ;;
  esac
}

require_text() {
  if ! grep -qF -- "$2" "$1"; then
    echo "$1 does not contain: $2" >&2
    exit 1
  fi
}

# One guide holds the install commands. Every entry page links to it and to
# the first app.
install_guide=docs/release-candidate-1/install.md
first_app_guide=docs/release-candidate-1/first-app.md
for doc in README.md docs/README.md docs/getting-started.md docs/beta-installation.md docs/migration-guide.md; do
  # Links are relative: pages inside docs/ leave that folder's name out.
  prefix=docs/
  if [ "$doc" = README.md ]; then prefix=; fi
  require_text "$doc" "](${install_guide#"$prefix"})"
  require_text "$doc" "](${first_app_guide#"$prefix"})"
done
# Homebrew 7 loads formulae from non-official taps only after they are trusted,
# so the install block taps both taps and trusts the three formulae before
# installing. Each line must appear whole and in this order.
# require_ordered_lines comes from scripts/ordered_lines.sh; run its boundary
# cases first so a broken matcher cannot pass the docs.
"$(dirname "$0")/ordered_lines_test.sh"
. "$(dirname "$0")/ordered_lines.sh"
require_ordered_lines "$install_guide" \
  'brew tap crimson-knight/agent-crystal' \
  'brew tap amberframework/amber_cli' \
  'brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli' \
  'brew install amberframework/amber_cli/amber_cli'
require_text docs/getting-started.md "version: ${shard_version}"

# The archive commands name one CLI release. The text around them, and the
# first app's page, name the same one.
cli_version="$(sed -n 's/^version=v//p' "$install_guide")"
if ! [[ "$cli_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "$install_guide has no single CLI release in its archive commands (found '${cli_version}')" >&2
  exit 1
fi
require_text "$install_guide" "Amber CLI **${cli_version}**"
require_text "$install_guide" "names ${cli_version} before installing"
require_text "$install_guide" "amber_cli/releases/tag/v${cli_version})"
require_text "$install_guide" "for CLI ${cli_version} and"
require_text docs/release-candidate-1/first-app.md "With CLI ${cli_version},"
require_ordered_lines "$install_guide" \
  "version=v${cli_version}" \
  'asset="amber_cli-${platform}.tar.gz"' \
  'curl -fLO "https://github.com/amberframework/amber_cli/releases/download/${version}/${asset}"' \
  'curl -fLO "https://github.com/amberframework/amber_cli/releases/download/${version}/${asset}.sha256"'
# Each platform's check is the whole block, so a comment sign in front of the
# command, or a second command beside it, is a difference.
require_ordered_lines "$install_guide" '**macOS**' '' '```bash' 'shasum -a 256 -c "${asset}.sha256"' '```'
require_ordered_lines "$install_guide" '**Linux**' '' '```bash' 'sha256sum -c "${asset}.sha256"' '```'
refuse_text "Amber V2 must compile with Crystal's default multithreaded runtime" -R -F 'Process.fork' src

# Type-check the public server entry point without starting a listener. The
# runtime condition keeps the call reachable to the compiler. CRYSTAL names
# the compiler (CRYSTAL=crystal-alpha for a local release check); CI runs
# the script where the compiler on PATH is named crystal.
"${CRYSTAL:-crystal}" eval 'require "./src/amber"; Amber::Server.start if ENV["AMBER_COMPILE_SERVER"]?'

refuse_text "Amber beta docs contain a stale install or dependency instruction" \
  -Ein 'crimson-knight/(amber|grant|gemma)|amberframework/amber-cli|brew install amber-cli|brew install amber_cli|branch: v2-dev|docs\.amberframework\.org/amber' "${files[@]}"
# The candidate's guides may name Grant's and Gemma's repositories, which is
# where the two live.
refuse_text "The release candidate's guides contain a stale install or dependency instruction" \
  -Ein 'crimson-knight/amber|amberframework/amber-cli|brew install amber-cli|brew install amber_cli|branch: v2-dev|docs\.amberframework\.org/amber' "${candidate_files[@]}"

echo "Amber framework beta contract checks passed"
