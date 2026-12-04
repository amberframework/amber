#!/bin/bash
# Installs iproute2, for `ss`, in the Crystal images CI runs the suite in
# (Ubuntu 26.04, which ships neither `ss` nor `netstat`).
# spec/support/listen_backlog_reader.cr reads the kernel's listen backlog with
# `ss`; without it the backlog specs cannot read a value.
#
# Each package is pinned by its exact version and fetched from
# snapshot.ubuntu.com at a fixed time. apt-helper refuses a download whose
# SHA-256 differs from the one listed here, and `sha256sum -c` checks it again
# before dpkg installs it, so any mismatch stops the job. A package the image
# already has (pinned by the image's digest) is left as it is.
#
# The snapshot service answers 5xx at times, so each download is tried up to
# four times against it, waiting 5, 10 and 20 s between tries, then once against the
# Ubuntu archive's pool, which serves the same file under the same path while
# that version is current. Every copy, from either place, must match the
# SHA-256 listed here.
#
# Run as root inside the image: scripts/install_pinned_iproute2.sh
set -euo pipefail

SNAPSHOT="https://snapshot.ubuntu.com/ubuntu/20261204T000000Z"
ARCHIVE="http://archive.ubuntu.com/ubuntu"
export DEBIAN_FRONTEND=noninteractive
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# apt-helper downloads as the _apt user when it can write the folder.
chown _apt "$work" 2>/dev/null || true

# Downloads pool path $1 to file $2, which must have SHA-256 $3.
download_verified() {
  local path="$1" file="$2" sha256="$3" wait_seconds=5 attempt
  for attempt in 1 2 3 4; do
    if /usr/lib/apt/apt-helper download-file "$SNAPSHOT/$path" "$file" "SHA256:$sha256"; then
      return 0
    fi
    [ "$attempt" -lt 4 ] || break
    echo "snapshot download $attempt of 4 failed; trying again in $wait_seconds s" >&2
    sleep "$wait_seconds"
    wait_seconds=$((wait_seconds * 2))
  done
  echo "snapshot download failed 4 times; trying the Ubuntu archive" >&2
  /usr/lib/apt/apt-helper download-file "$ARCHIVE/$path" "$file" "SHA256:$sha256"
}

# package  version  pool path  sha256
while read -r package version path sha256; do
  [ -n "$package" ] || continue
  if dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -q "install ok installed"; then
    echo "$package: already in the image ($(dpkg-query -W -f='${Version}' "$package"))"
    continue
  fi
  file="$work/$(basename "$path")"
  download_verified "$path" "$file" "$sha256"
  echo "$sha256  $file" | sha256sum -c -
  echo "$package $version: verified"
done <<'LIST'
libelf1t64      0.194-4             pool/main/e/elfutils/libelf1t64_0.194-4_amd64.deb                c2feae172b14d2a8317348023c5e0b6572314c097a9f7b8225c62b0988cc8d92
libbpf1         1:1.6.3-1ubuntu1    pool/main/libb/libbpf/libbpf1_1.6.3-1ubuntu1_amd64.deb           ec7e4acb71b824e218da4d78496b44827d2a33100e7230732002d3459872e993
libcap2         1:2.75-10ubuntu2    pool/main/libc/libcap2/libcap2_2.75-10ubuntu2_amd64.deb          150603a0792b1d22aa0bde0a26c27b413018c799284003e4b43cba587a5b3a18
libmnl0         1.0.5-3build1       pool/main/libm/libmnl/libmnl0_1.0.5-3build1_amd64.deb            ab5e2781b0e2a2155cf154c658a2e6cf419d95a28c3121aefb159df6453102e5
libtirpc-common 1.3.7-0.1           pool/main/libt/libtirpc/libtirpc-common_1.3.7-0.1_all.deb        debc1757cd9b13ec7837e6e76bd9aaf8ae0f622de0e45043e4f5c6e255375814
libtirpc3t64    1.3.7-0.1           pool/main/libt/libtirpc/libtirpc3t64_1.3.7-0.1_amd64.deb         a6c68bbbcbaf2941aee004e581289958c690d17b867be510940a82df2a5572c1
libxtables12    1.8.11-2ubuntu3     pool/main/i/iptables/libxtables12_1.8.11-2ubuntu3_amd64.deb      e21126e0544e3b795633fb5b06bb7f2b9a493ebc5ab07b007db0f7f68c0a0aed
libcap2-bin     1:2.75-10ubuntu2    pool/main/libc/libcap2/libcap2-bin_2.75-10ubuntu2_amd64.deb      d92a8f9affbd2277d191e65978ba2a194d00d00a04f52ee9d1bca2a2ba26697d
iproute2        6.19.0-1ubuntu1.1   pool/main/i/iproute2/iproute2_6.19.0-1ubuntu1.1_amd64.deb        05e53ae079adf844a11d1a531acd96b2b2021be130ac2f0bd49166bce3bd0f98
LIST

if compgen -G "$work/*.deb" > /dev/null; then
  dpkg -i "$work"/*.deb
fi
ss -V
