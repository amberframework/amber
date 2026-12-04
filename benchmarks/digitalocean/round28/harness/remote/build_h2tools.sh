#!/usr/bin/env bash
# Runs on the builder load generator (card AC3). Builds the HTTP/2 load tools once per session
# from release tarballs pinned by version and sha256 in tools.lock.json (fetch_pinned.sh fails
# closed on a mismatch), all into one prefix, /opt/amber-bench/h2tools, linked by RPATH to that
# prefix only:
#   OpenSSL 3.5 LTS   libssl/libcrypto, and the `openssl` command whose `s_time` runs the
#                     full-handshake cells; it offers X25519MLKEM768 and X25519 key shares by default
#   libev, c-ares     what nghttp2's applications need
#   nghttp2           h2load (T2 and T2c load) and nghttp (the header and SETTINGS probe)
# Then it builds the two Crystal client tools with the D-old compiler against that OpenSSL:
# hold_idle_connections (idle cells) and run_full_handshakes (HTTP/2 full-handshake runs).
# The prefix is packed as /opt/amber-bench/bin/h2tools.tar.gz; round28.rb copies it to every load
# generator with the binaries and checks its sha256 there, so no other machine builds anything.
#   build_h2tools.sh
set -euo pipefail
ROOT=/opt/amber-bench
GEN=$ROOT/harness/generated
PREFIX=$ROOT/h2tools
SRC=/tmp/h2tools-src
OUT=$ROOT/results/build/h2tools
JOBS=$(nproc)
mkdir -p $SRC $OUT $ROOT/bin
rm -rf $PREFIX
start=$(date +%s)
version_of() { awk -F"\t" -v n="$1" '$1 == n {print $2}' $GEN/downloads.tsv | sed -E 's#.*/##'; }
unpack() { # NAME -> directory
  local name="$1" file
  file=$SRC/$(version_of "$name")
  bash $ROOT/harness/remote/fetch_pinned.sh $GEN "$name" "$file" >> $OUT/fetch.log
  tar -xf "$file" -C $SRC
}
# h2tools-sources.txt lists the lock's download names for the four tarballs (rendered by round28.rb).
while read -r name; do unpack "$name"; done < $GEN/h2tools-sources.txt
export PKG_CONFIG_PATH=$PREFIX/lib/pkgconfig
export LDFLAGS="-Wl,-rpath,$PREFIX/lib -L$PREFIX/lib"
export CPPFLAGS="-I$PREFIX/include"

( cd $SRC/openssl-*/ && ./Configure linux-x86_64 --prefix=$PREFIX --libdir=lib --openssldir=$PREFIX/ssl \
    no-docs no-tests shared "-Wl,-rpath,$PREFIX/lib" && make -j$JOBS && make install_sw install_ssldirs ) > $OUT/openssl-build.log 2>&1
( cd $SRC/libev-*/ && ./configure --prefix=$PREFIX --disable-static && make -j$JOBS && make install ) > $OUT/libev-build.log 2>&1
( cd $SRC/c-ares-*/ && ./configure --prefix=$PREFIX --disable-static --disable-tests && make -j$JOBS && make install ) > $OUT/c-ares-build.log 2>&1
( cd $SRC/nghttp2-*/ && ./configure --prefix=$PREFIX --enable-app --disable-python-bindings --disable-hpack-tools \
    --without-jemalloc --without-libxml2 --without-systemd --without-mruby --without-neverbleed \
    LIBEV_CFLAGS="-I$PREFIX/include" LIBEV_LIBS="-L$PREFIX/lib -lev" && make -j$JOBS && make install ) > $OUT/nghttp2-build.log 2>&1

# The Crystal client tools, on stock Crystal (D-old) with this OpenSSL instead of Ubuntu's 3.0.
TOOLS_CRYSTAL=$ROOT/toolchains/D-old/bin/crystal
for tool in hold_idle_connections run_full_handshakes; do
  env CRYSTAL_CACHE_DIR=/tmp/cc-$tool "$TOOLS_CRYSTAL" build $ROOT/harness/$tool.cr --release \
    --link-flags "-Wl,-rpath,$PREFIX/lib -L$PREFIX/lib" -o $PREFIX/bin/$tool > $OUT/$tool-build.log 2>&1
done

{
  echo "== $PREFIX/bin/openssl version -a"; $PREFIX/bin/openssl version -a
  echo "== h2load --version"; $PREFIX/bin/h2load --version
  echo "== nghttp --version"; $PREFIX/bin/nghttp --version
  echo "== ldd h2load"; ldd $PREFIX/bin/h2load
  echo "== ldd hold_idle_connections"; ldd $PREFIX/bin/hold_idle_connections
  echo "== ldd run_full_handshakes"; ldd $PREFIX/bin/run_full_handshakes
  echo "== openssl list -tls-groups (default client offer)"; $PREFIX/bin/openssl list -tls-groups 2>&1 || true
} > $OUT/versions.txt
grep -q "OpenSSL 3.5" $OUT/versions.txt || { echo "h2tools: OpenSSL is not 3.5" >&2; exit 1; }
ldd $PREFIX/bin/h2load | grep -q "$PREFIX/lib/libssl" || { echo "h2tools: h2load does not link $PREFIX/lib/libssl" >&2; exit 1; }
ldd $PREFIX/bin/hold_idle_connections | grep -q "$PREFIX/lib/libssl" || { echo "h2tools: holder does not link $PREFIX/lib/libssl" >&2; exit 1; }
# One archive is the unit copied to the other load generators and checked by its sha256.
tar --sort=name --mtime=@0 --owner=0 --group=0 -C $ROOT -cf - h2tools | gzip -n > $ROOT/bin/h2tools.tar.gz
( cd $ROOT/bin && sha256sum h2tools.tar.gz ) > $OUT/binaries.sha256
echo "$(( $(date +%s) - start ))" > $OUT/build-seconds.txt
cat $OUT/binaries.sha256
