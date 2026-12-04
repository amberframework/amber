#!/usr/bin/env bash
# Installs the released compiler (crystal-alpha, the agent-crystal formula) from
# pinned sources. The release workflow and the vision gate share this installer:
#   1. Homebrew itself at a pinned Homebrew/brew commit (installed at that commit
#      where the runner has none, as on ubuntu-24.04-arm), and homebrew/core at a
#      pinned commit with HOMEBREW_NO_INSTALL_FROM_API=1, so LLVM and every other
#      dependency come at the version and bottle sha256 committed there
#      (scripts/homebrew_pinned.sh);
#   2. the crimson-knight/agent-crystal tap at a pinned commit, whose formula must
#      name the expected version;
#   3. agent-crystal and its dependencies poured from their bottles; Homebrew checks
#      each bottle against the sha256 in its formula and refuses a mismatch, and
#      --force-bottle makes a missing bottle fail instead of building from source;
#   4. pcre2, only when INSTALL_PCRE2_CONTROL=1, for the vision gate's positive
#      control (-Duse_pcre2). Release builds leave it unset.
#
# COMPILER_VERSION is the installed package version: the formula version, plus
# _<revision> when the formula has a revision (1.22.3-incremental-8_2 is version
# 1.22.3-incremental-8, revision 2), as `brew list --versions` and the keg folder show it.
#
# usage: install_released_crystal_alpha.sh BREW_COMMIT CORE_COMMIT TAP_COMMIT COMPILER_VERSION EVIDENCE_FILE
set -euo pipefail

brew_commit="$1"
core_commit="$2"
tap_commit="$3"
compiler_version="$4"
evidence_file="$5"
tap=crimson-knight/agent-crystal
formula="$tap/agent-crystal"

# shellcheck source=scripts/homebrew_pinned.sh
. "$(cd "$(dirname "$0")" && pwd)/homebrew_pinned.sh"

homebrew_setup "$brew_commit" "$core_commit"
homebrew_pin_tap "$tap" https://github.com/crimson-knight/homebrew-agent-crystal "$tap_commit"
tap_repository="$(brew --repository "$tap")"
formula_file="$tap_repository/Formula/agent-crystal.rb"
formula_version="$compiler_version"
formula_revision=""
if [[ "$compiler_version" =~ ^(.+)_([1-9][0-9]*)$ ]]; then
  formula_version="${BASH_REMATCH[1]}"
  formula_revision="${BASH_REMATCH[2]}"
fi
if ! grep -Fxq "  version \"$formula_version\"" "$formula_file"; then
  echo "the formula at $tap_commit does not name version $formula_version" >&2
  grep -n '^  version' "$formula_file" >&2 || true
  exit 1
fi
if [[ -n "$formula_revision" ]] && ! grep -Fxq "  revision $formula_revision" "$formula_file"; then
  echo "the formula at $tap_commit does not name revision $formula_revision" >&2
  grep -n '^  revision' "$formula_file" >&2 || true
  exit 1
fi
if brew trust --help >/dev/null 2>&1; then
  brew trust --formula "$formula"
fi

formulae=("$formula")
if [[ "${INSTALL_PCRE2_CONTROL:-0}" == 1 ]]; then
  formulae+=(pcre2)
fi
homebrew_install_pinned "${formulae[@]}"
installed="$(brew list --versions agent-crystal)"
if [[ "$installed" != "agent-crystal $compiler_version" ]]; then
  echo "installed: $installed; expected agent-crystal $compiler_version" >&2
  exit 1
fi

crystal_version="$(crystal-alpha --version)"
if [[ "$crystal_version" != *"Crystal ${compiler_version%%-*} "* ]]; then
  echo "crystal-alpha --version does not name Crystal ${compiler_version%%-*}: $crystal_version" >&2
  exit 1
fi
keg_binary="$(brew --cellar agent-crystal)/$compiler_version/libexec/agent-crystal-bin"
test -x "$keg_binary"

{
  echo "tap_commit=$(git -C "$tap_repository" rev-parse HEAD)"
  echo "agent_crystal=$installed"
  echo "bottle_sha256_in_formula:"
  grep -E 'sha256 ' "$tap_repository/Formula/agent-crystal.rb"
  echo "crystal_alpha=$(command -v crystal-alpha)"
  echo "crystal_alpha_binary=$keg_binary"
  if command -v sha256sum >/dev/null 2>&1; then
    echo "crystal_alpha_binary_sha256=$(sha256sum "$keg_binary" | cut -d' ' -f1)"
  else
    echo "crystal_alpha_binary_sha256=$(shasum -a 256 "$keg_binary" | cut -d' ' -f1)"
  fi
  echo "crystal_alpha_version=$(echo "$crystal_version" | tr '\n' ' ')"
} > "$evidence_file"
homebrew_record_bottles "$evidence_file" "${formulae[@]}"
cat "$evidence_file"
