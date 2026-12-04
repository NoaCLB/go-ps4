#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 NoaCLB
# SPDX-License-Identifier: MIT
# The PS4 kernel is a FreeBSD 9: pipe2() (FreeBSD 10+) does not exist.
#   runtime: pipe failed with 3   (netpoll_kqueue_pipe.go:24)
#
# Go already provides nbpipe_pipe.go (pipe() + fcntl) for platforms without
# pipe2. Switch freebsd to it and add the historical SYS_pipe (42) syscall,
# which returns both descriptors in RAX and RDX.
set -eu
[ -d /tmp/goroot ] || cp -a /go /tmp/goroot
cd /tmp/goroot/src/runtime

echo "-- before:"
grep -m1 'go:build' nbpipe_pipe2.go
grep -m1 'go:build' nbpipe_pipe.go

perl -0pi -e 's{(//go:build [^\n]*?)freebsd \|\| }{$1}'   nbpipe_pipe2.go
perl -0pi -e 's{(//go:build [^\n]*?) \|\| freebsd}{$1}'   nbpipe_pipe2.go
perl -0pi -e 's{(//go:build [^\n]+)}{$1 || freebsd}'      nbpipe_pipe.go

echo "-- after:"
grep -m1 'go:build' nbpipe_pipe2.go
grep -m1 'go:build' nbpipe_pipe.go

grep -q 'freebsd' nbpipe_pipe2.go && { echo "ERROR: freebsd still on pipe2"; exit 1; }
grep -q 'freebsd' nbpipe_pipe.go  || { echo "ERROR: freebsd missing from nbpipe_pipe"; exit 1; }

# Historical pipe syscall, absent from the freebsd runtime.
if ! grep -q 'runtime·pipe(SB)' sys_freebsd_amd64.s; then
cat >> sys_freebsd_amd64.s <<'EOF'

// PATCH_ORBIS: SYS_pipe (42), the historical call. The PS4 kernel (FreeBSD 9)
// has no pipe2. Both descriptors are returned in AX and DX.
// func pipe() (r, w int32, errno int32)
TEXT runtime·pipe(SB),NOSPLIT,$0-12
	MOVL	$42, AX
	SYSCALL
	JCC	pipeok
	MOVL	$0, r+0(FP)
	MOVL	$0, w+4(FP)
	MOVL	AX, errno+8(FP)
	RET
pipeok:
	MOVL	AX, r+0(FP)
	MOVL	DX, w+4(FP)
	MOVL	$0, errno+8(FP)
	RET
EOF
fi

# Go declaration of pipe() + setNonblock, which only exists for freebsd on
# platforms without pipe2.
if [ ! -f os_orbis_pipe.go ]; then
cat > os_orbis_pipe.go <<'EOF'
// PATCH_ORBIS: the PS4 kernel (FreeBSD 9) has neither pipe2 nor EVFILT_USER.
//go:build freebsd

package runtime

// Historical pipe syscall, defined in sys_freebsd_amd64.s.
func pipe() (r, w int32, errno int32)

const (
	orbisFGETFL = 3 // F_GETFL
	orbisFSETFL = 4 // F_SETFL
)

func setNonblock(fd int32) {
	flags, _ := fcntl(fd, orbisFGETFL, 0)
	if flags != -1 {
		fcntl(fd, orbisFSETFL, flags|_O_NONBLOCK)
	}
}
EOF
fi

echo "pipe: switched to the historical syscall"
