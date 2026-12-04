#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 NoaCLB
# SPDX-License-Identifier: MIT
# PS4 network poller: Go's raw kqueue/kevent syscalls fail
#   runtime: kevent failed with 16
# but the PS4 exposes the same semantics through libkernel equeues, and
# OrbisKernelEvent IS struct kevent (checked in orbis/_types/kernel.h).
#
# We therefore replace runtime/netpoll_kqueue.go (freebsd) with an implementation
# that goes through those imports. The Go runtime can call assembly without
# cgo; symbols are resolved at final link by -lkernel.
set -eu
D="$(cd "$(dirname "$0")" && pwd)"
[ -d /tmp/goroot ] || cp -a /go /tmp/goroot
cd /tmp/goroot/src/runtime

perl -0pi -e 's{//go:build darwin \|\| dragonfly \|\| freebsd}{//go:build darwin || dragonfly}' netpoll_kqueue.go
perl -0pi -e 's{ \|\| freebsd}{}' netpoll_kqueue_pipe.go
perl -0pi -e 's{//go:build netbsd \|\| openbsd \|\| freebsd}{//go:build netbsd || openbsd}' netpoll_kqueue_pipe.go

cat > netpoll_orbis.go <<'EOF'
// PATCH_ORBIS: PS4 network poller (libkernel equeues).
// Raw kqueue/kevent syscalls return EBUSY on this kernel.
//go:build freebsd

package runtime

import (
	"internal/runtime/atomic"
	"unsafe"
)

// Identical to struct kevent (OrbisKernelEvent), FreeBSD 9/12:
//   ident@0 (8), filter@8 (2), flags@10 (2), fflags@12 (4),
//   data@16 (8), udata@24 (8) -> 32 bytes.
// No padding between filter and flags: both fields are adjacent.
type orbisEvent struct {
	ident  uintptr
	filter int16
	flags  uint16
	fflags uint32
	data   int64
	udata  uintptr
}

// Compile-time checks: size 32 and udata at offset 24.
const _orbisEventSize = int(unsafe.Sizeof(orbisEvent{}))
const _orbisEventUdata = int(unsafe.Offsetof(orbisEvent{}.udata))

var _ [32 - _orbisEventSize]byte
var _ [_orbisEventSize - 32]byte
var _ [24 - _orbisEventUdata]byte
var _ [_orbisEventUdata - 24]byte

const (
	oEVFILT_READ  = -1
	oEVFILT_WRITE = -2
	oEVFILT_USER  = -11

	oEV_ADD    = 0x0001
	oEV_CLEAR  = 0x0020
)

var (
	orbisEq       uint64
	orbisEqReady  bool
	orbisWake     atomic.Uint32
	orbisOpenDbg  int
	orbisLoops    uint64
	orbisLastNs   int64
	orbisLastLoop uint64
	orbisNextChk  uint64
	orbisEvents   [64]orbisEvent
	orbisPollTmo  uint32
	orbisOutN     int32
	orbisPd       [8192]*pollDesc
	orbisRArmed   [8192]bool
	orbisWArmed   [8192]bool
)

func orbisDisarmMode(fd uintptr, mode int32) {
	if fd >= uintptr(len(orbisPd)) {
		return
	}
	if mode == 'r' && orbisRArmed[fd] {
		orbisDeleteReadEvent(orbisEq, int32(fd))
		orbisRArmed[fd] = false
	}
	if mode == 'w' && orbisWArmed[fd] {
		orbisDeleteWriteEvent(orbisEq, int32(fd))
		orbisWArmed[fd] = false
	}
}

// Assembly stubs (orbis_equeue_amd64.s).
func orbisCreateEqueue(eq *uint64, name *byte) int32
func orbisAddReadEvent(eq uint64, id int32, udata unsafe.Pointer) int32
func orbisAddWriteEvent(eq uint64, id int32, udata unsafe.Pointer) int32
func orbisDeleteReadEvent(eq uint64, id int32) int32
func orbisDeleteWriteEvent(eq uint64, id int32) int32
func orbisWaitEqueue(eq uint64, ev *orbisEvent, n int32, out *int32, usec *uint32) int32
func orbisTriggerUserEvent(eq uint64, id int32, data unsafe.Pointer) int32

var orbisEqName = [6]byte{'o', 'r', 'b', 'i', 's', 0}

func netpollinit() {
	if r := orbisCreateEqueue(&orbisEq, &orbisEqName[0]); r < 0 {
		println("runtime: sceKernelCreateEqueue failed with", -r)
		throw("runtime: netpollinit failed")
	}
	orbisEqReady = true
	println("orbis equeue created", orbisEq)
}

