#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 NoaCLB
# SPDX-License-Identifier: MIT
# Builds the hello package (GHEL00000) with the pacbrew image.
#
#   ./build/build-hello.sh            -> ./out/IV0001-GHEL00000_00-...pkg
#   GO_SRC=/opt/go ./build/build-hello.sh /tmp/output
#
# Prerequisites: docker and a Go 1.27.x source tree (GO_SRC, default ~/.local/go).
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMAGE="${PACBREW_IMAGE:-xfangfang/pacbrew:250221}"
GO_SRC="${GO_SRC:-$HOME/.local/go}"
OUT="${1:-$ROOT/out}"

command -v docker >/dev/null || { echo "docker is required"; exit 1; }
[ -f "$GO_SRC/src/runtime/runtime2.go" ] || {
    echo "Go source not found in $GO_SRC (set GO_SRC=/path/to/go)"
    echo "Install the Go 1.27.x source tree: https://go.dev/dl/"
    exit 1
}

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

echo "==> image $IMAGE"
docker image inspect "$IMAGE" >/dev/null 2>&1 || docker pull "$IMAGE"

echo "==> building"
docker run --rm --entrypoint /bin/bash \
    -v "$ROOT:/repo:ro" \
    -v "$OUT:/out" \
    -v "$GO_SRC:/go:ro" \
    "$IMAGE" -lc "REPO=/repo OUT=/out bash /repo/build/inside-hello.sh"

echo "==> package produced:"
ls -lh "$OUT"/*.pkg
