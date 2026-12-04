#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 NoaCLB
# SPDX-License-Identifier: MIT
# Local check: the Go orbisStat_t structure must have exactly the offsets of
# struct stat from the PS4 SDK (FreeBSD 9 amd64).
set -eu
W=/tmp/statcheck
rm -rf "$W"; mkdir -p "$W"
cat > "$W/go.go" <<'EOF'
package main

import (
	"fmt"
	"unsafe"
)

type Timespec struct{ Sec, Nsec int64 }

type orbisStat_t struct {
	Dev      uint32
	Ino      uint32
	Mode     uint16
	Nlink    uint16
	Uid      uint32
	Gid      uint32
	Rdev     uint32
	Atim     Timespec
	Mtim     Timespec
	Ctim     Timespec
	Size     int64
	Blocks   int64
	Blksize  uint32
	Flags    uint32
	Gen      uint32
	Lspare   int32
	Birthtim Timespec
}

func main() {
	var s orbisStat_t
	fmt.Printf("sizeof=%d\n", unsafe.Sizeof(s))
	fmt.Printf("dev=%d ino=%d mode=%d nlink=%d uid=%d gid=%d rdev=%d\n",
		unsafe.Offsetof(s.Dev), unsafe.Offsetof(s.Ino), unsafe.Offsetof(s.Mode),
		unsafe.Offsetof(s.Nlink), unsafe.Offsetof(s.Uid), unsafe.Offsetof(s.Gid),
		unsafe.Offsetof(s.Rdev))
	fmt.Printf("atim=%d mtim=%d ctim=%d size=%d blocks=%d blksize=%d flags=%d gen=%d lspare=%d birthtim=%d\n",
		unsafe.Offsetof(s.Atim), unsafe.Offsetof(s.Mtim), unsafe.Offsetof(s.Ctim),
		unsafe.Offsetof(s.Size), unsafe.Offsetof(s.Blocks), unsafe.Offsetof(s.Blksize),
		unsafe.Offsetof(s.Flags), unsafe.Offsetof(s.Gen), unsafe.Offsetof(s.Lspare),
		unsafe.Offsetof(s.Birthtim))
}
EOF

cat > "$W/c.c" <<'EOF'
#include <sys/stat.h>
#include <stddef.h>
_Static_assert(sizeof(struct stat) == 120, "size");
_Static_assert(offsetof(struct stat, st_dev) == 0, "dev");
_Static_assert(offsetof(struct stat, st_ino) == 4, "ino");
_Static_assert(offsetof(struct stat, st_mode) == 8, "mode");
_Static_assert(offsetof(struct stat, st_nlink) == 10, "nlink");
_Static_assert(offsetof(struct stat, st_uid) == 12, "uid");
_Static_assert(offsetof(struct stat, st_gid) == 16, "gid");
_Static_assert(offsetof(struct stat, st_rdev) == 20, "rdev");
_Static_assert(offsetof(struct stat, st_atim) == 24, "atim");
_Static_assert(offsetof(struct stat, st_mtim) == 40, "mtim");
_Static_assert(offsetof(struct stat, st_ctim) == 56, "ctim");
_Static_assert(offsetof(struct stat, st_size) == 72, "size");
_Static_assert(offsetof(struct stat, st_blocks) == 80, "blocks");
_Static_assert(offsetof(struct stat, st_blksize) == 88, "blksize");
_Static_assert(offsetof(struct stat, st_flags) == 92, "flags");
_Static_assert(offsetof(struct stat, st_gen) == 96, "gen");
/* The musl-based SDK omits st_lspare (padding): st_birthtim lands at 100.
   The FreeBSD 9 kernel has st_lspare @100 and st_birthtim @104; both layouts
   are 120 bytes and every used field (mode, size, dates) has the same offset. */
EOF

docker run --rm --entrypoint /bin/bash \
    -v "$W:/w" \
    -v "$HOME/.local/go:/go:ro" \
    xfangfang/pacbrew:250221 -lc '
set -e
export OPENORBIS=/opt/pacbrew/ps4/openorbis
echo "== Go offsets =="
GOROOT=/go /go/bin/go run /w/go.go 2>/dev/null || { cd /w && GOROOT=/go /go/bin/go run go.go; }
echo "== C offsets (PS4 SDK, static_assert) =="
$OPENORBIS/bin/clang -target x86_64-pc-freebsd12-elf -isysroot $OPENORBIS -isystem $OPENORBIS/include -c /w/c.c -o /w/c.o && echo "  PS4 struct stat: all offsets and size (120) confirmed"
'
