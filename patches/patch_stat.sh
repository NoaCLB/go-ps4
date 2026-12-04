#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 NoaCLB
# SPDX-License-Identifier: MIT
# PATCH_ORBIS: FreeBSD 9 ABI for stat / fstat / lstat.
#
# Two gaps with FreeBSD 12 (the target of Go 1.27):
#   1. fstatat() does not exist (added in FreeBSD 10) -> calls 188/189/190;
#   2. struct stat changed layout in FreeBSD 12:
#        FreeBSD 9 amd64 (120 bytes)      Go 1.27 Stat_t (224 bytes)
#        dev  u32 @0                       dev  u64 @0
#        ino  u32 @4                       ino  u64 @8
#        mode u16 @8                       nlink u64 @16
#        nlink u16 @10                     mode u16 @24   <-- mode read @24 = gid !
#        uid/gid u32 @12/@16               ...
#      Hence "mkdir /data/x: not a directory": Stat succeeds but Go reads
#      st_mode from st_gid (0), so IsDir() is false.
# We therefore call the historical syscalls and translate explicitly.
set -eu
[ -d /tmp/goroot ] || cp -a /go /tmp/goroot
cd /tmp/goroot/src/syscall

cat > stat_orbis.go <<'EOF'
// PATCH_ORBIS: FreeBSD 9 (PS4) ABI for stat/fstat/lstat.
//go:build freebsd && amd64

package syscall

import "unsafe"

// FreeBSD 9 amd64 syscall numbers.
const (
	orbisSYS_STAT  = 188
	orbisSYS_FSTAT = 189
	orbisSYS_LSTAT = 190
)

// orbisStat_t mirrors struct stat from FreeBSD 9 amd64 (sys/sys/stat.h,
// sys/sys/_types.h): dev_t and ino_t are 32-bit, mode_t and nlink_t 16-bit,
// blksize_t 32-bit, off_t and blkcnt_t 64-bit, timespec aligned on 8.
// Size: 120 bytes.
type orbisStat_t struct {
	Dev      uint32   //  0
	Ino      uint32   //  4
	Mode     uint16   //  8
	Nlink    uint16   // 10
	Uid      uint32   // 12
	Gid      uint32   // 16
	Rdev     uint32   // 20
	Atim     Timespec // 24
	Mtim     Timespec // 40
	Ctim     Timespec // 56
	Size     int64    // 72
	Blocks   int64    // 80
	Blksize  uint32   // 88
	Flags    uint32   // 92
	Gen      uint32   // 96
	Lspare   int32    //100
	Birthtim Timespec //104
}

const orbisStatSize = int(unsafe.Sizeof(orbisStat_t{}))

// Compile-time check that the structure is exactly 120 bytes.
var _ [120 - orbisStatSize]byte
var _ [orbisStatSize - 120]byte

func orbisStatPath(nr uintptr, path string, st *orbisStat_t) error {
	p, err := BytePtrFromString(path)
	if err != nil {
		return err
	}
	_, _, e := Syscall(nr, uintptr(unsafe.Pointer(p)), uintptr(unsafe.Pointer(st)), 0)
	if e != 0 {
		return e
	}
	return nil
}

func orbisStatFd(fd int, st *orbisStat_t) error {
	_, _, e := Syscall(orbisSYS_FSTAT, uintptr(fd), uintptr(unsafe.Pointer(st)), 0)
	if e != 0 {
		return e
	}
	return nil
}

// orbisStatToGo translates the old layout to Stat_t (FreeBSD 12).
func orbisStatToGo(o *orbisStat_t, st *Stat_t) {
	st.Dev = uint64(o.Dev)
	st.Ino = uint64(o.Ino)
	st.Nlink = uint64(o.Nlink)
	st.Mode = o.Mode
	st.Uid = o.Uid
	st.Gid = o.Gid
	st.Rdev = uint64(o.Rdev)
	st.Atimespec = o.Atim
	st.Mtimespec = o.Mtim
	st.Ctimespec = o.Ctim
	st.Birthtimespec = o.Birthtim
	st.Size = o.Size
	st.Blocks = o.Blocks
	st.Blksize = int32(o.Blksize)
	st.Flags = o.Flags
	st.Gen = uint64(o.Gen)
}
EOF

perl -0pi -e 's{func Stat\(path string, st \*Stat_t\) \(err error\) \{\n\treturn Fstatat\(_AT_FDCWD, path, st, 0\)\n\}}{
func Stat(path string, st *Stat_t) (err error) {
	// PATCH_ORBIS: FreeBSD 9, no fstatat, old layout.
	var o orbisStat_t
	if e := orbisStatPath(orbisSYS_STAT, path, &o); e != nil {
		return e
	}
	orbisStatToGo(&o, st)
	return nil
}}s' syscall_freebsd.go

perl -0pi -e 's{func Lstat\(path string, st \*Stat_t\) \(err error\) \{\n\treturn Fstatat\(_AT_FDCWD, path, st, _AT_SYMLINK_NOFOLLOW\)\n\}}{
func Lstat(path string, st *Stat_t) (err error) {
	// PATCH_ORBIS: FreeBSD 9, no fstatat, old layout.
	var o orbisStat_t
	if e := orbisStatPath(orbisSYS_LSTAT, path, &o); e != nil {
		return e
	}
	orbisStatToGo(&o, st)
	return nil
}}s' syscall_freebsd.go

perl -0pi -e 's{func Fstat\(fd int, stat \*Stat_t\) \(err error\) \{\n\t_, _, e1 := Syscall\(SYS_FSTAT, uintptr\(fd\), uintptr\(unsafe\.Pointer\(stat\)\), 0\)\n\tif e1 != 0 \{\n\t\terr = errnoErr\(e1\)\n\t\}\n\treturn\n\}}{
func Fstat(fd int, stat *Stat_t) (err error) {
	// PATCH_ORBIS: FreeBSD 9, fstat = 189 and old layout.
	var o orbisStat_t
	if e := orbisStatFd(fd, &o); e != nil {
		return e
	}
	orbisStatToGo(&o, stat)
	return nil
}}s' zsyscall_freebsd_amd64.go

echo "--- local checks ---"
grep -q 'orbisStatToGo(&o, st)' syscall_freebsd.go || { echo "FAIL: Stat/Lstat not replaced"; exit 1; }
grep -q 'orbisStatFd(fd, &o)' zsyscall_freebsd_amd64.go || { echo "FAIL: Fstat not replaced"; exit 1; }
grep -n -A3 '^func Stat(' syscall_freebsd.go
grep -n -A3 '^func Fstat(' zsyscall_freebsd_amd64.go
cd /tmp/goroot/src && go vet ./syscall 2>&1 | head -5 || true
echo "stat/fstat/lstat: calls 188/189/190 + FreeBSD 9 -> Stat_t translation"
