#!/usr/bin/env bash
# Installs crystal-alpha and minecart from pinned Homebrew, as a user Homebrew accepts (not root).
# crystal-alpha comes through harness/remote/homebrew/install_released_crystal_alpha.sh, exactly as
# the harness installs D-new; minecart comes from the amberframework/amber_cli tap at its pinned
# commit, poured from its bottle, whose sha256 Homebrew checks against the formula.
#   install_toolchain.sh HOMEBREW_DIR BREW_COMMIT CORE_COMMIT AGENT_TAP_COMMIT COMPILER_VERSION \
#                        AMBER_CLI_TAP_URL AMBER_CLI_TAP_COMMIT MINECART_VERSION EVIDENCE_FILE
set -euo pipefail
homebrew_dir="$1"; brew_commit="$2"; core_commit="$3"; agent_tap_commit="$4"; compiler_version="$5"
amber_cli_tap_url="$6"; amber_cli_tap_commit="$7"; minecart_version="$8"; evidence_file="$9"

bash "$homebrew_dir/install_released_crystal_alpha.sh" "$brew_commit" "$core_commit" "$agent_tap_commit" \
  "$compiler_version" "$evidence_file"

# shellcheck source=../../harness/remote/homebrew/homebrew_pinned.sh
. "$homebrew_dir/homebrew_pinned.sh"
eval "$("$HOMEBREW_PINNED_PREFIX/bin/brew" shellenv)"
homebrew_pin_tap amberframework/amber_cli "$amber_cli_tap_url" "$amber_cli_tap_commit"
homebrew_install_pinned amberframework/amber_cli/minecart
installed="$(brew list --versions minecart)"
if [[ "$installed" != "minecart $minecart_version" ]]; then
  echo "installed: $installed; expected minecart $minecart_version" >&2
  exit 1
fi
{
  echo "amber_cli_tap_commit=$(git -C "$(brew --repository amberframework/amber_cli)" rev-parse HEAD)"
  echo "minecart=$installed"
} >> "$evidence_file"
homebrew_record_bottles "$evidence_file" amberframework/amber_cli/minecart