// netpollarm is called by the runtime at the exact moment a goroutine parks
// (netpollblock patch). The requested filter is registered then: the PS4
// equeue is level-triggered, so a permanent registration would produce a
// continuous wakeup (~237,000/s measured). It is removed after delivery.
func netpollarm(pd *pollDesc, mode int) {
	if !orbisEqReady {
		return
	}
	fd := pd.fd
	if fd >= uintptr(len(orbisPd)) {
		return
	}
	switch mode {
	case 'r':
		if !orbisRArmed[fd] {
			if orbisAddReadEvent(orbisEq, int32(fd), unsafe.Pointer(pd)) == 0 {
				orbisRArmed[fd] = true
			}
		}
	case 'w':
		if !orbisWArmed[fd] {
			if orbisAddWriteEvent(orbisEq, int32(fd), unsafe.Pointer(pd)) == 0 {
				orbisWArmed[fd] = true
			}
		}
	}
}

func netpollopen(fd uintptr, pd *pollDesc) int32 {
	if !orbisEqReady {
		return 0
	}
	if fd < uintptr(len(orbisPd)) {
		orbisPd[fd] = pd
	}
	// Register the read event immediately: some descriptors are not pollable
	// (ENODEV) and Go must learn that at open time.
	rr := orbisAddReadEvent(orbisEq, int32(fd), unsafe.Pointer(pd))
	if rr == 0 && fd < uintptr(len(orbisRArmed)) {
		orbisRArmed[fd] = true
	}
	if orbisOpenDbg < 40 {
		orbisOpenDbg++
		println("orbis open fd=", fd, "read=", rr)
	}
	if rr < 0 {
		return -rr
	}
	return 0
}

func netpollclose(fd uintptr) int32 {
	if !orbisEqReady {
		return 0
	}
	orbisDisarmMode(fd, 'r')
	orbisDisarmMode(fd, 'w')
	if fd < uintptr(len(orbisPd)) {
		orbisPd[fd] = nil
	}
	return 0
}

func netpollBreak() {
	if !orbisEqReady {
		return
	}
	if orbisWake.CompareAndSwap(0, 1) {
		orbisTriggerUserEvent(orbisEq, 0, nil)
	}
}

func netpoll(delay int64) (gList, int32) {
	orbisLoops++
	if orbisLoops >= orbisNextChk {
		now := nanotime()
		if orbisLastNs != 0 && now-orbisLastNs >= 1e9 {
			rate := int64(orbisLoops-orbisLastLoop) * 1e9 / (now - orbisLastNs)
			if rate > 5000 {
				println("netpoll rate/s =", rate)
			}
			orbisLastNs = now
			orbisLastLoop = orbisLoops
		} else if orbisLastNs == 0 {
			orbisLastNs = now
			orbisLastLoop = orbisLoops
		}
		orbisNextChk = orbisLoops + 1000
	}
	if !orbisEqReady {
		if delay != 0 {
			osyield()
		}
		return gList{}, 0
	}
	var up *uint32
	if delay >= 0 {
		orbisPollTmo = uint32(delay * 1000)
		up = &orbisPollTmo
	}
	r := orbisWaitEqueue(orbisEq, &orbisEvents[0], int32(len(orbisEvents)), &orbisOutN, up)
	if r < 0 {
		return gList{}, 0
	}
	var toRun gList
	for i := int32(0); i < orbisOutN; i++ {
		if orbisEvents[i].filter == oEVFILT_USER {
			orbisWake.Store(0)
			continue
		}
		pd := (*pollDesc)(unsafe.Pointer(orbisEvents[i].udata))
		if pd == nil {
			// The kernel does not always return udata: fall back to ident = fd.
			fd := orbisEvents[i].ident
			if fd < uintptr(len(orbisPd)) {
				pd = orbisPd[fd]
			}
		}
		if pd == nil {
			continue
		}
		mode := int32(0)
		switch orbisEvents[i].filter {
		case oEVFILT_READ:
			mode += 'r'
		case oEVFILT_WRITE:
			if pd.wg.Load() == 0 {
				orbisDisarmMode(orbisEvents[i].ident, 'w')
				continue
			}
			mode += 'w'
		}
		// Emulate EV_CLEAR: remove the filter BEFORE waking, so a goroutine
		// that arms itself in the meantime re-registers it (no lost event).
		if mode != 0 {
			orbisDisarmMode(orbisEvents[i].ident, mode)
		}
		netpollready(&toRun, pd, mode)
	}
	return toRun, 0
}

func netpollIsPollDescriptor(fd uintptr) bool {
	return uintptr(orbisEq) == fd
}
EOF

