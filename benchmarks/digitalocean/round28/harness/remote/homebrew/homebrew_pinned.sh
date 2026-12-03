# Pinned Homebrew for the release workflow and the vision gate. Source it:
#   . scripts/homebrew_pinned.sh
#   homebrew_setup BREW_COMMIT CORE_COMMIT
#   homebrew_pin_tap OWNER/NAME URL COMMIT
#   homebrew_install_pinned FORMULA...
#   homebrew_record_bottles EVIDENCE_FILE FORMULA...
#
# Every formula comes from a fixed commit: Homebrew/brew at BREW_COMMIT, the
# homebrew/core tap at CORE_COMMIT (one commit fetched with depth 1) and each other
# tap at its own commit. HOMEBREW_NO_INSTALL_FROM_API=1 makes Homebrew read those
# formula files instead of the live API, so each dependency's version and bottle
# sha256 are the ones committed at CORE_COMMIT, and Homebrew refuses a bottle whose
# sha256 differs. Installs pour bottles only (--force-bottle), and every formula in
# the closure must end up at its pinned version, poured from its bottle.

export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_ENV_HINTS=1
export HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 HOMEBREW_NO_INSTALL_FROM_API=1

if [[ "$(uname -s)" == Darwin ]]; then
  HOMEBREW_PINNED_PREFIX=/opt/homebrew
  HOMEBREW_PINNED_REPOSITORY=/opt/homebrew
else
  HOMEBREW_PINNED_PREFIX=/home/linuxbrew/.linuxbrew
  HOMEBREW_PINNED_REPOSITORY=/home/linuxbrew/.linuxbrew/Homebrew
fi

homebrew_require_commit() { # commit
  if [[ ! "$1" =~ ^[0-9a-f]{40}$ ]]; then
    echo "not a full 40-hex commit: $1" >&2
    exit 2
  fi
}

homebrew_pin_repository() { # directory url commit
  homebrew_require_commit "$3"
  mkdir -p "$1"
  if [[ ! -d "$1/.git" ]]; then
    git init --quiet "$1"
  fi
  if git -C "$1" remote get-url origin >/dev/null 2>&1; then
    git -C "$1" remote set-url origin "$2"
  else
    git -C "$1" remote add origin "$2"
  fi
  git -C "$1" fetch --quiet --depth=1 origin "$3"
  git -C "$1" checkout --quiet --force --detach FETCH_HEAD
  local head
  head="$(git -C "$1" rev-parse HEAD)"
  if [[ "$head" != "$3" ]]; then
    echo "$1 is at $head, expected $3" >&2
    exit 1
  fi
}

homebrew_setup() { # brew_commit core_commit
  homebrew_require_commit "$1"
  homebrew_require_commit "$2"
  if [[ ! -x "$HOMEBREW_PINNED_PREFIX/bin/brew" ]]; then
    if [[ "$(uname -s)" == Darwin ]]; then
      echo "no Homebrew at $HOMEBREW_PINNED_PREFIX" >&2
      exit 1
    fi
    echo "Installing Homebrew at $1 into $HOMEBREW_PINNED_PREFIX"
    sudo mkdir -p "$HOMEBREW_PINNED_PREFIX"
    sudo chown -R "$(id -u):$(id -g)" /home/linuxbrew
    mkdir -p "$HOMEBREW_PINNED_PREFIX/bin"
    homebrew_pin_repository "$HOMEBREW_PINNED_REPOSITORY" https://github.com/Homebrew/brew "$1"
    ln -sfn ../Homebrew/bin/brew "$HOMEBREW_PINNED_PREFIX/bin/brew"
  fi
  homebrew_pin_repository "$HOMEBREW_PINNED_REPOSITORY" https://github.com/Homebrew/brew "$1"
  eval "$("$HOMEBREW_PINNED_PREFIX/bin/brew" shellenv)"
  homebrew_pin_repository "$HOMEBREW_PINNED_REPOSITORY/Library/Taps/homebrew/homebrew-core" \
    https://github.com/Homebrew/homebrew-core "$2"
  brew --version
  if [[ -n "${GITHUB_PATH:-}" ]]; then
    echo "$HOMEBREW_PINNED_PREFIX/bin" >> "$GITHUB_PATH"
    echo "$HOMEBREW_PINNED_PREFIX/sbin" >> "$GITHUB_PATH"
  fi
  if [[ -n "${GITHUB_ENV:-}" ]]; then
    echo "HOMEBREW_NO_INSTALL_FROM_API=1" >> "$GITHUB_ENV"
  fi
}

