#!/usr/bin/env bash
# Installs a role's apt packages at exactly the versions in the lock, after checking each
# package's SHA256 in the signed archive index against the lock. Fails closed on any mismatch
# or on any package apt would add that the lock does not list.
# The driver renders the lock into plain text first, so this needs nothing beyond the base image:
#   GEN/apt-ROLE.txt         "pkg=version sha256" per line
#   GEN/apt-wanted-ROLE.txt  one package name per line (resolve mode)
#   apt_pinned.sh install GEN ROLE
#   apt_pinned.sh resolve GEN ROLE   (prints "pkg=version sha256" for the closure apt installs today)
set -euo pipefail
MODE="$1"; GEN="$2"; ROLE="$3"
export DEBIAN_FRONTEND=noninteractive
KERNEL="$(uname -r)"
apt-get update -qq
dpkg-query -W -f='${Package}=${Version}\n' | sort > /tmp/apt-before.txt

# awk reads to the end (no early exit), so apt-cache never takes SIGPIPE under pipefail.
index_sha256() { apt-cache show "$1" 2>/dev/null | awk '/^SHA256:/ && !found {print $2; found = 1}'; }

if [ "$MODE" = "resolve" ]; then
  wanted=$(sed "s/KERNEL/$KERNEL/" "$GEN/apt-wanted-$ROLE.txt")
  apt-get install -y -qq --no-install-recommends $wanted >&2
  for name in $wanted; do
    status=$(dpkg-query -W -f='${Status}' "$name" 2>/dev/null || true)
    echo "# wanted $name: ${status:-not installed} $(apt-cache policy "$name" | awk '/Candidate/ {print "candidate=" $2}')"
    [ "$status" = "install ok installed" ] || { echo "wanted package $name did not install" >&2; exit 1; }
  done
  dpkg-query -W -f='${Package}=${Version}\n' | sort > /tmp/apt-after.txt
  comm -13 /tmp/apt-before.txt /tmp/apt-after.txt | while read -r spec; do
    echo "$spec $(index_sha256 "$spec")"
  done
  exit 0
fi

specs=()
while read -r spec sha; do
  [ -z "$spec" ] && continue
  got="$(index_sha256 "$spec")"
  if [ "$got" != "$sha" ]; then echo "apt pin mismatch: $spec index=$got lock=$sha" >&2; exit 1; fi
  specs+=("$spec")
done < "$GEN/apt-$ROLE.txt"
[ "${#specs[@]}" -gt 0 ] || { echo "lock has no apt packages for $ROLE; run round28.rb resolve" >&2; exit 1; }
apt-get install -y -qq --no-install-recommends --allow-downgrades "${specs[@]}" >/dev/null
dpkg-query -W -f='${Package}=${Version}\n' | sort > /tmp/apt-after.txt
extra=$(comm -13 /tmp/apt-before.txt /tmp/apt-after.txt | grep -vxF -f <(printf '%s\n' "${specs[@]}") || true)
if [ -n "$extra" ]; then echo "apt installed packages the lock does not list:" >&2; echo "$extra" >&2; exit 1; fi
for deb in /var/cache/apt/archives/*.deb; do sha256sum "$deb"; done > /tmp/apt-debs.sha256 2>/dev/null || true
echo "apt pinned install ok: ${#specs[@]} packages"