# The runtime only calls netpollarm() on level-triggered platforms. Add it to
# netpollblock just before parking: the filter is then armed exactly when a
# goroutine waits, with no periodic polling.
perl -0pi -e 's#\tif waitio \|\| netpollcheckerr\(pd, mode\) == pollNoError \{\n\t\tgopark\(netpollblockcommit#\tif waitio || netpollcheckerr(pd, mode) == pollNoError {\n\t\tnetpollarm(pd, int(mode))\n\t\tgopark(netpollblockcommit#' netpoll.go
grep -q 'netpollarm(pd, int(mode))' netpoll.go || { echo "ERROR: netpollarm not added to netpollblock"; exit 1; }
echo "netpollblock: arm filters on park"

cat > orbis_equeue_amd64.s <<'EOF'
// PATCH_ORBIS: libkernel equeue calls.
#include "textflag.h"

// func orbisCreateEqueue(eq *uint64, name *byte) int32
TEXT @orbisCreateEqueue(SB),NOSPLIT,$0-20
	MOVQ	eq+0(FP), DI
	MOVQ	name+8(FP), SI
	MOVQ	$0, AX
	CALL	orbis_shim_create_equeue(SB)
	MOVL	AX, ret+16(FP)
	RET

// func orbisAddReadEvent(eq uint64, id int32, udata unsafe.Pointer) int32
TEXT @orbisAddReadEvent(SB),NOSPLIT,$0-28
	MOVQ	eq+0(FP), DI
	MOVL	id+8(FP), SI
	MOVQ	$0, DX
	MOVQ	udata+16(FP), CX
	MOVQ	$0, AX
	CALL	orbis_shim_add_read(SB)
	MOVL	AX, ret+24(FP)
	RET

// func orbisAddWriteEvent(eq uint64, id int32, udata unsafe.Pointer) int32
TEXT @orbisAddWriteEvent(SB),NOSPLIT,$0-28
	MOVQ	eq+0(FP), DI
	MOVL	id+8(FP), SI
	MOVQ	$0, DX
	MOVQ	udata+16(FP), CX
	MOVQ	$0, AX
	CALL	orbis_shim_add_write(SB)
	MOVL	AX, ret+24(FP)
	RET

// func orbisDeleteReadEvent(eq uint64, id int32) int32
TEXT @orbisDeleteReadEvent(SB),NOSPLIT,$0-20
	MOVQ	eq+0(FP), DI
	MOVL	id+8(FP), SI
	MOVQ	$0, AX
	CALL	orbis_shim_del_read(SB)
	MOVL	AX, ret+16(FP)
	RET

// func orbisDeleteWriteEvent(eq uint64, id int32) int32
TEXT @orbisDeleteWriteEvent(SB),NOSPLIT,$0-20
	MOVQ	eq+0(FP), DI
	MOVL	id+8(FP), SI
	MOVQ	$0, AX
	CALL	orbis_shim_del_write(SB)
	MOVL	AX, ret+16(FP)
	RET

// func orbisWaitEqueue(eq uint64, ev *orbisEvent, n int32, out *int32, usec *uint32) int32
TEXT @orbisWaitEqueue(SB),NOSPLIT,$0-44
	MOVQ	eq+0(FP), DI
	MOVQ	ev+8(FP), SI
	MOVL	n+16(FP), DX
	MOVQ	out+24(FP), CX
	MOVQ	usec+32(FP), R8
	MOVQ	$0, AX
	CALL	orbis_shim_wait(SB)
	MOVL	AX, ret+40(FP)
	RET

// func orbisTriggerUserEvent(eq uint64, id int32, data unsafe.Pointer) int32
TEXT @orbisTriggerUserEvent(SB),NOSPLIT,$0-28
	MOVQ	eq+0(FP), DI
	MOVL	id+8(FP), SI
	MOVQ	data+16(FP), DX
	MOVQ	$0, AX
	CALL	orbis_shim_trigger(SB)
	MOVL	AX, ret+24(FP)
	RET
EOF

perl -pi -e 's/\@/\xc2\xb7/g' orbis_equeue_amd64.s
# --- crypto/rand: getrandom() missing on this kernel (FreeBSD 9) ----------
#   fatal error: crypto/rand: failed to read random data: no such process
# Go provides a /dev/urandom fallback (rand_aix.go): extend it to freebsd.
cd /tmp/goroot/src/crypto/internal/sysrand
perl -0pi -e 's{ \|\| freebsd}{}' rand_getrandom.go
cat > rand_orbis.go <<'EOF'
// PATCH_ORBIS: the PS4 kernel (FreeBSD 9) has no getrandom.
//go:build freebsd

package sysrand

func read(b []byte) error { return urandomRead(b) }
EOF
grep -m1 'go:build' rand_orbis.go rand_getrandom.go || true
cd /tmp/goroot/src/runtime
bash "$D/patch_stat.sh"
grep -m1 'go:build' netpoll_kqueue.go
