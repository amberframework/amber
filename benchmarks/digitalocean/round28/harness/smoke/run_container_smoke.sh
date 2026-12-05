#!/usr/bin/env bash
# AC11 local smoke on a Mac with Apple's container CLI (m4-mini-02 through cluster-pool), from a
# folder that smoke/make_smoke_inputs.rb wrote: builds the image, boots it with systemd, runs
# smoke/inside_container.sh, copies the results to out/, and removes the container and image.
#   bash run_container_smoke.sh
set -uo pipefail
CONTAINER=/usr/local/bin/container
NAME=ac11-smoke-$$
IMAGE=ac11-smoke:$$
mkdir -p out
cleanup() {
  "$CONTAINER" stop "$NAME" >/dev/null 2>&1
  "$CONTAINER" rm "$NAME" >/dev/null 2>&1
  "$CONTAINER" image rm "$IMAGE" >/dev/null 2>&1
  echo "container and image removed"
}
trap cleanup EXIT
start=$(date +%s)
# The apt closure is resolved once (smoke/resolve_apt.sh) and committed as smoke/apt-smoke.txt;
# without it, it is resolved here first and copied to out/ for committing.
if [ ! -s harness/smoke/apt-smoke.txt ]; then
  (cd harness && CONTAINER=$CONTAINER bash smoke/resolve_apt.sh) || exit 1
  cp harness/smoke/apt-smoke.txt out/apt-smoke.txt
  echo "apt closure resolved: $(wc -l < out/apt-smoke.txt) packages"
fi
"$CONTAINER" build --progress plain -t "$IMAGE" -f harness/smoke/Containerfile . > out/image-build.log 2>&1 || { tail -60 out/image-build.log; exit 1; }
echo "image built in $(( $(date +%s) - start )) s"
"$CONTAINER" run -d --name "$NAME" -c 4 -m 4G "$IMAGE" > /dev/null || exit 1
sleep 3
"$CONTAINER" exec "$NAME" bash /opt/amber-bench/harness/smoke/inside_container.sh 2>&1 | tee out/inside_container.log
status=${PIPESTATUS[0]}
"$CONTAINER" exec "$NAME" tar -C /opt/amber-bench/results -cf - . | tar -xf - -C out
"$CONTAINER" exec "$NAME" bash -c 'uname -a; nproc; free -m; systemctl --version | head -1; ruby --version; openssl version' > out/machine.txt 2>&1
echo "smoke finished with status $status in $(( $(date +%s) - start )) s"
exit $status
