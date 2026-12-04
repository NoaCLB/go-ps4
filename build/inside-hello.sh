#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 NoaCLB
# SPDX-License-Identifier: MIT
# Runs INSIDE the xfangfang/pacbrew:250221 image (see build/build-hello.sh).
# Builds the hello example: Go c-archive + C host -> PS4 .pkg.
set -eu

REPO=${REPO:-/repo}
OUT=${OUT:-/out}
IMG=${OPENORBIS:-/opt/pacbrew/ps4/openorbis}

export PATH="$IMG/bin:/tmp/goroot/bin:$PATH"
export GOROOT=/tmp/goroot GOPATH=/tmp/gopath GOCACHE=/tmp/gocache GOFLAGS=-mod=mod
export OO_PS4_TOOLCHAIN="$IMG"

PS4_FLAGS="-target x86_64-pc-freebsd12-elf -isysroot $IMG -isystem $IMG/include -I$IMG/usr/include"

[ -f /go/src/runtime/runtime2.go ] || {
    echo "ERROR: Go source not found under /go (mount a Go 1.27.x GOROOT)"
    exit 1
}

echo "== copying GOROOT and applying PS4 kernel patches =="
rm -rf /tmp/goroot
cp -a /go /tmp/goroot

# runtime/cgo: the SDK's musl/FreeBSD does not expose sigaction as expected.
F=/tmp/goroot/src/runtime/cgo/gcc_freebsd_sigaction.c
cat > "$F" <<'EOF'
// PATCH_ORBIS
#include <stdint.h>
void x_cgo_sigaction(intptr_t s, const void *a, void *o) { (void)s; (void)a; (void)o; }
EOF

for p in patch_pipe patch_netpoll patch_netpoll_orbis patch_socket; do
    bash "$REPO/patches/$p.sh"
done

echo "== Go archive (hello) =="
mkdir -p /tmp/hello
cd "$REPO/examples/hello/go"
CC="clang $PS4_FLAGS" CGO_ENABLED=1 GOOS=freebsd GOARCH=amd64 \
    go build -buildmode=c-archive -o /tmp/hello/libhello.a .
llvm-objcopy --globalize-symbol=_rt0_amd64_freebsd_lib /tmp/hello/libhello.a
# The Go .init_array entry is replaced by the explicit call in main().
llvm-objcopy --remove-section=.init_array /tmp/hello/libhello.a

echo "== adapted Orbis link script =="
bash "$REPO/patches/mklink.sh" "$IMG/link.x" /tmp/hello/link.x

echo "== C host + equeue shim =="
cd /tmp/hello
clang $PS4_FLAGS -fPIC -I"$REPO/examples/hello" -c "$REPO/examples/hello/hello.c" -o hello.o
clang $PS4_FLAGS -fPIC -c "$REPO/patches/orbis_shim.c" -o shim.o
ld.lld -o hello.elf -m elf_x86_64 -pie --eh-frame-hdr --script /tmp/hello/link.x \
    -z norelro -L"$IMG/lib" -L"$IMG/usr/lib" --start-group \
    "$IMG/lib/crt1.o" "$IMG/lib/crti.o" hello.o shim.o libhello.a \
    -lSceLibcInternal -lkernel -lc \
    "$IMG/lib/crtn.o" --end-group

AUTH="000000000000000000000000001C004000FF000000000080000000000000000000000000000000000000008000400040000000000000008000000000000000080040FFFF000000F000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"
create-fself -in=hello.elf -out=hello.oelf --eboot eboot.bin --paid 0x3800000000000035 \
    --authinfo "$AUTH" >/dev/null

echo "== local checks (no pkg if any fails) =="
E=$(llvm-readelf -hW hello.oelf | awk '/Entry point/{print $NF}')
V=$(llvm-readelf -lW hello.oelf | awk '$1=="LOAD"{print $3; exit}')
N=$(llvm-readelf -lW hello.oelf | awk '$1=="LOAD"' | wc -l)
echo "  e_entry=$E  first LOAD vaddr=$V  segments=$N"
[ $((V)) -eq 0 ] || { echo "  FAIL: first LOAD must be at vaddr 0"; exit 1; }
[ "$N" -eq 2 ] || { echo "  FAIL: expected 2 LOAD segments"; exit 1; }
llvm-readelf -dW hello.elf | grep -qi INIT_ARRAY || { echo "  FAIL: DT_INIT_ARRAY missing"; exit 1; }
echo "  >>> checks OK"

echo "== package =="
TITLE_ID=GHEL00000
CONTENT_ID="IV0001-${TITLE_ID}_00-${TITLE_ID}0100000"
PKGTOOL="$IMG/bin/linux/PkgTool.Core"
rm -rf pkg
mkdir -p pkg/sce_sys
cp eboot.bin pkg/eboot.bin
cp "$REPO/assets/icon0.png" pkg/sce_sys/icon0.png
$PKGTOOL sfo_new pkg/sce_sys/param.sfo >/dev/null
for e in "APP_TYPE Integer 4 1" "APP_VER Utf8 8 01.00" "ATTRIBUTE Integer 4 0" \
         "CATEGORY Utf8 4 gde" "FORMAT Utf8 4 obs" "CONTENT_ID Utf8 48 $CONTENT_ID" \
         "DOWNLOAD_DATA_SIZE Integer 4 0" "SYSTEM_VER Integer 4 1020" \
         "TITLE Utf8 128 GoHelloPS4" "TITLE_ID Utf8 12 $TITLE_ID" "VERSION Utf8 8 01.00"; do
    set -- $e
    $PKGTOOL sfo_setentry pkg/sce_sys/param.sfo "$1" --type "$2" --maxsize "$3" --value "$4" >/dev/null
done
"$IMG/bin/linux/create-gp4" -out pkg/hello.gp4 --content-id "$CONTENT_ID" --path pkg
$PKGTOOL pkg_build pkg/hello.gp4 "$OUT"
ls -lh "$OUT"/*.pkg
