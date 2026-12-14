#!/usr/bin/env bash
# Check the examples a maintainer copies, including their paired provider pin.
set -euo pipefail
directory=$(mktemp -d "${TMPDIR:-/tmp}/caller-lint.XXXXXXXX")
trap 'rm -rf "$directory"' EXIT
pin=''
for file in contributor-process-pull-request.yml contributor-process.yml; do
  awk -v heading="### \`.github/workflows/$file\`" '
    $0 == heading { found = 1; next }
    found && $0 == "```yaml" { copying = 1; next }
    copying && $0 == "```" { exit }
    copying { print }
  ' .github/CONTRIBUTING.md > "$directory/$file"
  test -s "$directory/$file"
  ref=$(awk '$1 == "uses:" {print $2}' "$directory/$file")
  revision=${ref##*@}
  [[ "$revision" =~ ^[0-9a-f]{40}$ && "$ref" == "amberframework/amber/.github/workflows/$file@$revision" ]] ||
    { echo "Expected a pinned Amber caller for $file." >&2; exit 1; }
  [[ -z "$pin" || "$pin" == "$revision" ]] ||
    { echo "Both callers must pin the same Amber commit." >&2; exit 1; }
  pin=$revision
done
"${1:-actionlint}" .github/workflows/contributor-process*.yml "$directory"/*.yml
echo "Provider workflows and both callers passed actionlint at $pin."
