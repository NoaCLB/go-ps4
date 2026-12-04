#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 NoaCLB
# SPDX-License-Identifier: MIT
# Local check: the patches apply and runtime/net/syscall compile for
# freebsd/amd64 (kevent size, stat ABI, sockets).
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GO_SRC="${GO_SRC:-$HOME/.local/go}"

[ -f "$GO_SRC/src/runtime/runtime2.go" ] || { echo "invalid GO_SRC"; exit 1; }

docker run --rm --entrypoint /bin/bash \
    -v "$ROOT:/repo:ro" \
    -v "$GO_SRC:/go:ro" \
    xfangfang/pacbrew:250221 -lc '
set -e
cp -a /go /tmp/goroot
export PATH=/tmp/goroot/bin:$PATH
cd /tmp/goroot/src
for p in patch_pipe patch_netpoll patch_netpoll_orbis patch_socket; do
    bash "/repo/patches/$p.sh"
done
export GOROOT=/tmp/goroot GOPATH=/tmp/gopath GOCACHE=/tmp/gocache
export GOOS=freebsd GOARCH=amd64 CGO_ENABLED=0
echo "== compiling runtime + net + syscall =="
go build ./runtime ./net ./syscall && echo "  OK"
'
