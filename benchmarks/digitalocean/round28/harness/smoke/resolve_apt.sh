#!/usr/bin/env bash
# AC11 local smoke, step 0: resolves the apt closure the smoke container installs (Ubuntu 24.04
# arm64 at the pinned image digest) into apt-smoke.txt ("pkg=version sha256", the signed archive
# index's hash), which the image build then installs exactly with remote/apt_pinned.sh.
# Runs on a Mac with Apple's container CLI, from the harness folder:
#   bash smoke/resolve_apt.sh
set -euo pipefail
IMAGE=docker.io/library/ubuntu@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391
CONTAINER=${CONTAINER:-/usr/local/bin/container}
"$CONTAINER" run --rm -v "$PWD:/h" "$IMAGE" bash -c 'bash /h/remote/apt_pinned.sh resolve /h/smoke smoke' | grep -v '^#' > smoke/apt-smoke.txt
wc -l smoke/apt-smoke.txt
