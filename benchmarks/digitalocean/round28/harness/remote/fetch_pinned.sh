#!/usr/bin/env bash
# Downloads one entry of the lock's "downloads" table and checks its sha256. Fails closed.
# GEN/downloads.tsv holds "name<TAB>url<TAB>sha256" per line, rendered from the lock by the driver.
#   fetch_pinned.sh GEN NAME DEST
set -euo pipefail
GEN="$1"; NAME="$2"; DEST="$3"
url=$(awk -F"\t" -v n="$NAME" '$1 == n {print $2}' "$GEN/downloads.tsv")
want=$(awk -F"\t" -v n="$NAME" '$1 == n {print $3}' "$GEN/downloads.tsv")
[ -n "$url" ] || { echo "no lock entry for $NAME" >&2; exit 1; }
curl -fsSL --retry 3 -o "$DEST" "$url"
got=$(sha256sum "$DEST" | cut -d' ' -f1)
if [ "$got" != "$want" ]; then echo "sha256 mismatch for $NAME: got $got want $want" >&2; rm -f "$DEST"; exit 1; fi
echo "verified $NAME $got"