homebrew_pin_tap() { # owner/name url commit
  local directory
  directory="$HOMEBREW_PINNED_REPOSITORY/Library/Taps/${1%%/*}/homebrew-${1#*/}"
  homebrew_pin_repository "$directory" "$2" "$3"
  if brew trust --help >/dev/null 2>&1; then
    brew trust --tap "$1" >/dev/null 2>&1 || true
  fi
}

# The formula, its runtime dependencies (topological order) and the formula itself.
homebrew_closure() { # formula...
  local formula
  for formula in "$@"; do
    brew deps --topological "$formula"
    echo "$formula"
  done | awk '!seen[$0]++'
}

# Prints "name pinned installed poured bottle_sha256" for each formula.
homebrew_state() { # formula...
  local tag
  tag="$(brew ruby -e 'puts Utils::Bottles.tag.to_s' | tail -1)"
  brew info --json=v2 "$@" | ruby -rjson -e '
    tag = ARGV[0]
    JSON.parse(STDIN.read)["formulae"].each do |formula|
      pinned = formula["versions"]["stable"]
      pinned += "_#{formula["revision"]}" if formula["revision"].to_i > 0
      installed = formula["installed"].map { |keg| keg["version"] }
      poured = formula["installed"].all? { |keg| keg["poured_from_bottle"] } && !installed.empty?
      files = ((formula["bottle"] || {})["stable"] || {})["files"] || {}
      file = files[tag] || files["all"] || {}
      puts [formula["full_name"], pinned, installed.empty? ? "none" : installed.join(","), poured, file["sha256"] || "none"].join(" ")
    end
  ' "$tag"
}

# Installs each formula and its closure from bottles, then makes every formula in
# the closure match the version pinned at the tap commits (a runner image can carry
# a different version of a dependency), and fails unless all of them do.
homebrew_install_pinned() { # formula...
  local closure state name pinned installed poured sha
  closure="$(homebrew_closure "$@")"
  # A keg the runner image already carries was never checked against the pinned
  # bottle sha256, even when its version matches. Remove every closure member that
  # is installed, so each one is poured, and its bottle hash-checked, in this run.
  # Fetch (and verify) every bottle first: the runner's Homebrew curl can link
  # closure members such as zstd and lz4, and stops working once they are removed.
  # shellcheck disable=SC2086
  brew fetch --force-bottle $closure
  for name in $closure; do
    if brew list --formula --versions "$name" >/dev/null 2>&1; then
      echo "removing preinstalled $name so its pinned bottle is poured and verified"
      brew uninstall --ignore-dependencies --force "$name"
    fi
  done
  brew install --force-bottle "$@"
  # shellcheck disable=SC2086
  state="$(homebrew_state $closure)"
  while read -r name pinned installed poured sha; do
    if [[ "$installed" != "$pinned" || "$poured" != true ]]; then
      echo "reinstalling $name: installed $installed (poured $poured), pinned $pinned"
      brew uninstall --ignore-dependencies --force "$name" || true
      brew install --force-bottle "$name"
    fi
  done <<< "$state"
  # shellcheck disable=SC2086
  state="$(homebrew_state $closure)"
  if [[ "$(wc -l <<< "$state")" -ne "$(wc -l <<< "$closure")" ]]; then
    echo "brew info listed $(wc -l <<< "$state") formulae for a closure of $(wc -l <<< "$closure")" >&2
    return 1
  fi
  local status=0
  while read -r name pinned installed poured sha; do
    if [[ "$installed" != "$pinned" ]]; then
      echo "$name is at $installed, pinned $pinned" >&2
      status=1
    fi
    if [[ "$poured" != true ]]; then
      echo "$name was not poured from its bottle" >&2
      status=1
    fi
    if [[ "$sha" == none ]]; then
      echo "$name has no bottle sha256 for this platform at the pinned commit" >&2
      status=1
    fi
  done <<< "$state"
  echo "$state"
  return "$status"
}

homebrew_record_bottles() { # evidence_file formula...
  local evidence_file="$1"
  shift
  {
    echo "homebrew_commit=$(git -C "$HOMEBREW_PINNED_REPOSITORY" rev-parse HEAD)"
    echo "homebrew_version=$(brew --version | sed -n 1p)"
    echo "homebrew_core_commit=$(git -C "$(brew --repository homebrew/core)" rev-parse HEAD)"
    echo "homebrew_no_install_from_api=$HOMEBREW_NO_INSTALL_FROM_API"
    echo "bottle_tag=$(brew ruby -e 'puts Utils::Bottles.tag.to_s' | tail -1)"
    echo "closure (formula pinned_version installed_version poured_from_bottle bottle_sha256):"
    # shellcheck disable=SC2046
    homebrew_state $(homebrew_closure "$@")
    echo "brew list --formula --versions:"
    brew list --formula --versions
  } >> "$evidence_file"
}
